import AVFoundation
import CoreMedia
import Foundation
import Speech

/// v3.0 旗舰级混合 AI 语速跟随引擎：
/// - **首选引擎：Sherpa-ONNX 离线流式中文 Zipformer-CTC (`sherpaStreaming`)**：
///   100~200ms 逐音节实时出字、零 60 秒断流、无需联网、无需额外苹果听写权限；
/// - **备用引擎：苹果原生端侧语音识别 (`appleNative`)**：
///   随时可在提词设置中一键切换；
/// - **实时 PCM RMS 声控防卡死兜底 + 跨句零等待跳抓**：
///   开口即走、闭嘴秒停、跳读下一句/下两段瞬间锁定；
/// - **暴露精确字符偏移 (`currentGlobalCharOffset`) 与实测语速**，直接驱动 120Hz `CADisplayLink` 逐像素丝滑滚屏。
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
    @Published public private(set) var activeEngineLabel: String = "Sherpa流式"
    @Published public private(set) var rawScriptText: String = ""
    @Published public private(set) var cursorTokenIndex: Int = 0
    @Published public private(set) var activeLineIndex: Int = 0
    @Published public private(set) var displayLines: [PrompterDisplayLine] = []
    @Published public private(set) var liveRecognizedSnippet: String = ""
    @Published public private(set) var statusHintText: String = "点击开始或直接录像即自动跟读"

    /// 实时麦克风声能 (0.0 ... 1.0) 与说话态
    @Published public private(set) var liveAudioLevel: Float = 0.0
    @Published public private(set) var isUserSpeaking: Bool = false

    public var appearance = PrompterAppearance() {
        didSet {
            let engineChanged = (oldValue.speechEngine != appearance.speechEngine)
            rebuildDisplayLines()
            if engineChanged && isTrackingActive && scrollMode == .voiceFollow {
                restartActiveEngine()
            }
        }
    }

    // MARK: - Internal Aligner & Engines

    private var aligner: ChineseScriptAligner = ChineseScriptAligner(scriptText: "")
    private var maxCharsPerLine: Int = 13

    private let sherpaASR = SherpaStreamingASR()
    private nonisolated(unsafe) var isUsingSherpaActive: Bool = false

    private var speechRecognizer: SFSpeechRecognizer?
    private nonisolated(unsafe) var activeRecognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private nonisolated(unsafe) var isAcceptingAppleBuffers: Bool = false
    private nonisolated(unsafe) var atomicLatestRMS: Float = 0.0
    private var activeRecognitionTask: SFSpeechRecognitionTask?
    private var taskStartTime: Date = .distantPast
    private var preferOnDeviceRecognition: Bool = true
    private var generationID: Int = 0

    // 语速学习、VAD 兜底与看门狗计时
    private var lastASRCallbackTime: Date = Date()
    private var lastASRMatchTime: Date = Date()
    private var lastSpeakingDetectedTime: Date = .distantPast
    private var continuousSpeakingWithoutASRSeconds: Double = 0.0
    private var adaptiveCharsPerSecond: Double = 3.8
    private var lastASRMatchedCursor: Int = 0
    private var lastTranscriptText: String = ""

    private var driverTimer: Timer?
    private var fractionalTokenAccumulator: Double = 0

    public init() {}

    public var isSherpaModelAvailable: Bool {
        sherpaASR.isModelAvailable
    }

    // MARK: - Script Binding & Layout

    public func loadScript(_ text: String, resetCursor: Bool = true) {
        rawScriptText = text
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
        teardownAllASREngines()
        stopDriverTimer()
        isUserSpeaking = false
        liveAudioLevel = 0
        statusHintText = "已暂停 · 点击继续或点任意字起读"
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

    private var visibleTokenRange: Range<Int>?
    private var recordingSegmentStartTokenIndex: Int = 0

    /// 对应剪映 setSpeechTrackingRange(start, end)：将当前屏幕可见字符区间同步为对齐滑动窗口，防重复词误跳行
    public func updateVisibleCharRange(start: Int, end: Int) {
        guard !aligner.tokens.isEmpty, end >= start else {
            visibleTokenRange = nil
            return
        }
        let startTok = aligner.tokens.first(where: { $0.charOffset >= start })?.index ?? 0
        let endTok = aligner.tokens.last(where: { $0.charOffset <= end })?.index ?? (aligner.tokens.count - 1)
        if endTok >= startTok {
            visibleTokenRange = startTok..<(endTok + 1)
        }
    }

    /// 对应剪映 C2847P6u 分段记录：开录时记录本段起读游标，重录可一键回退
    public func markRecordingSegmentStart() {
        recordingSegmentStartTokenIndex = cursorTokenIndex
    }

    public func rewindToRecordingSegmentStart() {
        jumpToTokenIndex(recordingSegmentStartTokenIndex)
        statusHintText = "已回退至本段起始位置"
    }

    /// 供 120Hz 像素滚动视图点击任意文字位置时，直接跳转到该字符对应的 Token 起读
    public func jumpToCharOffset(_ charOffset: Int) {
        guard !aligner.tokens.isEmpty else { return }
        let targetTokenIdx = aligner.tokens.first(where: { $0.charOffset >= charOffset })?.index
            ?? max(0, aligner.tokens.count - 1)
        jumpToTokenIndex(targetTokenIdx)
    }

    public func jumpToLine(_ line: PrompterDisplayLine) {
        jumpToTokenIndex(line.startTokenIndex)
    }

    private func jumpToTokenIndex(_ tokenIndex: Int) {
        let clamped = max(0, min(aligner.tokens.count, tokenIndex))
        cursorTokenIndex = clamped
        fractionalTokenAccumulator = Double(clamped)
        lastASRMatchedCursor = clamped
        activeLineIndex = ChineseScriptAligner.scrollTargetLineIndex(forTokenCursor: clamped, in: displayLines)
        let now = Date()
        lastASRMatchTime = now
        lastASRCallbackTime = now
        continuousSpeakingWithoutASRSeconds = 0

        if isTrackingActive && scrollMode == .voiceFollow {
            if isUsingSherpaActive {
                sherpaASR.resetStream()
            } else {
                startAppleSpeechSession()
            }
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

    public nonisolated func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        atomicLatestRMS = Self.computeNormalizedRMS(from: sampleBuffer)

        if isUsingSherpaActive {
            sherpaASR.appendAudioSampleBuffer(sampleBuffer)
        } else if isAcceptingAppleBuffers, let request = activeRecognitionRequest {
            request.appendAudioSampleBuffer(sampleBuffer)
        }
    }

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
        return Float(min(1.0, rms * 6.5))
    }

    // MARK: - Engine Lifecycle & Unified 10Hz Ticker

    private func restartActiveEngine() {
        teardownAllASREngines()
        stopDriverTimer()

        switch scrollMode {
        case .voiceFollow:
            if appearance.speechEngine == .sherpaStreaming && startSherpaStreamingSession() {
                startDriverTimer()
            } else {
                requestAppleSpeechPermissionAndStart()
                startDriverTimer()
            }
        case .constantSpeed:
            statusHintText = "匀速滚动中 (\(Int(appearance.constantWordsPerMinute))字/分)"
            fractionalTokenAccumulator = Double(cursorTokenIndex)
            startDriverTimer()
        }
    }

    private func startSherpaStreamingSession() -> Bool {
        generationID += 1
        let expectedGen = generationID
        let ok = sherpaASR.start { [weak self] transcript in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.isTrackingActive,
                      self.scrollMode == .voiceFollow,
                      self.generationID == expectedGen else {
                    return
                }
                self.lastASRCallbackTime = Date()
                self.continuousSpeakingWithoutASRSeconds = 0
                self.handleLiveTranscript(transcript)
            }
        }

        if ok {
            isUsingSherpaActive = true
            speechAuthorized = true
            activeEngineLabel = "Sherpa流式"
            statusHintText = "Sherpa 离线流式跟读中 · 极速响应"
            return true
        }
        return false
    }

    private func startDriverTimer() {
        stopDriverTimer()
        let dt: Double = 0.08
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

        let rawLevel = atomicLatestRMS
        liveAudioLevel = liveAudioLevel * 0.45 + rawLevel * 0.55
        let now = Date()
        let voiceThreshold: Float = 0.075
        if liveAudioLevel >= voiceThreshold {
            lastSpeakingDetectedTime = now
        }
        let speakingNow = now.timeIntervalSince(lastSpeakingDetectedTime) <= 0.36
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

        guard !isFinished else { return }

        let sinceLastASRCallback = now.timeIntervalSince(lastASRCallbackTime)
        let sinceLastASRMatch = now.timeIntervalSince(lastASRMatchTime)

        if speakingNow {
            if sinceLastASRCallback > 1.2 {
                continuousSpeakingWithoutASRSeconds += dt
            } else {
                continuousSpeakingWithoutASRSeconds = 0
            }

            // 仅在苹果系统语音模式下需要看门狗防静默断流
            if !isUsingSherpaActive && continuousSpeakingWithoutASRSeconds >= 2.2 {
                continuousSpeakingWithoutASRSeconds = 0
                lastASRCallbackTime = now
                startAppleSpeechSession()
            }

            // VAD 智能防卡顿兜底：开口说话且超过 1.15s 未命中锚点时，轻柔推进（闭嘴瞬间即停）
            if appearance.vadFallbackGlideEnabled && sinceLastASRMatch >= 1.15 {
                let glideRate = max(1.8, min(4.2, adaptiveCharsPerSecond * 0.60))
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

    // MARK: - Apple Native SFSpeechRecognizer (Fallback / Optional Engine)

    private func requestAppleSpeechPermissionAndStart() {
        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        if currentStatus == .authorized {
            speechAuthorized = true
            startAppleSpeechSession()
            return
        }

        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let granted = (authStatus == .authorized)
                self.speechAuthorized = granted
                if granted {
                    if self.isTrackingActive && self.scrollMode == .voiceFollow {
                        self.startAppleSpeechSession()
                    }
                } else {
                    self.scrollMode = .constantSpeed
                    self.statusHintText = "未开启语音识别权限，已切换匀速提词"
                }
            }
        }
    }

    private func startAppleSpeechSession() {
        teardownAppleSpeechTask()
        isUsingSherpaActive = false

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

        let contextHints = extractContextualHintsAroundCursor()
        if !contextHints.isEmpty {
            request.contextualStrings = contextHints
        }

        self.activeRecognitionRequest = request
        self.isAcceptingAppleBuffers = true
        self.taskStartTime = Date()
        self.lastTranscriptText = ""
        self.activeEngineLabel = "系统语音"
        self.statusHintText = "苹果原生语音跟读中 · 开口即走"

        var receivedAnyResult = false

        activeRecognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)

            Task { @MainActor [weak self] in
                guard let self = self,
                      self.isTrackingActive,
                      self.scrollMode == .voiceFollow,
                      !self.isUsingSherpaActive,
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

                let sessionAge = Date().timeIntervalSince(self.taskStartTime)
                if isFinal || sessionAge > 48.0 {
                    self.startAppleSpeechSession()
                    return
                }

                if hasError {
                    if !receivedAnyResult && self.preferOnDeviceRecognition {
                        self.preferOnDeviceRecognition = false
                        self.startAppleSpeechSession()
                    } else {
                        self.startAppleSpeechSession()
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
            allowRedoVoiceCommand: appearance.voiceRedoCommandEnabled,
            visibleTokenRange: visibleTokenRange
        )

        if outcome.triggeredRedoCommand {
            stepBackwardLine()
            return
        }

        if outcome.matched {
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

    private func teardownAppleSpeechTask() {
        isAcceptingAppleBuffers = false
        activeRecognitionRequest?.endAudio()
        activeRecognitionRequest = nil
        activeRecognitionTask?.cancel()
        activeRecognitionTask = nil
    }

    private func teardownAllASREngines() {
        isUsingSherpaActive = false
        sherpaASR.stop()
        teardownAppleSpeechTask()
    }
}
