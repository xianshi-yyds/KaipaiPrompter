import AVFoundation
import CoreMedia
import Foundation
import Speech

/// 新一代防断流、防卡死的混合式 AI 语速跟随引擎 (v2)：
/// 1. **端侧流式语音锚定 (`SFSpeechRecognizer` + `ChineseScriptAligner` v2)**：
///    多尺度拼音容错 + 跨句零等待跳抓，哪怕跳过一整句直接读下一句也能瞬移接住；
/// 2. **实时 PCM 麦克风音量 VAD 检测 (`isUserSpeaking` & `liveAudioLevel`)**：
///    50ms 内感知你是否在开口，说话才走、闭嘴秒停；
/// 3. **识别静默卡死看门狗 (Watchdog Hot-Restart)**：
///    如果监测到你持续在说话超过 2.2 秒而苹果语音识别回调没动静，后台毫秒级无缝重建识别任务，彻底杜绝“说着说着突然不跟了”；
/// 4. **智能声控语速兜底推进 (Adaptive VAD Glide)**：
///    当你临场加戏或说生僻英文词导致语音识别短暂超过 1.1 秒未锁定锚点时，只要检测到你在说话，按你实测语速的 62% 轻柔推进（闭嘴立刻刹停），一回到正文立刻被 ASR 精准拉齐！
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

    /// 实时麦克风声能 (0.0 ... 1.0) 与说话态，供悬浮框绿色声波点实时反馈
    @Published public private(set) var liveAudioLevel: Float = 0.0
    @Published public private(set) var isUserSpeaking: Bool = false

    public var appearance = PrompterAppearance() {
        didSet {
            rebuildDisplayLines()
        }
    }

    // MARK: - Internal Aligner & Layout State

    private var aligner: ChineseScriptAligner = ChineseScriptAligner(scriptText: "")
    private var maxCharsPerLine: Int = 13

    // MARK: - Speech Recognition & Watchdog Internals

    private var speechRecognizer: SFSpeechRecognizer?
    private nonisolated(unsafe) var activeRecognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private nonisolated(unsafe) var isAcceptingAudioBuffers: Bool = false
    private nonisolated(unsafe) var atomicLatestRMS: Float = 0.0
    private var activeRecognitionTask: SFSpeechRecognitionTask?
    private var taskStartTime: Date = .distantPast
    private var preferOnDeviceRecognition: Bool = true
    private var generationID: Int = 0

    // 语速学习、VAD 防卡死与看门狗计时状态
    private var lastASRCallbackTime: Date = Date()
    private var lastASRMatchTime: Date = Date()
    private var lastSpeakingDetectedTime: Date = .distantPast
    private var continuousSpeakingWithoutASRSeconds: Double = 0.0
    private var adaptiveCharsPerSecond: Double = 3.6
    private var lastASRMatchedCursor: Int = 0
    private var lastTranscriptText: String = ""

    // 统一 10Hz 驱动定时器（匀速模式驱动 + 语音模式 VAD 声波/兜底滑行/卡死热重启）
    private var driverTimer: Timer?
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
            lastASRMatchedCursor = 0
            liveRecognizedSnippet = ""
        } else {
            cursorTokenIndex = min(cursorTokenIndex, aligner.tokens.count)
            fractionalTokenAccumulator = Double(cursorTokenIndex)
            activeLineIndex = ChineseScriptAligner.scrollTargetLineIndex(forTokenCursor: cursorTokenIndex, in: displayLines)
        }
    }

    public func updateCardMetrics(cardWidth: CGFloat, fontSize: CGFloat) {
        let usableWidth = max(140, cardWidth - 36)
        let estimatedChars = max(7, min(24, Int(floor(usableWidth / (fontSize * 1.05)))))
        if estimatedChars != maxCharsPerLine {
            maxCharsPerLine = estimatedChars
            rebuildDisplayLines()
        }
    }

    private func rebuildDisplayLines() {
        displayLines = aligner.buildDisplayLines(maxCharsPerLine: maxCharsPerLine)
        activeLineIndex = ChineseScriptAligner.scrollTargetLineIndex(forTokenCursor: cursorTokenIndex, in: displayLines)
    }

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
        let now = Date()
        lastASRCallbackTime = now
        lastASRMatchTime = now
        continuousSpeakingWithoutASRSeconds = 0
        fractionalTokenAccumulator = Double(cursorTokenIndex)
        restartActiveEngine()
    }

    public func pause() {
        isTrackingActive = false
        teardownSpeechTask()
        stopDriverTimer()
        isUserSpeaking = false
        liveAudioLevel = 0
        statusHintText = "已暂停 · 点击继续或点任意行起读"
    }

    public func resetToStart() {
        cursorTokenIndex = 0
        activeLineIndex = 0
        fractionalTokenAccumulator = 0
        lastASRMatchedCursor = 0
        liveRecognizedSnippet = ""
        let now = Date()
        lastASRCallbackTime = now
        lastASRMatchTime = now
        continuousSpeakingWithoutASRSeconds = 0
        if isTrackingActive {
            restartActiveEngine()
        } else {
            statusHintText = "已回到开头"
        }
    }

    /// 点击任意一行立刻跳到该行行首，并清空旧语音缓冲避免被拉回旧行
    public func jumpToLine(_ line: PrompterDisplayLine) {
        cursorTokenIndex = line.startTokenIndex
        fractionalTokenAccumulator = Double(cursorTokenIndex)
        lastASRMatchedCursor = cursorTokenIndex
        activeLineIndex = line.id
        let now = Date()
        lastASRMatchTime = now
        lastASRCallbackTime = now
        continuousSpeakingWithoutASRSeconds = 0
        if isTrackingActive && scrollMode == .voiceFollow {
            startSpeechRecognitionSession()
        }
    }

    /// 退回上一句（或语音说出“重来”）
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

    /// 线程安全接收 `AVCaptureAudioDataOutput` 音频帧：同步送给语音识别 + 计算实时 RMS 说话能量
    public nonisolated func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        atomicLatestRMS = Self.computeNormalizedRMS(from: sampleBuffer)
        guard isAcceptingAudioBuffers, let request = activeRecognitionRequest else { return }
        request.appendAudioSampleBuffer(sampleBuffer)
    }

    /// 从 Linear PCM `CMSampleBuffer` 高效抽样计算归一化音量 RMS (0.0 ... 1.0)
    private nonisolated static func computeNormalizedRMS(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return 0
        }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return 0
        }

        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let rawPtr = dataPointer, lengthAtOffset > 0 else {
            return 0
        }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        var sumSquares: Double = 0
        var count: Int = 0

        if isFloat && asbd.mBitsPerChannel == 32 {
            let sampleCount = lengthAtOffset / MemoryLayout<Float>.size
            let strideStep = max(1, sampleCount / 128)
            rawPtr.withMemoryRebound(to: Float.self, capacity: sampleCount) { ptr in
                var i = 0
                while i < sampleCount {
                    let v = Double(ptr[i])
                    sumSquares += v * v
                    count += 1
                    i += strideStep
                }
            }
        } else if asbd.mBitsPerChannel == 16 {
            let sampleCount = lengthAtOffset / MemoryLayout<Int16>.size
            let strideStep = max(1, sampleCount / 128)
            rawPtr.withMemoryRebound(to: Int16.self, capacity: sampleCount) { ptr in
                var i = 0
                while i < sampleCount {
                    let v = Double(ptr[i]) / 32768.0
                    sumSquares += v * v
                    count += 1
                    i += strideStep
                }
            }
        } else {
            return 0
        }

        guard count > 0 else { return 0 }
        let rms = sqrt(sumSquares / Double(count))
        // 将人声典型 RMS (0.008 ... 0.18) 放大映射到 0.0 ... 1.0 便于可视化和阈值判断
        return Float(min(1.0, rms * 6.5))
    }

    // MARK: - Engine Lifecycle & Unified 10Hz Ticker

    private func restartActiveEngine() {
        teardownSpeechTask()
        stopDriverTimer()

        switch scrollMode {
        case .voiceFollow:
            requestSpeechPermissionAndStart()
            startDriverTimer()
        case .constantSpeed:
            statusHintText = "匀速滚动中 (\(Int(appearance.constantWordsPerMinute))字/分)"
            fractionalTokenAccumulator = Double(cursorTokenIndex)
            startDriverTimer()
        }
    }

    private func startDriverTimer() {
        stopDriverTimer()
        let dt: Double = 0.10
        driverTimer = Timer.scheduledTimer(withTimeInterval: dt, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDriverTick(dt: dt)
            }
        }
    }

    private func stopDriverTimer() {
        driverTimer?.invalidate()
        driverTimer = nil
    }

    private func handleDriverTick(dt: Double) {
        guard isTrackingActive else { return }

        // 更新实时麦克风音量与说话状态（带 380ms 尾音平滑，防止词间微停顿闪烁）
        let rawLevel = atomicLatestRMS
        liveAudioLevel = liveAudioLevel * 0.45 + rawLevel * 0.55
        let now = Date()
        let voiceThreshold: Float = 0.075
        if liveAudioLevel >= voiceThreshold {
            lastSpeakingDetectedTime = now
        }
        let speakingNow = now.timeIntervalSince(lastSpeakingDetectedTime) <= 0.38
        isUserSpeaking = speakingNow

        if scrollMode == .constantSpeed {
            let charsPerSec = max(1.0, appearance.constantWordsPerMinute / 60.0)
            fractionalTokenAccumulator += charsPerSec * dt
            let nextTok = min(aligner.tokens.count, Int(fractionalTokenAccumulator))
            applyCursorAdvance(to: nextTok)
            if isFinished {
                pause()
                statusHintText = "全稿朗读完毕"
            }
            return
        }

        // === AI 语速跟随模式：看门狗防卡死 + VAD 声控柔滑兜底 ===
        guard !isFinished else { return }

        let sinceLastASRCallback = now.timeIntervalSince(lastASRCallbackTime)
        let sinceLastASRMatch = now.timeIntervalSince(lastASRMatchTime)

        if speakingNow {
            if sinceLastASRCallback > 1.2 {
                continuousSpeakingWithoutASRSeconds += dt
            } else {
                continuousSpeakingWithoutASRSeconds = 0
            }

            // 1. 识别引擎静默卡死看门狗：持续在说话但苹果 ASR 超过 2.2 秒无任何新回调 -> 毫秒级无缝热重启！
            if continuousSpeakingWithoutASRSeconds >= 2.2 {
                continuousSpeakingWithoutASRSeconds = 0
                lastASRCallbackTime = now
                startSpeechRecognitionSession()
            }

            // 2. 智能声控兜底滑行（仅在开口说话且超过 1.1s 尚未触发精确字词锁定时，轻柔推进，闭嘴秒停！）
            if appearance.vadFallbackGlideEnabled && sinceLastASRMatch >= 1.1 {
                let glideRate = max(1.8, min(4.2, adaptiveCharsPerSecond * 0.62))
                fractionalTokenAccumulator = max(fractionalTokenAccumulator, Double(cursorTokenIndex)) + glideRate * dt
                let nextTok = min(aligner.tokens.count, Int(fractionalTokenAccumulator))
                if nextTok > cursorTokenIndex {
                    applyCursorAdvance(to: nextTok)
                }
            }
        } else {
            continuousSpeakingWithoutASRSeconds = 0
        }
    }

    private func applyCursorAdvance(to newTokenIndex: Int) {
        let clamped = max(0, min(aligner.tokens.count, newTokenIndex))
        if clamped != cursorTokenIndex {
            cursorTokenIndex = clamped
            activeLineIndex = ChineseScriptAligner.scrollTargetLineIndex(
                forTokenCursor: clamped,
                in: displayLines
            )
        }
    }

    // MARK: - Speech Recognition Mode (On-Device Preferred + Seamless Auto-Rotate)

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
                    self.statusHintText = "未开启语音识别权限，已切换匀速提词"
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

        // 围绕当前阅读位置注入前后短句作为热词上下文，显著提高普通话专有名词识别准确度
        let contextHints = extractContextualHintsAroundCursor()
        if !contextHints.isEmpty {
            request.contextualStrings = contextHints
        }

        self.activeRecognitionRequest = request
        self.isAcceptingAudioBuffers = true
        self.taskStartTime = Date()
        self.lastTranscriptText = ""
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
                    if transcript != self.lastTranscriptText {
                        self.lastTranscriptText = transcript
                        self.lastASRCallbackTime = Date()
                        self.continuousSpeakingWithoutASRSeconds = 0
                        self.handleLiveTranscript(transcript)
                    }
                }

                // 主动在 48 秒前平滑轮换识别会话，避免触发苹果 1 分钟断流
                let sessionAge = Date().timeIntervalSince(self.taskStartTime)
                if isFinal || sessionAge > 48.0 {
                    self.startSpeechRecognitionSession()
                    return
                }

                if hasError {
                    if !receivedAnyResult && self.preferOnDeviceRecognition {
                        self.preferOnDeviceRecognition = false
                        self.startSpeechRecognitionSession()
                    } else {
                        self.startSpeechRecognitionSession()
                    }
                }
            }
        }
    }

    private func handleLiveTranscript(_ transcript: String) {
        liveRecognizedSnippet = String(transcript.suffix(12))
        let now = Date()
        let elapsed = now.timeIntervalSince(lastASRMatchTime)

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
            // 实时学习主播的自然口播语速（供 VAD 防卡死兜底使用）
            let deltaChars = outcome.cursorTokenIndex - lastASRMatchedCursor
            if deltaChars > 1 && deltaChars < 30 && elapsed > 0.25 && elapsed < 5.0 {
                let instantRate = Double(deltaChars) / elapsed
                let clampedRate = max(2.0, min(6.8, instantRate))
                adaptiveCharsPerSecond = adaptiveCharsPerSecond * 0.7 + clampedRate * 0.3
            }

            lastASRMatchTime = now
            lastASRMatchedCursor = outcome.cursorTokenIndex
            fractionalTokenAccumulator = Double(outcome.cursorTokenIndex)
            applyCursorAdvance(to: outcome.cursorTokenIndex)

            if isFinished {
                statusHintText = "全稿已读完"
            } else if outcome.jumpedAcrossSentences {
                statusHintText = "已自动追上你的新段落"
            }
        }
    }

    private func extractContextualHintsAroundCursor() -> [String] {
        guard !displayLines.isEmpty else { return [] }
        let start = max(0, activeLineIndex - 1)
        let end = min(displayLines.count, activeLineIndex + 16)
        return Array(displayLines[start..<end].map(\.text))
    }

    private func teardownSpeechTask() {
        isAcceptingAudioBuffers = false
        activeRecognitionRequest?.endAudio()
        activeRecognitionRequest = nil
        activeRecognitionTask?.cancel()
        activeRecognitionTask = nil
    }
}
