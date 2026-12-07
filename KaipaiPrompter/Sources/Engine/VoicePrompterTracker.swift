import AVFoundation
import CoreMedia
import Foundation
import Speech

/// 负责驱动提词字幕滚动：
/// - **AI 语速跟随模式 (`voiceFollow`)**：接收 `CameraRecorderManager` 分流的同一路麦克风 `CMSampleBuffer`，
///   通过 `SFSpeechRecognizer` 实时流式识别普通话，并交给 `ChineseScriptAligner` 计算平滑单向推进的字符游标；
///   内置 55s 自动无缝续接机制，长口播视频不会因系统 1 分钟识别上限而中断。
/// - **匀速提词模式 (`constantSpeed`)**：按设定的「字/分钟」平滑推进同一游标，随时可暂停或点击任意行跳转。
@MainActor
public final class VoicePrompterTracker: ObservableObject {

    // MARK: - Published UI State

    @Published public var scrollMode: PrompterScrollMode = .voiceFollow {
        didSet {
            if isTrackingActive {
                restartActiveEngine()
            }
        }
    }

    @Published public private(set) var isTrackingActive: Bool = false
    @Published public private(set) var speechAuthorized: Bool = false
    @Published public private(set) var cursorTokenIndex: Int = 0
    @Published public private(set) var activeLineIndex: Int = 0
    @Published public private(set) var displayLines: [PrompterDisplayLine] = []
    @Published public private(set) var liveRecognizedSnippet: String = ""
    @Published public private(set) var statusHintText: String = "点击开始或直接录像即自动跟读"

    public var appearance = PrompterAppearance() {
        didSet {
            rebuildDisplayLines()
        }
    }

    // MARK: - Internal Aligner & Layout State

    private var aligner: ChineseScriptAligner = ChineseScriptAligner(scriptText: "")
    private var maxCharsPerLine: Int = 13
    private var lastMatchTimestamp: Date = Date()

    // MARK: - Speech Recognition Internals

    private var speechRecognizer: SFSpeechRecognizer?
    /// `SFSpeechAudioBufferRecognitionRequest.appendAudioSampleBuffer` 线程安全，允许在 `audioQueue` 直接喂数据
    private nonisolated(unsafe) var activeRecognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private nonisolated(unsafe) var isAcceptingAudioBuffers: Bool = false
    private var activeRecognitionTask: SFSpeechRecognitionTask?
    private var taskStartTime: Date = .distantPast
    private var preferOnDeviceRecognition: Bool = true
    private var generationID: Int = 0

    // MARK: - Constant Speed Timer

    private var constantSpeedTimer: Timer?
    private var fractionalTokenAccumulator: Double = 0

    public init() {}

    // MARK: - Script Binding & Layout

    public func loadScript(_ text: String, resetCursor: Bool = true) {
        aligner = ChineseScriptAligner(scriptText: text)
        rebuildDisplayLines()
        if resetCursor {
            cursorTokenIndex = 0
            activeLineIndex = 0
            fractionalTokenAccumulator = 0
        } else {
            cursorTokenIndex = min(cursorTokenIndex, aligner.tokens.count)
            activeLineIndex = ChineseScriptAligner.lineIndex(forTokenCursor: cursorTokenIndex, in: displayLines)
        }
    }

    public func updateCardMetrics(cardWidth: CGFloat, fontSize: CGFloat) {
        let usableWidth = max(140, cardWidth - 36)
        let estimatedChars = max(7, min(26, Int(floor(usableWidth / (fontSize * 1.04)))))
        if estimatedChars != maxCharsPerLine {
            maxCharsPerLine = estimatedChars
            rebuildDisplayLines()
        }
    }

    private func rebuildDisplayLines() {
        displayLines = aligner.buildDisplayLines(maxCharsPerLine: maxCharsPerLine)
        activeLineIndex = ChineseScriptAligner.lineIndex(forTokenCursor: cursorTokenIndex, in: displayLines)
    }

    /// 当前游标对应原稿中的字符位置（用于渲染已读变暗 + 当前词高亮）
    public var currentGlobalCharOffset: Int {
        guard !aligner.tokens.isEmpty else { return 0 }
        if cursorTokenIndex <= 0 { return 0 }
        if cursorTokenIndex >= aligner.tokens.count {
            return aligner.rawText.count
        }
        return aligner.tokens[cursorTokenIndex].charOffset
    }

    public var progressFraction: Double {
        guard !aligner.tokens.isEmpty else { return 0 }
        return min(1.0, max(0.0, Double(cursorTokenIndex) / Double(aligner.tokens.count)))
    }

    public var isFinished: Bool {
        !aligner.tokens.isEmpty && cursorTokenIndex >= aligner.tokens.count
    }

    // MARK: - Playback & Cursor Controls

    public func toggleActive() {
        if isTrackingActive {
            pause()
        } else {
            start()
        }
    }

    public func start() {
        if isFinished {
            resetToStart()
        }
        isTrackingActive = true
        lastMatchTimestamp = Date()
        restartActiveEngine()
    }

    public func pause() {
        isTrackingActive = false
        teardownSpeechTask()
        stopConstantSpeedTimer()
        statusHintText = "已暂停 · 点击继续或点任意行起读"
    }

    public func resetToStart() {
        cursorTokenIndex = 0
        activeLineIndex = 0
        fractionalTokenAccumulator = 0
        liveRecognizedSnippet = ""
        lastMatchTimestamp = Date()
        if isTrackingActive {
            restartActiveEngine()
        } else {
            statusHintText = "已回到开头"
        }
    }

    /// 用户点击悬浮框内任意一行，游标立即跳到该行行首继续跟读
    public func jumpToLine(_ line: PrompterDisplayLine) {
        cursorTokenIndex = line.startTokenIndex
        activeLineIndex = line.id
        fractionalTokenAccumulator = Double(cursorTokenIndex)
        lastMatchTimestamp = Date()
        if isTrackingActive && scrollMode == .voiceFollow {
            // 重置当前识别缓冲区，避免旧语音把游标拉回旧行
            startSpeechRecognitionSession()
        }
    }

    /// 退回上一句（按钮点击或语音说出“重来”时触发）
    public func stepBackwardLine() {
        let targetLineIdx = max(0, activeLineIndex - 1)
        guard displayLines.indices.contains(targetLineIdx) else {
            resetToStart()
            return
        }
        jumpToLine(displayLines[targetLineIdx])
        statusHintText = "已退回上一句"
    }

    // MARK: - Audio Buffer Entry (Called from CameraRecorderManager.audioQueue)

    /// 线程安全接收 `AVCaptureAudioDataOutput` 的实时音频帧
    public nonisolated func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard isAcceptingAudioBuffers, let request = activeRecognitionRequest else { return }
        request.appendAudioSampleBuffer(sampleBuffer)
    }

    // MARK: - Engine Switching

    private func restartActiveEngine() {
        teardownSpeechTask()
        stopConstantSpeedTimer()

        switch scrollMode {
        case .voiceFollow:
            requestSpeechPermissionAndStart()
        case .constantSpeed:
            startConstantSpeedTimer()
        }
    }

    // MARK: - Constant Speed Mode

    private func startConstantSpeedTimer() {
        statusHintText = "匀速滚动中 (\(Int(appearance.constantWordsPerMinute))字/分)"
        fractionalTokenAccumulator = Double(cursorTokenIndex)

        constantSpeedTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isTrackingActive, self.scrollMode == .constantSpeed else { return }
                let charsPerSec = max(1.0, self.appearance.constantWordsPerMinute / 60.0)
                self.fractionalTokenAccumulator += charsPerSec * 0.12
                let nextToken = min(self.aligner.tokens.count, Int(self.fractionalTokenAccumulator))
                if nextToken != self.cursorTokenIndex {
                    self.cursorTokenIndex = nextToken
                    self.activeLineIndex = ChineseScriptAligner.lineIndex(
                        forTokenCursor: nextToken,
                        in: self.displayLines
                    )
                }
                if self.isFinished {
                    self.pause()
                    self.statusHintText = "全稿朗读完毕"
                }
            }
        }
    }

    private func stopConstantSpeedTimer() {
        constantSpeedTimer?.invalidate()
        constantSpeedTimer = nil
    }

    // MARK: - Speech Recognition Mode (Mandarin On-Device First + Auto Fallback + 55s Seamless Rotation)

    private func requestSpeechPermissionAndStart() {
        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        if currentStatus == .authorized {
            speechAuthorized = true
            startSpeechRecognitionSession()
            return
        }

        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let granted = (authStatus == .authorized)
                self.speechAuthorized = granted
                if granted {
                    if self.isTrackingActive && self.scrollMode == .voiceFollow {
                        self.startSpeechRecognitionSession()
                    }
                } else {
                    self.scrollMode = .constantSpeed
                    self.statusHintText = "未开启语音识别权限，已自动切换为匀速提词"
                    if self.isTrackingActive {
                        self.startConstantSpeedTimer()
                    }
                }
            }
        }
    }

    private func startSpeechRecognitionSession() {
        teardownSpeechTask()

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
            ?? SFSpeechRecognizer()

        guard let recognizer = recognizer, recognizer.isAvailable else {
            statusHintText = "语音引擎暂不可用，已切换匀速滚动"
            scrollMode = .constantSpeed
            startConstantSpeedTimer()
            return
        }

        self.speechRecognizer = recognizer
        generationID += 1
        let expectedGen = generationID

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if preferOnDeviceRecognition && recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        // 注入当前文稿里的专有名词提示词，提升专业术语识别率
        let contextHints = extractContextualHints()
        if !contextHints.isEmpty {
            request.contextualStrings = contextHints
        }

        self.activeRecognitionRequest = request
        self.isAcceptingAudioBuffers = true
        self.taskStartTime = Date()
        self.statusHintText = "AI语速跟随中 · 开口即走，停顿即停"

        var receivedAnyResult = false

        activeRecognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)

            Task { @MainActor [weak self] in
                guard let self = self,
                      self.isTrackingActive,
                      self.scrollMode == .voiceFollow,
                      self.generationID == expectedGen else {
                    return
                }

                if let transcript = transcript, !transcript.isEmpty {
                    receivedAnyResult = true
                    self.handleLiveTranscript(transcript)
                }

                // 单次流式会话超过 52 秒且处于短暂停顿/更新时，主动平滑轮换新任务避免系统 60s 限制断流
                let sessionAge = Date().timeIntervalSince(self.taskStartTime)
                if isFinal || sessionAge > 52.0 {
                    self.startSpeechRecognitionSession()
                    return
                }

                if hasError {
                    // 若设备离线普通话语音包尚未下载完成导致首次报错，自动降级为混合识别重试一次
                    if !receivedAnyResult && self.preferOnDeviceRecognition {
                        self.preferOnDeviceRecognition = false
                        self.startSpeechRecognitionSession()
                    } else {
                        // 静音超时后自动无缝重连，保证主播思考停顿 10 秒再开口依然跟得上
                        self.startSpeechRecognitionSession()
                    }
                }
            }
        }
    }

    private func handleLiveTranscript(_ transcript: String) {
        liveRecognizedSnippet = String(transcript.suffix(14))
        let elapsed = Date().timeIntervalSince(lastMatchTimestamp)

        let outcome = aligner.align(
            recognizedTranscript: transcript,
            currentCursor: cursorTokenIndex,
            elapsedSinceLastMatch: elapsed,
            allowRedoVoiceCommand: appearance.voiceRedoCommandEnabled
        )

        if outcome.triggeredRedoCommand {
            stepBackwardLine()
            return
        }

        if outcome.matched {
            lastMatchTimestamp = Date()
            if outcome.cursorTokenIndex != cursorTokenIndex {
                cursorTokenIndex = outcome.cursorTokenIndex
                activeLineIndex = ChineseScriptAligner.lineIndex(
                    forTokenCursor: cursorTokenIndex,
                    in: displayLines
                )
            }
            if isFinished {
                statusHintText = "全稿已读完"
            }
        }
    }

    private func extractContextualHints() -> [String] {
        // 提取文稿中的英文术语或短句作为识别器上下文词表
        let lines = displayLines.prefix(24).map(\.text)
        return Array(lines.prefix(16))
    }

    private func teardownSpeechTask() {
        isAcceptingAudioBuffers = false
        activeRecognitionRequest?.endAudio()
        activeRecognitionRequest = nil
        activeRecognitionTask?.cancel()
        activeRecognitionTask = nil
    }
}
