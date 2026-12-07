import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Metal
import Photos
import UIKit

/// 统一管理：
/// 1. 单一 `AVCaptureSession` 同时驱动前置/后置相机取景与麦克风采集；
/// 2. 实时 GPU `CoreImage + Metal` 自然美颜渲染（供 `MTKView` 60fps 零拷贝预览）；
/// 3. `AVAssetWriter` 纯净美颜录像（只把美颜后的画面与人声写入 MP4，悬浮提词卡片绝不入画）；
/// 4. 将同一路麦克风 `CMSampleBuffer` 无缝分流给 `VoicePrompterTracker`，彻底杜绝录像与语音识别抢麦克风。
public final class CameraRecorderManager: NSObject, ObservableObject {

    // MARK: - Published UI State (Main Thread)

    @Published public private(set) var isSessionRunning: Bool = false
    @Published public private(set) var cameraAuthorized: Bool = false
    @Published public private(set) var micAuthorized: Bool = false
    @Published public var permissionAlertMessage: String?

    @Published public private(set) var cameraPosition: AVCaptureDevice.Position = .front
    @Published public private(set) var resolutionPreset: VideoResolutionPreset = .hd1080p
    @Published public private(set) var zoomDisplayLabel: String = "0.5x"
    @Published public private(set) var isWideZoomSelected: Bool = true
    @Published public var exposureBias: Float = 0.0
    @Published public var isGridVisible: Bool = false
    @Published public var isScreenFillLightOn: Bool = false

    @Published public var beautyParams: BeautyParameters = .naturalDefault {
        didSet {
            beautyEngine.parameters = beautyParams
            syncGPUPixelParameters(params: beautyParams)
        }
    }

    /// 长按画面临时对比无美颜原图
    public func setTemporaryBypassBeauty(_ bypass: Bool) {
        isBypassingBeauty = bypass
        if bypass {
            var temp = beautyParams
            temp.isEnabled = false
            beautyEngine.parameters = temp
        } else {
            beautyEngine.parameters = beautyParams
            syncGPUPixelParameters(params: beautyParams)
        }
    }

    private func syncGPUPixelParameters(params: BeautyParameters) {
        gpuPixelBridge.updateSmooth(
            Float(params.skinSmoothing),
            whiten: Float(params.skinWhitening),
            sharpen: Float(params.clarity),
            faceSlim: Float(params.faceSlimming),
            eyeEnlarge: Float(params.eyeEnlarging),
            lipstick: Float(params.lipstick),
            blusher: Float(params.blusher)
        )
    }

    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var recordingDurationSeconds: Int = 0
    @Published public private(set) var lastSavedThumbnail: UIImage?
    @Published public var statusToastMessage: String?

    // MARK: - Shared GPU & Filter Objects

    public let metalDevice: MTLDevice?
    public let metalCommandQueue: MTLCommandQueue?
    public let ciContext: CIContext
    public let beautyEngine = BeautyFilterEngine(initial: .naturalDefault)
    private let gpuPixelBridge = GPUPixelBeautyBridge()
    private var isBypassingBeauty: Bool = false

    /// 供 `MetalCameraPreview` 订阅最新美颜帧（在 `videoQueue` 回调，内部直推 `MTKView`）
    public var onPreviewImage: ((CIImage) -> Void)?

    /// 供 `VoicePrompterTracker` 订阅同一路麦克风音频帧
    public var onAudioSampleBuffer: ((CMSampleBuffer) -> Void)?

    // MARK: - Capture Internals

    private let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.audio", qos: .userInteractive)
    private let writerQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.writer", qos: .userInitiated)

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private var isSessionConfigured = false

    // MARK: - AssetWriter Internals (Protected by writerQueue)

    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var isWritingActive: Bool = false
    private var hasStartedWriterSession: Bool = false
    private var recordingStartPTS: CMTime = .invalid
    private var currentOutputURL: URL?
    private var recordingTimer: Timer?

    // MARK: - Init

    public override init() {
        let device = MTLCreateSystemDefaultDevice()
        self.metalDevice = device
        let queue = device?.makeCommandQueue()
        self.metalCommandQueue = queue

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let queue = queue {
            self.ciContext = CIContext(mtlCommandQueue: queue, options: [
                .workingColorSpace: sRGB,
                .outputColorSpace: sRGB,
                .cacheIntermediates: false
            ])
        } else {
            self.ciContext = CIContext(options: [
                .workingColorSpace: sRGB,
                .cacheIntermediates: false
            ])
        }
        super.init()
        beautyEngine.parameters = beautyParams
        syncGPUPixelParameters(params: beautyParams)
    }

    // MARK: - Lifecycle & Permissions

    public func prepareAndStart() {
        Task {
            let camGranted = await Self.requestMediaPermission(for: .video)
            let micGranted = await Self.requestMediaPermission(for: .audio)

            await MainActor.run {
                self.cameraAuthorized = camGranted
                self.micAuthorized = micGranted
                if !camGranted {
                    self.permissionAlertMessage = "请在系统「设置 → 开拍提词」中开启相机权限，以便预览美颜与录制视频。"
                } else if !micGranted {
                    self.permissionAlertMessage = "未开启麦克风权限：录像将无声音且无法使用 AI 语速跟随。"
                }
            }

            guard camGranted else { return }

            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.configureAudioSession()
                if !self.isSessionConfigured {
                    self.configureCaptureSessionLocked(includeAudio: micGranted)
                }
                if !self.captureSession.isRunning {
                    self.captureSession.startRunning()
                    DispatchQueue.main.async {
                        self.isSessionRunning = true
                    }
                }
            }
        }
    }

    public func stopSession() {
        if isRecording {
            stopRecording()
        }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
                DispatchQueue.main.async {
                    self.isSessionRunning = false
                }
            }
        }
    }

    private static func requestMediaPermission(for mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: mediaType)
        default:
            return false
        }
    }

    private func configureAudioSession() {
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(
                .playAndRecord,
                mode: .videoRecording,
                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
            )
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            // 保持静默降级，不阻断画面预览
        }
    }

    private func configureCaptureSessionLocked(includeAudio: Bool) {
        captureSession.beginConfiguration()
        captureSession.automaticallyConfiguresApplicationAudioSession = false

        applySessionPresetLocked(resolutionPreset)

        // 1. 视频输入
        if let oldVideo = currentVideoInput {
            captureSession.removeInput(oldVideo)
            currentVideoInput = nil
        }
        if let cameraDevice = selectCameraDevice(for: cameraPosition),
           let videoInput = try? AVCaptureDeviceInput(device: cameraDevice),
           captureSession.canAddInput(videoInput) {
            captureSession.addInput(videoInput)
            currentVideoInput = videoInput
            configureDefaultDeviceParameters(cameraDevice, position: cameraPosition)
        }

        // 2. 音频输入（录像与语音跟随共用）
        if includeAudio && currentAudioInput == nil {
            if let audioDevice = AVCaptureDevice.default(for: .audio),
               let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
               captureSession.canAddInput(audioInput) {
                captureSession.addInput(audioInput)
                currentAudioInput = audioInput
            }
        }

        // 3. 视频帧输出 (32BGRA 供 CoreImage/Metal 零转换渲染)
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if !captureSession.outputs.contains(videoDataOutput),
           captureSession.canAddOutput(videoDataOutput) {
            captureSession.addOutput(videoDataOutput)
        }

        // 4. 音频帧输出
        if includeAudio {
            audioDataOutput.setSampleBufferDelegate(self, queue: audioQueue)
            if !captureSession.outputs.contains(audioDataOutput),
               captureSession.canAddOutput(audioDataOutput) {
                captureSession.addOutput(audioDataOutput)
            }
        }

        updateVideoOutputConnectionLocked()
        captureSession.commitConfiguration()
        isSessionConfigured = true
    }

    private func selectCameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if position == .back {
            if let triple = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) {
                return triple
            }
            if let dualWide = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back) {
                return dualWide
            }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    private func configureDefaultDeviceParameters(_ device: AVCaptureDevice, position: AVCaptureDevice.Position) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isLowLightBoostSupported {
                device.automaticallyEnablesLowLightBoostWhenAvailable = true
            }
            applyZoomLocked(to: device, position: position, wideMode: true)
            device.unlockForConfiguration()
        } catch {}
    }

    private func updateVideoOutputConnectionLocked() {
        guard let connection = videoDataOutput.connection(with: .video) else { return }
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        } else {
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = (cameraPosition == .front)
        }
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = (cameraPosition == .back) ? .standard : .off
        }
    }

    private func applySessionPresetLocked(_ preset: VideoResolutionPreset) {
        switch preset {
        case .uhd4k:
            if captureSession.canSetSessionPreset(.hd4K3840x2160) {
                captureSession.sessionPreset = .hd4K3840x2160
            } else if captureSession.canSetSessionPreset(.hd1920x1080) {
                captureSession.sessionPreset = .hd1920x1080
            }
        case .hd1080p:
            if captureSession.canSetSessionPreset(.hd1920x1080) {
                captureSession.sessionPreset = .hd1920x1080
            } else {
                captureSession.sessionPreset = .high
            }
        }
    }

    // MARK: - Camera Controls (Flip / Resolution / Zoom / Exposure / Focus)

    public func flipCamera() {
        guard !isRecording else {
            showToast("录制过程中无法切换前后镜头")
            return
        }
        let nextPos: AVCaptureDevice.Position = (cameraPosition == .front) ? .back : .front
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.captureSession.beginConfiguration()
            if let current = self.currentVideoInput {
                self.captureSession.removeInput(current)
                self.currentVideoInput = nil
            }
            if let newDevice = self.selectCameraDevice(for: nextPos),
               let newInput = try? AVCaptureDeviceInput(device: newDevice),
               self.captureSession.canAddInput(newInput) {
                self.captureSession.addInput(newInput)
                self.currentVideoInput = newInput
                self.cameraPosition = nextPos
                self.configureDefaultDeviceParameters(newDevice, position: nextPos)
            }
            self.applySessionPresetLocked(self.resolutionPreset)
            self.updateVideoOutputConnectionLocked()
            self.captureSession.commitConfiguration()

            DispatchQueue.main.async {
                self.cameraPosition = nextPos
                self.exposureBias = 0.0
            }
        }
    }

    public func toggleResolution() {
        guard !isRecording else {
            showToast("请先停止当前录制再切换清晰度")
            return
        }
        let next: VideoResolutionPreset = (resolutionPreset == .hd1080p) ? .uhd4k : .hd1080p
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.captureSession.beginConfiguration()
            var applied: VideoResolutionPreset = next
            if next == .uhd4k && !self.captureSession.canSetSessionPreset(.hd4K3840x2160) {
                applied = .hd1080p
                DispatchQueue.main.async {
                    self.showToast("当前镜头最高支持 1080P 高清录制")
                }
            }
            self.applySessionPresetLocked(applied)
            self.updateVideoOutputConnectionLocked()
            self.captureSession.commitConfiguration()
            DispatchQueue.main.async {
                self.resolutionPreset = applied
            }
        }
    }

    /// 切换右侧 0.5x（广角显脸小）与 1.0x（标准人像）视角
    public func toggleZoomPreset() {
        let targetWide = !isWideZoomSelected
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.currentVideoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                self.applyZoomLocked(to: device, position: self.cameraPosition, wideMode: targetWide)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    private func applyZoomLocked(to device: AVCaptureDevice, position: AVCaptureDevice.Position, wideMode: Bool) {
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let targetFactor: CGFloat
        let label: String

        if !switchOvers.isEmpty {
            // 后置多摄虚拟镜头：1.0 为超广角(0.5x)，首个 switchOver (通常 2.0) 为主摄(1x)
            if wideMode {
                targetFactor = device.minAvailableVideoZoomFactor
                label = "0.5x"
            } else {
                targetFactor = min(switchOvers[0], device.maxAvailableVideoZoomFactor)
                label = "1x"
            }
        } else {
            // 前置自拍镜头：1.0 为满画幅大广角（头肩自然显脸小，对应开拍 0.5x 广角视角），1.28 为标准半身近景
            if wideMode {
                targetFactor = device.minAvailableVideoZoomFactor
                label = "0.5x"
            } else {
                targetFactor = min(1.28, device.maxAvailableVideoZoomFactor)
                label = "1x"
            }
        }

        let clamped = max(device.minAvailableVideoZoomFactor, min(targetFactor, device.maxAvailableVideoZoomFactor))
        device.ramp(toVideoZoomFactor: clamped, withRate: 8.0)

        DispatchQueue.main.async {
            self.isWideZoomSelected = wideMode
            self.zoomDisplayLabel = label
        }
    }

    public func setExposureCompensation(_ bias: Float) {
        exposureBias = bias
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.currentVideoInput?.device else { return }
            let clamped = max(device.minExposureTargetBias, min(bias, device.maxExposureTargetBias))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// 点击画面自动对焦与测光（normalizedPoint: 0...1 屏幕归一化坐标）
    public func focusAndExpose(at normalizedPoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.currentVideoInput?.device else { return }
            // 竖屏前置镜像下转换到传感器焦点坐标
            let deviceX = max(0, min(1, normalizedPoint.y))
            let deviceY = self.cameraPosition == .front
                ? max(0, min(1, normalizedPoint.x))
                : max(0, min(1, 1.0 - normalizedPoint.x))
            let focusPoint = CGPoint(x: deviceX, y: deviceY)

            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = focusPoint
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = focusPoint
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - Pure Beautified Video Recording (No Teleprompter UI in Saved Video!)

    public func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    public func startRecording() {
        guard !isRecording else { return }
        let tempFileName = "KaipaiTake_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6)).mp4"
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(tempFileName)
        try? FileManager.default.removeItem(at: outputURL)

        let fallbackAudioSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128_000
        ]
        let audioSettings: [String: Any]
        if let recommended = audioDataOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mp4),
           !recommended.isEmpty {
            audioSettings = recommended
        } else {
            audioSettings = fallbackAudioSettings
        }
        let hasAudio = (currentAudioInput != nil) && micAuthorized
        let is4K = (resolutionPreset == .uhd4k)

        writerQueue.async { [weak self] in
            guard let self = self else { return }
            self.currentOutputURL = outputURL
            self.assetWriter = nil
            self.videoWriterInput = nil
            self.audioWriterInput = nil
            self.pixelBufferAdaptor = nil
            self.hasStartedWriterSession = false
            self.recordingStartPTS = .invalid
            self.pendingAudioSettings = hasAudio ? audioSettings : nil
            self.pendingIs4K = is4K
            self.isWritingActive = true

            DispatchQueue.main.async {
                self.isRecording = true
                self.recordingDurationSeconds = 0
                self.startDurationTimer()
            }
        }
    }

    private var pendingAudioSettings: [String: Any]?
    private var pendingIs4K: Bool = false

    public func stopRecording() {
        guard isRecording else { return }
        stopDurationTimer()
        DispatchQueue.main.async {
            self.isRecording = false
        }

        writerQueue.async { [weak self] in
            guard let self = self else { return }
            self.isWritingActive = false

            guard let writer = self.assetWriter, self.hasStartedWriterSession else {
                self.cleanupWriterObjectsLocked()
                return
            }

            let savedURL = self.currentOutputURL
            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()

            writer.finishWriting { [weak self] in
                guard let self = self else { return }
                let status = writer.status
                self.writerQueue.async {
                    self.cleanupWriterObjectsLocked()
                }
                if status == .completed, let fileURL = savedURL {
                    self.saveRecordedVideoToPhotos(fileURL: fileURL)
                } else {
                    DispatchQueue.main.async {
                        self.showToast("视频保存失败，请重试")
                    }
                }
            }
        }
    }

    private func cleanupWriterObjectsLocked() {
        assetWriter = nil
        videoWriterInput = nil
        audioWriterInput = nil
        pixelBufferAdaptor = nil
        hasStartedWriterSession = false
        recordingStartPTS = .invalid
        currentOutputURL = nil
    }

    /// 在收到第一帧真实美颜视频尺寸时惰性初始化 `AVAssetWriter`，确保宽高 100% 匹配且无首帧黑屏
    private func setupAssetWriterIfNeededLocked(width: Int, height: Int, firstVideoPTS: CMTime) -> Bool {
        if hasStartedWriterSession {
            return assetWriter?.status == .writing
        }
        guard let outputURL = currentOutputURL else { return false }

        do {
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            let bitrate = pendingIs4K ? 30_000_000 : 14_000_000
            let evenWidth = max(2, (width / 2) * 2)
            let evenHeight = max(2, (height / 2) * 2)

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: evenWidth,
                AVVideoHeightKey: evenHeight,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]

            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true

            let sourcePixelBufferAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: evenWidth,
                kCVPixelBufferHeightKey as String: evenHeight,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferCGImageCompatibilityKey as String: true
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vInput,
                sourcePixelBufferAttributes: sourcePixelBufferAttributes
            )

            guard writer.canAdd(vInput) else { return false }
            writer.add(vInput)

            var aInput: AVAssetWriterInput?
            if let aSettings = pendingAudioSettings {
                let candidate = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
                candidate.expectsMediaDataInRealTime = true
                if writer.canAdd(candidate) {
                    writer.add(candidate)
                    aInput = candidate
                }
            }

            guard writer.startWriting() else { return false }
            writer.startSession(atSourceTime: firstVideoPTS)

            self.assetWriter = writer
            self.videoWriterInput = vInput
            self.audioWriterInput = aInput
            self.pixelBufferAdaptor = adaptor
            self.recordingStartPTS = firstVideoPTS
            self.hasStartedWriterSession = true
            return true
        } catch {
            return false
        }
    }

    private func saveRecordedVideoToPhotos(fileURL: URL) {
        // 先生成缩略图供左下角展示
        let asset = AVURLAsset(url: fileURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        if let cgImg = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            let thumb = UIImage(cgImage: cgImg)
            DispatchQueue.main.async {
                self.lastSavedThumbnail = thumb
            }
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    self?.permissionAlertMessage = "未能写入相册：请在系统设置中允许「开拍提词」添加照片。"
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            }) { success, _ in
                try? FileManager.default.removeItem(at: fileURL)
                DispatchQueue.main.async {
                    if success {
                        self?.showToast("美颜成片已保存至系统相册（不含提词字幕）")
                    } else {
                        self?.showToast("保存到相册失败，请检查存储空间")
                    }
                }
            }
        }
    }

    private func startDurationTimer() {
        stopDurationTimer()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            self.recordingDurationSeconds += 1
        }
    }

    private func stopDurationTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    public func showToast(_ message: String) {
        statusToastMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.statusToastMessage == message {
                self?.statusToastMessage = nil
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutput & AVCaptureAudioDataOutput Delegate

extension CameraRecorderManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoDataOutput {
            handleVideoSampleBuffer(sampleBuffer)
        } else if output === audioDataOutput {
            handleAudioSampleBuffer(sampleBuffer)
        }
    }

    private func handleVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        let activeParams = beautyEngine.parameters
        let beautifiedImage: CIImage

        if !isBypassingBeauty && activeParams.isEnabled && activeParams.needsGPUPixelPass,
           let gpOutput = gpuPixelBridge.processPixelBuffer(pixelBuffer) {
            // 双引擎链路：GPUPixel (106点瘦脸/大眼/口红/腮红 + 高反差磨皮美白) -> Vision/Metal (去法令纹/淡黑眼圈/色彩滤镜)
            beautifiedImage = beautyEngine.processPostGPUPixel(gpOutput)
        } else {
            let rawImage = CIImage(cvPixelBuffer: pixelBuffer)
            beautifiedImage = beautyEngine.process(rawImage)
        }

        // 1. 推送实时美颜画面到 MTKView 屏幕预览
        onPreviewImage?(beautifiedImage)

        // 2. 若正在录像，把同一帧纯净美颜画面（不含任何 UI 提词文字）编码写入 MP4
        let extent = beautifiedImage.extent
        let frameWidth = Int(extent.width)
        let frameHeight = Int(extent.height)
        guard frameWidth > 0, frameHeight > 0 else { return }

        writerQueue.async { [weak self] in
            guard let self = self, self.isWritingActive else { return }
            guard self.setupAssetWriterIfNeededLocked(width: frameWidth, height: frameHeight, firstVideoPTS: pts) else {
                return
            }
            guard let vInput = self.videoWriterInput,
                  let adaptor = self.pixelBufferAdaptor,
                  vInput.isReadyForMoreMediaData,
                  let pool = adaptor.pixelBufferPool else {
                return
            }

            var outputBufferOpt: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputBufferOpt)
            guard status == kCVReturnSuccess, let outputBuffer = outputBufferOpt else { return }

            self.ciContext.render(
                beautifiedImage,
                to: outputBuffer,
                bounds: extent,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            )
            adaptor.append(outputBuffer, withPresentationTime: pts)
        }
    }

    private func handleAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        // 1. 实时分流给本地语音跟随引擎
        onAudioSampleBuffer?(sampleBuffer)

        // 2. 若正在录像且首帧视频已落盘，同步写入视频音轨
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        writerQueue.async { [weak self] in
            guard let self = self,
                  self.isWritingActive,
                  self.hasStartedWriterSession,
                  self.recordingStartPTS.isValid,
                  CMTimeCompare(pts, self.recordingStartPTS) >= 0,
                  let aInput = self.audioWriterInput,
                  aInput.isReadyForMoreMediaData else {
                return
            }
            aInput.append(sampleBuffer)
        }
    }
}
