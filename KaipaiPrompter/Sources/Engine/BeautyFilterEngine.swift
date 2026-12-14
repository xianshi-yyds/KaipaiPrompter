import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import QuartzCore
import Vision
import simd
#if canImport(MediaPipeTasksVision)
import MediaPipeTasksVision
import MediaPipeTasksCommon
#endif

// MARK: - Swift <-> Metal 共享 Uniform 结构（与 BeautyShaders.metal 中的 BeautyUniforms 严格 16 字节对齐，256 bytes）

public struct MetalBeautyUniforms {
    // Row 0
    public var skinSmoothing: Float = 0
    public var skinWhitening: Float = 0
    public var skinColdWarm: Float = 0
    public var sharpen: Float = 0

    // Row 1
    public var removePouch: Float = 0
    public var removeNasolabial: Float = 0
    public var brightEyes: Float = 0
    public var whiteTeeth: Float = 0

    // Row 2
    public var faceSlimming: Float = 0
    public var eyeEnlarging: Float = 0
    public var hasFace: Int32 = 0
    public var isEnabled: Float = 1.0

    // Row 3
    public var aspectRatio: Float = 0.5625
    public var faceWidth: Float = 0.45
    public var eyeRadius: Float = 0.05
    public var whitenLutIs8x8: Float = 1.0

    // Row 4
    public var hasWhitenLut: Float = 0.0
    public var hasTempLut: Float = 0.0
    public var hasTeethLut: Float = 0.0
    public var hasPersonMask: Float = 0.0

    // Row 5
    public var leftEyeCenter: SIMD2<Float> = .zero
    public var rightEyeCenter: SIMD2<Float> = .zero

    // Row 6
    public var noseCenter: SIMD2<Float> = .zero
    public var mouthCenter: SIMD2<Float> = .zero

    // Row 7
    public var mouthRadius: SIMD2<Float> = .zero
    public var leftCheekAnchor: SIMD2<Float> = .zero

    // Row 8
    public var leftJawAnchor: SIMD2<Float> = .zero
    public var rightCheekAnchor: SIMD2<Float> = .zero

    // Row 9
    public var rightJawAnchor: SIMD2<Float> = .zero
    public var leftUnderEyeInner: SIMD2<Float> = .zero

    // Row 10
    public var leftUnderEyeMid: SIMD2<Float> = .zero
    public var leftUnderEyeOuter: SIMD2<Float> = .zero

    // Row 11
    public var rightUnderEyeInner: SIMD2<Float> = .zero
    public var rightUnderEyeMid: SIMD2<Float> = .zero

    // Row 12
    public var rightUnderEyeOuter: SIMD2<Float> = .zero
    public var leftFoldStart: SIMD2<Float> = .zero

    // Row 13
    public var leftFoldMid: SIMD2<Float> = .zero
    public var leftFoldEnd: SIMD2<Float> = .zero

    // Row 14
    public var rightFoldStart: SIMD2<Float> = .zero
    public var rightFoldMid: SIMD2<Float> = .zero

    // Row 15
    public var rightFoldEnd: SIMD2<Float> = .zero
    public var padTail: SIMD2<Float> = .zero

    public init() {}
}

/// 异步 MediaPipe 468点 3D 网格（含 Vision 76点兜底）提取后的精准锚点（Metal Top-Left UV 0...1）
private struct TrackedFaceAnchors: Sendable {
    var faceWidth: Float
    var eyeRadius: Float
    var leftEyeCenter: SIMD2<Float>
    var rightEyeCenter: SIMD2<Float>
    var noseCenter: SIMD2<Float>
    var mouthCenter: SIMD2<Float>
    var mouthRadius: SIMD2<Float>
    var leftCheekAnchor: SIMD2<Float>
    var leftJawAnchor: SIMD2<Float>
    var rightCheekAnchor: SIMD2<Float>
    var rightJawAnchor: SIMD2<Float>
    var leftUnderEyeInner: SIMD2<Float>
    var leftUnderEyeMid: SIMD2<Float>
    var leftUnderEyeOuter: SIMD2<Float>
    var rightUnderEyeInner: SIMD2<Float>
    var rightUnderEyeMid: SIMD2<Float>
    var rightUnderEyeOuter: SIMD2<Float>
    var leftFoldStart: SIMD2<Float>
    var leftFoldMid: SIMD2<Float>
    var leftFoldEnd: SIMD2<Float>
    var rightFoldStart: SIMD2<Float>
    var rightFoldMid: SIMD2<Float>
    var rightFoldEnd: SIMD2<Float>
    var updatedAt: CFTimeInterval

    func smoothed(toward next: TrackedFaceAnchors, alpha: Float = 0.55) -> TrackedFaceAnchors {
        func mix2(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
            a + (b - a) * alpha
        }
        return TrackedFaceAnchors(
            faceWidth: faceWidth + (next.faceWidth - faceWidth) * alpha,
            eyeRadius: eyeRadius + (next.eyeRadius - eyeRadius) * alpha,
            leftEyeCenter: mix2(leftEyeCenter, next.leftEyeCenter),
            rightEyeCenter: mix2(rightEyeCenter, next.rightEyeCenter),
            noseCenter: mix2(noseCenter, next.noseCenter),
            mouthCenter: mix2(mouthCenter, next.mouthCenter),
            mouthRadius: mix2(mouthRadius, next.mouthRadius),
            leftCheekAnchor: mix2(leftCheekAnchor, next.leftCheekAnchor),
            leftJawAnchor: mix2(leftJawAnchor, next.leftJawAnchor),
            rightCheekAnchor: mix2(rightCheekAnchor, next.rightCheekAnchor),
            rightJawAnchor: mix2(rightJawAnchor, next.rightJawAnchor),
            leftUnderEyeInner: mix2(leftUnderEyeInner, next.leftUnderEyeInner),
            leftUnderEyeMid: mix2(leftUnderEyeMid, next.leftUnderEyeMid),
            leftUnderEyeOuter: mix2(leftUnderEyeOuter, next.leftUnderEyeOuter),
            rightUnderEyeInner: mix2(rightUnderEyeInner, next.rightUnderEyeInner),
            rightUnderEyeMid: mix2(rightUnderEyeMid, next.rightUnderEyeMid),
            rightUnderEyeOuter: mix2(rightUnderEyeOuter, next.rightUnderEyeOuter),
            leftFoldStart: mix2(leftFoldStart, next.leftFoldStart),
            leftFoldMid: mix2(leftFoldMid, next.leftFoldMid),
            leftFoldEnd: mix2(leftFoldEnd, next.leftFoldEnd),
            rightFoldStart: mix2(rightFoldStart, next.rightFoldStart),
            rightFoldMid: mix2(rightFoldMid, next.rightFoldMid),
            rightFoldEnd: mix2(rightFoldEnd, next.rightFoldEnd),
            updatedAt: next.updatedAt
        )
    }
}

/// 零拷贝输出句柄：保留 `CVMetalTexture` 生命周期，供 Metal 预览与 `AVAssetWriter` 直接零拷贝读取同一块 GPU 显存
public final class RenderedBeautyFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let texture: MTLTexture
    private let retainedMetalTexture: CVMetalTexture

    init(pixelBuffer: CVPixelBuffer, texture: MTLTexture, metalTexture: CVMetalTexture) {
        self.pixelBuffer = pixelBuffer
        self.texture = texture
        self.retainedMetalTexture = metalTexture
    }
}

/// 100% 纯原生 Apple Metal 零拷贝 5-Pass 开拍美颜 + MediaPipe 468点 3D 网格 + 像素级人像分割管线 (v6.0)
public final class BeautyFilterEngine: @unchecked Sendable {

    private let paramLock = NSLock()
    private var _parameters: BeautyParameters = .naturalDefault

    public let metalDevice: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    private var warpMaskPipeline: MTLComputePipelineState?
    private var blurHPipeline: MTLComputePipelineState?
    private var blurVPipeline: MTLComputePipelineState?
    private var skinBeautifyPipeline: MTLComputePipelineState?
    private var anattaFinalPipeline: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?

    // 开拍原版官方 3D LUT 纹理库
    private var whitenLuts: [KaipaiWhitenStyle: MTLTexture] = [:]
    private var coldLutTexture: MTLTexture?
    private var warmLutTexture: MTLTexture?
    private var teethLutTexture: MTLTexture?
    private var dummyLutTexture: MTLTexture?
    private var hasTempLut: Bool = false
    private var hasTeethLut: Bool = false

    // GPU 私有中间纹理池（尺寸变化时重建，零 CPU 拷贝）
    private var texWidth: Int = 0
    private var texHeight: Int = 0
    private var warpedTex: MTLTexture?
    private var blurHTex: MTLTexture?
    private var blurVTex: MTLTexture?
    private var skinOutTex: MTLTexture?

    private var pixelBufferPool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0
    private let poolLock = NSLock()

    // 异步 MediaPipe 468点 + 苹果原生人像分割状态
    private let visionQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.vision.mediapipe", qos: .userInitiated)
    private let faceLock = NSLock()
    private var latestFace: TrackedFaceAnchors?
    private var latestPersonMaskTex: MTLTexture?
    private var latestPersonMaskRef: CVMetalTexture?
    private var latestPersonMaskAt: CFTimeInterval = 0
    private var isVisionBusy: Bool = false
    private var frameCounter: Int = 0
    private var trackingTick: Int = 0
    private var lastMpTimestampMs: Int = 0

    #if canImport(MediaPipeTasksVision)
    private var faceLandmarker: FaceLandmarker?
    #endif

    private lazy var personSegRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .fast
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()

    public var parameters: BeautyParameters {
        get {
            paramLock.lock()
            defer { paramLock.unlock() }
            return _parameters
        }
        set {
            paramLock.lock()
            _parameters = newValue
            paramLock.unlock()
        }
    }

    public init(
        device: MTLDevice? = MTLCreateSystemDefaultDevice(),
        commandQueue: MTLCommandQueue? = nil,
        initial: BeautyParameters = .naturalDefault
    ) {
        self._parameters = initial
        self.metalDevice = device
        self.commandQueue = commandQueue ?? device?.makeCommandQueue()

        if let dev = device {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
            self.textureCache = cache

            if let library = dev.makeDefaultLibrary() {
                func makePipe(_ name: String) -> MTLComputePipelineState? {
                    guard let fn = library.makeFunction(name: name) else { return nil }
                    return try? dev.makeComputePipelineState(function: fn)
                }
                self.warpMaskPipeline = makePipe("kpWarpAndSkinMaskKernel")
                self.blurHPipeline = makePipe("kpBlurHKernel")
                self.blurVPipeline = makePipe("kpBlurVKernel")
                self.skinBeautifyPipeline = makePipe("kpSkinBeautifyKernel")
                self.anattaFinalPipeline = makePipe("kpAnattaFinalKernel")
            }

            let dummy = Self.makeDummy1x1Texture(device: dev)
            self.dummyLutTexture = dummy

            for style in KaipaiWhitenStyle.allCases {
                if let tex = Self.loadBundledLUTTexture(device: dev, resourceName: style.rawValue) {
                    self.whitenLuts[style] = tex
                }
            }

            if let cLut = Self.loadBundledLUTTexture(device: dev, resourceName: "cold_lut"),
               let wLut = Self.loadBundledLUTTexture(device: dev, resourceName: "warm_lut") {
                self.coldLutTexture = cLut
                self.warmLutTexture = wLut
                self.hasTempLut = true
            } else {
                self.coldLutTexture = dummy
                self.warmLutTexture = dummy
            }

            if let tLut = Self.loadBundledLUTTexture(device: dev, resourceName: "TeethWhiteLut") {
                self.teethLutTexture = tLut
                self.hasTeethLut = true
            } else {
                self.teethLutTexture = dummy
            }
        }

        setupMediaPipeLandmarker()
    }

    private func setupMediaPipeLandmarker() {
        #if canImport(MediaPipeTasksVision)
        let modelURL = Bundle.main.url(forResource: "face_landmarker", withExtension: "task", subdirectory: "MediaPipeModel")
            ?? Bundle.main.url(forResource: "face_landmarker", withExtension: "task")
        guard let path = modelURL?.path else { return }

        let base = BaseOptions(modelAssetPath: path, delegate: .cpu)
        let options = FaceLandmarkerOptions(
            baseOptions: base,
            runningMode: .video,
            numFaces: 1,
            minFaceDetectionConfidence: 0.45,
            minFacePresenceConfidence: 0.45,
            minTrackingConfidence: 0.45
        )
        self.faceLandmarker = try? FaceLandmarker(options: options)
        #endif
    }

    private static func loadBundledLUTTexture(device: MTLDevice, resourceName: String) -> MTLTexture? {
        let url = Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "BeautyLUT")
            ?? Bundle.main.url(forResource: resourceName, withExtension: "png")
        guard let fileURL = url,
              let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        let w = cgImage.width
        let h = cgImage.height
        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 255, count: h * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(
            region: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0,
            withBytes: rgba,
            bytesPerRow: bytesPerRow
        )
        return tex
    }

    private static func makeDummy1x1Texture(device: MTLDevice) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        var px: [UInt8] = [255, 255, 255, 255]
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        return tex
    }

    private func ensureIntermediateTextures(width: Int, height: Int) -> Bool {
        if texWidth == width && texHeight == height && warpedTex != nil && skinOutTex != nil {
            return true
        }
        guard let dev = metalDevice else { return false }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private

        warpedTex  = dev.makeTexture(descriptor: desc)
        blurHTex   = dev.makeTexture(descriptor: desc)
        blurVTex   = dev.makeTexture(descriptor: desc)
        skinOutTex = dev.makeTexture(descriptor: desc)
        texWidth = width
        texHeight = height
        return warpedTex != nil && blurHTex != nil && blurVTex != nil && skinOutTex != nil
    }

    /// 零拷贝处理单帧 32BGRA `CVPixelBuffer`（5-Pass 纯开拍美颜 + 468点网格 + 人像分割管线）
    public func processPixelBuffer(
        _ inputPixelBuffer: CVPixelBuffer,
        onGPUCompleted: ((CVPixelBuffer) -> Void)? = nil
    ) -> RenderedBeautyFrame? {
        let width = CVPixelBufferGetWidth(inputPixelBuffer)
        let height = CVPixelBufferGetHeight(inputPixelBuffer)
        guard width > 0, height > 0,
              let cache = textureCache,
              let queue = commandQueue,
              let pWarp = warpMaskPipeline,
              let pBlurH = blurHPipeline,
              let pBlurV = blurVPipeline,
              let pSkin = skinBeautifyPipeline,
              let pFinal = anattaFinalPipeline,
              let lutCold = coldLutTexture,
              let lutWarm = warmLutTexture,
              let lutTeeth = teethLutTexture,
              let fallbackLut = dummyLutTexture else {
            return nil
        }

        let params = self.parameters

        if params.isEnabled && params.hasActiveAdjustments {
            scheduleAsyncFaceAndPersonTrackingIfNeeded(for: inputPixelBuffer)
        }

        var inTexRefOpt: CVMetalTexture?
        let inStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            inputPixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &inTexRefOpt
        )
        guard inStatus == kCVReturnSuccess,
              let inTexRef = inTexRefOpt,
              let inTexture = CVMetalTextureGetTexture(inTexRef) else {
            return nil
        }

        if !params.isEnabled || !params.hasActiveAdjustments {
            onGPUCompleted?(inputPixelBuffer)
            return RenderedBeautyFrame(pixelBuffer: inputPixelBuffer, texture: inTexture, metalTexture: inTexRef)
        }

        guard ensureIntermediateTextures(width: width, height: height),
              let tWarped = warpedTex,
              let tBlurH = blurHTex,
              let tBlurV = blurVTex,
              let tSkinOut = skinOutTex,
              let outputPixelBuffer = dequeueOutputPixelBuffer(width: width, height: height) else {
            return nil
        }

        var outTexRefOpt: CVMetalTexture?
        let outStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            outputPixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &outTexRefOpt
        )
        guard outStatus == kCVReturnSuccess,
              let outTexRef = outTexRefOpt,
              let outTexture = CVMetalTextureGetTexture(outTexRef) else {
            return nil
        }

        let activeWhitenLut = whitenLuts[params.whitenStyle] ?? whitenLuts[.skinLookup512]
        let hasActiveWhiten = (activeWhitenLut != nil)
        let resolvedWhitenLut = activeWhitenLut ?? fallbackLut
        let resolvedIs8x8 = (whitenLuts[params.whitenStyle] != nil)
            ? params.whitenStyle.is8x8
            : KaipaiWhitenStyle.skinLookup512.is8x8

        let (personMaskTexOpt, personMaskRefOpt) = currentFreshPersonMask()
        let hasPersonMask = (personMaskTexOpt != nil)
        let resolvedPersonMaskTex = personMaskTexOpt ?? fallbackLut

        var uniforms = buildUniforms(
            params: params,
            width: width,
            height: height,
            hasWhitenLut: hasActiveWhiten,
            whitenIs8x8: resolvedIs8x8,
            hasPersonMask: hasPersonMask
        )

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            return nil
        }

        let tgW = 16
        let tgH = 16
        let threadsPerGroup = MTLSize(width: tgW, height: tgH, depth: 1)
        let threadGroups = MTLSize(
            width: (width + tgW - 1) / tgW,
            height: (height + tgH - 1) / tgH,
            depth: 1
        )
        let uLen = MemoryLayout<MetalBeautyUniforms>.stride

        // Pass 1: FaceWarp + Kaipai HSV SkinMask + Person Segmentation Mask
        encoder.setComputePipelineState(pWarp)
        encoder.setTexture(inTexture, index: 0)
        encoder.setTexture(resolvedPersonMaskTex, index: 1)
        encoder.setTexture(tWarped, index: 2)
        encoder.setBytes(&uniforms, length: uLen, index: 0)
        encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

        // Pass 2 & 3: Kaipai MTFilter_Blur H + V
        let needsBlur = uniforms.skinSmoothing > 0.005
        if needsBlur {
            encoder.setComputePipelineState(pBlurH)
            encoder.setTexture(tWarped, index: 0)
            encoder.setTexture(tBlurH, index: 1)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

            encoder.setComputePipelineState(pBlurV)
            encoder.setTexture(tBlurH, index: 0)
            encoder.setTexture(tBlurV, index: 1)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)
        }

        // Pass 4: Kaipai MTFilter_SkinBeautify (磨皮 + 锐化 + 美白 LUT + 冷暖 LUT)
        encoder.setComputePipelineState(pSkin)
        encoder.setTexture(tWarped, index: 0)
        encoder.setTexture(needsBlur ? tBlurV : tWarped, index: 1)
        encoder.setTexture(resolvedWhitenLut, index: 2)
        encoder.setTexture(lutCold, index: 3)
        encoder.setTexture(lutWarm, index: 4)
        encoder.setTexture(tSkinOut, index: 5)
        encoder.setBytes(&uniforms, length: uLen, index: 0)
        encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

        // Pass 5: MediaPipe 468点驱动的开拍 Anatta Final (RemovePouch + Nasolabial + BrightEye + WhiteTeeth)
        encoder.setComputePipelineState(pFinal)
        encoder.setTexture(tSkinOut, index: 0)
        encoder.setTexture(lutTeeth, index: 1)
        encoder.setTexture(outTexture, index: 2)
        encoder.setBytes(&uniforms, length: uLen, index: 0)
        encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

        encoder.endEncoding()

        commandBuffer.addCompletedHandler { _ in
            _ = inTexRef
            _ = outTexRef
            _ = personMaskRefOpt
            onGPUCompleted?(outputPixelBuffer)
        }
        commandBuffer.commit()

        return RenderedBeautyFrame(pixelBuffer: outputPixelBuffer, texture: outTexture, metalTexture: outTexRef)
    }

    // MARK: - Uniforms 构建

    private func buildUniforms(
        params: BeautyParameters,
        width: Int,
        height: Int,
        hasWhitenLut: Bool,
        whitenIs8x8: Bool,
        hasPersonMask: Bool
    ) -> MetalBeautyUniforms {
        var u = MetalBeautyUniforms()
        u.skinSmoothing = Float(params.skinSmoothing)
        u.skinWhitening = Float(params.skinWhitening)
        u.skinColdWarm = Float(params.skinColdWarm)
        u.sharpen = Float(params.sharpen)
        u.removePouch = Float(params.removePouch)
        u.removeNasolabial = Float(params.removeNasolabial)
        u.brightEyes = Float(params.brightEyes)
        u.whiteTeeth = Float(params.whiteTeeth)
        u.whitenLutIs8x8 = whitenIs8x8 ? 1.0 : 0.0
        u.faceSlimming = Float(params.faceSlimming)
        u.eyeEnlarging = Float(params.eyeEnlarging)
        u.aspectRatio = Float(width) / Float(max(1, height))
        u.isEnabled = params.isEnabled ? 1.0 : 0.0
        u.hasWhitenLut = hasWhitenLut ? 1.0 : 0.0
        u.hasTempLut = hasTempLut ? 1.0 : 0.0
        u.hasTeethLut = hasTeethLut ? 1.0 : 0.0
        u.hasPersonMask = hasPersonMask ? 1.0 : 0.0

        if let face = currentFreshFaceAnchors() {
            u.hasFace = 1
            u.faceWidth = face.faceWidth
            u.eyeRadius = face.eyeRadius
            u.leftEyeCenter = face.leftEyeCenter
            u.rightEyeCenter = face.rightEyeCenter
            u.noseCenter = face.noseCenter
            u.mouthCenter = face.mouthCenter
            u.mouthRadius = face.mouthRadius
            u.leftCheekAnchor = face.leftCheekAnchor
            u.leftJawAnchor = face.leftJawAnchor
            u.rightCheekAnchor = face.rightCheekAnchor
            u.rightJawAnchor = face.rightJawAnchor
            u.leftUnderEyeInner = face.leftUnderEyeInner
            u.leftUnderEyeMid = face.leftUnderEyeMid
            u.leftUnderEyeOuter = face.leftUnderEyeOuter
            u.rightUnderEyeInner = face.rightUnderEyeInner
            u.rightUnderEyeMid = face.rightUnderEyeMid
            u.rightUnderEyeOuter = face.rightUnderEyeOuter
            u.leftFoldStart = face.leftFoldStart
            u.leftFoldMid = face.leftFoldMid
            u.leftFoldEnd = face.leftFoldEnd
            u.rightFoldStart = face.rightFoldStart
            u.rightFoldMid = face.rightFoldMid
            u.rightFoldEnd = face.rightFoldEnd
        } else {
            u.hasFace = 0
        }

        return u
    }

    // MARK: - 零拷贝 IOSurface PixelBuffer 复用池

    private func dequeueOutputPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        poolLock.lock()
        if pixelBufferPool == nil || poolWidth != width || poolHeight != height {
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 8
            ]
            let bufferAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &newPool)
            pixelBufferPool = newPool
            poolWidth = width
            poolHeight = height
        }
        let activePool = pixelBufferPool
        poolLock.unlock()

        if let cache = textureCache, frameCounter % 120 == 0 {
            CVMetalTextureCacheFlush(cache, 0)
        }

        guard let pool = activePool else { return nil }
        var pb: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
        return (status == kCVReturnSuccess) ? pb : nil
    }

    // MARK: - 异步 MediaPipe 468点 3D 人脸网格 + 苹果原生人像分割

    private func currentFreshFaceAnchors() -> TrackedFaceAnchors? {
        faceLock.lock()
        defer { faceLock.unlock() }
        guard let f = latestFace else { return nil }
        if CACurrentMediaTime() - f.updatedAt > 0.75 {
            return nil
        }
        return f
    }

    private func currentFreshPersonMask() -> (MTLTexture?, CVMetalTexture?) {
        faceLock.lock()
        defer { faceLock.unlock() }
        guard let tex = latestPersonMaskTex, let ref = latestPersonMaskRef else { return (nil, nil) }
        if CACurrentMediaTime() - latestPersonMaskAt > 0.75 {
            return (nil, nil)
        }
        return (tex, ref)
    }

    private func scheduleAsyncFaceAndPersonTrackingIfNeeded(for pixelBuffer: CVPixelBuffer) {
        faceLock.lock()
        frameCounter += 1
        let shouldRun = (frameCounter % 2 == 1) && !isVisionBusy
        if shouldRun {
            isVisionBusy = true
            trackingTick += 1
        }
        let curTick = trackingTick
        faceLock.unlock()

        guard shouldRun else { return }

        visionQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.faceLock.lock()
                self.isVisionBusy = false
                self.faceLock.unlock()
            }

            // 1. 优先跑 MediaPipe 468点 3D 人脸网格（约 2~4ms），不可用时自动回退 Vision 76点
            var extracted: TrackedFaceAnchors? = nil
            #if canImport(MediaPipeTasksVision)
            if let landmarker = self.faceLandmarker {
                let nowMs = Int(CACurrentMediaTime() * 1000.0)
                let ts = max(nowMs, self.lastMpTimestampMs + 1)
                self.lastMpTimestampMs = ts
                if let mpImage = try? MPImage(pixelBuffer: pixelBuffer, orientation: .up),
                   let res = try? landmarker.detect(videoFrame: mpImage, timestampInMilliseconds: ts),
                   let pts = res.faceLandmarks.first,
                   pts.count >= 468 {
                    extracted = Self.extractMediaPipeFaceAnchors(from: pts)
                }
            }
            #endif

            let shouldRunPersonSeg = (curTick % 3 == 1)
            if extracted == nil || shouldRunPersonSeg {
                var requests: [VNRequest] = []
                let faceReq = VNDetectFaceLandmarksRequest()
                if extracted == nil {
                    requests.append(faceReq)
                }
                if shouldRunPersonSeg {
                    requests.append(self.personSegRequest)
                }
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
                if (try? handler.perform(requests)) != nil {
                    if extracted == nil,
                       let faces = faceReq.results,
                       let primary = faces.max(by: {
                           ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
                       }),
                       let landmarks = primary.landmarks {
                        extracted = Self.extractVisionFallbackAnchors(from: primary, landmarks: landmarks)
                    }
                    if shouldRunPersonSeg,
                       let obs = self.personSegRequest.results?.first,
                       let cache = self.textureCache {
                        let maskPB = obs.pixelBuffer
                        let mw = CVPixelBufferGetWidth(maskPB)
                        let mh = CVPixelBufferGetHeight(maskPB)
                        var maskRefOpt: CVMetalTexture?
                        let st = CVMetalTextureCacheCreateTextureFromImage(
                            kCFAllocatorDefault,
                            cache,
                            maskPB,
                            nil,
                            .r8Unorm,
                            mw,
                            mh,
                            0,
                            &maskRefOpt
                        )
                        if st == kCVReturnSuccess,
                           let maskRef = maskRefOpt,
                           let maskTex = CVMetalTextureGetTexture(maskRef) {
                            self.faceLock.lock()
                            self.latestPersonMaskTex = maskTex
                            self.latestPersonMaskRef = maskRef
                            self.latestPersonMaskAt = CACurrentMediaTime()
                            self.faceLock.unlock()
                        }
                    }
                }
            }

            if let newFace = extracted {
                self.faceLock.lock()
                if let prev = self.latestFace, CACurrentMediaTime() - prev.updatedAt < 0.55 {
                    self.latestFace = prev.smoothed(toward: newFace, alpha: 0.55)
                } else {
                    self.latestFace = newFace
                }
                self.faceLock.unlock()
            }
        }
    }

    #if canImport(MediaPipeTasksVision)
    /// 从 MediaPipe 468点 3D 人脸网格精确提取眼下泪沟 3 点弧线、法令纹 3 点弧线、内唇开口与美型锚点
    private static func extractMediaPipeFaceAnchors(from pts: [NormalizedLandmark]) -> TrackedFaceAnchors {
        func p(_ idx: Int) -> SIMD2<Float> {
            let lm = pts[idx]
            return SIMD2<Float>(lm.x, lm.y)
        }

        let eyeACenter = (p(33) + p(133) + p(159) + p(145)) * 0.25
        let eyeBCenter = (p(362) + p(263) + p(386) + p(374)) * 0.25
        let aIsScreenLeft = (eyeACenter.x <= eyeBCenter.x)

        let leftEyeCenter  = aIsScreenLeft ? eyeACenter : eyeBCenter
        let rightEyeCenter = aIsScreenLeft ? eyeBCenter : eyeACenter

        let eyeRadiusA = abs(p(133).x - p(33).x) * 0.65
        let eyeRadiusB = abs(p(263).x - p(362).x) * 0.65
        let eyeRadius = max(0.025, (eyeRadiusA + eyeRadiusB) * 0.5)

        let faceWidth = max(0.10, abs(p(454).x - p(234).x))
        let noseCenter = p(1)

        // 内唇与嘴角精确开口（61/291 嘴角，13/14 上下内唇缘）
        let mouthL = p(61)
        let mouthR = p(291)
        let mouthTop = p(13)
        let mouthBot = p(14)
        let mouthCenter = (mouthL + mouthR + mouthTop + mouthBot) * 0.25
        let mouthHalfW = max(0.018, abs(mouthR.x - mouthL.x) * 0.52)
        let mouthHalfH = max(0.010, abs(mouthBot.y - mouthTop.y) * 0.72 + faceWidth * 0.022)

        // 瘦脸颊侧与下颌锚点
        let cheekA = p(234)
        let jawA   = p(172)
        let cheekB = p(454)
        let jawB   = p(397)
        let leftCheekAnchor  = aIsScreenLeft ? cheekA : cheekB
        let leftJawAnchor    = aIsScreenLeft ? jawA   : jawB
        let rightCheekAnchor = aIsScreenLeft ? cheekB : cheekA
        let rightJawAnchor   = aIsScreenLeft ? jawB   : jawA

        // 468点真实泪沟/眼袋 3 点弧线（内泪沟 -> 中眼袋 -> 外眼尾下）
        let ueAInner = p(233)
        let ueAMid   = p(230)
        let ueAOuter = p(111)
        let ueBInner = p(453)
        let ueBMid   = p(450)
        let ueBOuter = p(340)

        let leftUnderEyeInner  = aIsScreenLeft ? ueAInner : ueBInner
        let leftUnderEyeMid    = aIsScreenLeft ? ueAMid   : ueBMid
        let leftUnderEyeOuter  = aIsScreenLeft ? ueAOuter : ueBOuter
        let rightUnderEyeInner = aIsScreenLeft ? ueBInner : ueAInner
        let rightUnderEyeMid   = aIsScreenLeft ? ueBMid   : ueAMid
        let rightUnderEyeOuter = aIsScreenLeft ? ueBOuter : ueAOuter

        // 468点真实法令纹 3 点弧线（鼻翼旁 -> 法令纹中段 -> 嘴角外侧）
        let foldAStart = p(203)
        let foldAMid   = p(206)
        let foldAEnd   = p(212)
        let foldBStart = p(423)
        let foldBMid   = p(426)
        let foldBEnd   = p(432)

        let leftFoldStart  = aIsScreenLeft ? foldAStart : foldBStart
        let leftFoldMid    = aIsScreenLeft ? foldAMid   : foldBMid
        let leftFoldEnd    = aIsScreenLeft ? foldAEnd   : foldBEnd
        let rightFoldStart = aIsScreenLeft ? foldBStart : foldAStart
        let rightFoldMid   = aIsScreenLeft ? foldBMid   : foldAMid
        let rightFoldEnd   = aIsScreenLeft ? foldBEnd   : foldAEnd

        return TrackedFaceAnchors(
            faceWidth: faceWidth,
            eyeRadius: eyeRadius,
            leftEyeCenter: leftEyeCenter,
            rightEyeCenter: rightEyeCenter,
            noseCenter: noseCenter,
            mouthCenter: mouthCenter,
            mouthRadius: SIMD2<Float>(mouthHalfW, mouthHalfH),
            leftCheekAnchor: leftCheekAnchor,
            leftJawAnchor: leftJawAnchor,
            rightCheekAnchor: rightCheekAnchor,
            rightJawAnchor: rightJawAnchor,
            leftUnderEyeInner: leftUnderEyeInner,
            leftUnderEyeMid: leftUnderEyeMid,
            leftUnderEyeOuter: leftUnderEyeOuter,
            rightUnderEyeInner: rightUnderEyeInner,
            rightUnderEyeMid: rightUnderEyeMid,
            rightUnderEyeOuter: rightUnderEyeOuter,
            leftFoldStart: leftFoldStart,
            leftFoldMid: leftFoldMid,
            leftFoldEnd: leftFoldEnd,
            rightFoldStart: rightFoldStart,
            rightFoldMid: rightFoldMid,
            rightFoldEnd: rightFoldEnd,
            updatedAt: CACurrentMediaTime()
        )
    }
    #endif

    /// Apple Vision 76点兜底提取（仅当 MediaPipe 未命中时启用）
    private static func extractVisionFallbackAnchors(
        from face: VNFaceObservation,
        landmarks: VNFaceLandmarks2D
    ) -> TrackedFaceAnchors? {
        let box = face.boundingBox
        guard box.width > 0.06, box.height > 0.06 else { return nil }

        func toMetalUV(_ pt: CGPoint) -> SIMD2<Float> {
            let u = Float(box.origin.x + pt.x * box.size.width)
            let v = Float(1.0 - (box.origin.y + pt.y * box.size.height))
            return SIMD2<Float>(u, v)
        }

        func average(_ pts: [SIMD2<Float>], fallback: SIMD2<Float>) -> SIMD2<Float> {
            guard !pts.isEmpty else { return fallback }
            return pts.reduce(SIMD2<Float>.zero, +) / Float(pts.count)
        }

        let faceW = Float(box.width)
        let faceH = Float(box.height)
        let boxCenter = SIMD2<Float>(Float(box.midX), Float(1.0 - box.midY))

        let rawEye1 = (landmarks.leftEye?.normalizedPoints ?? []).map(toMetalUV)
        let rawEye2 = (landmarks.rightEye?.normalizedPoints ?? []).map(toMetalUV)
        let eye1Center = average(rawEye1, fallback: SIMD2<Float>(boxCenter.x - faceW * 0.18, boxCenter.y - faceH * 0.14))
        let eye2Center = average(rawEye2, fallback: SIMD2<Float>(boxCenter.x + faceW * 0.18, boxCenter.y - faceH * 0.14))

        let (leftEyePts, leftEyeCenter, rightEyePts, rightEyeCenter) = (eye1Center.x <= eye2Center.x)
            ? (rawEye1, eye1Center, rawEye2, eye2Center)
            : (rawEye2, eye2Center, rawEye1, eye1Center)

        let eyeSpanX: Float = {
            if !leftEyePts.isEmpty {
                let xs = leftEyePts.map(\.x)
                return max(0.025, (xs.max()! - xs.min()!) * 0.65)
            }
            return faceW * 0.12
        }()

        let nosePts = (landmarks.nose?.normalizedPoints ?? []).map(toMetalUV)
        let noseCenter = average(nosePts, fallback: SIMD2<Float>(boxCenter.x, boxCenter.y + faceH * 0.04))
        let noseLeftX = nosePts.map(\.x).min() ?? (noseCenter.x - faceW * 0.11)
        let noseRightX = nosePts.map(\.x).max() ?? (noseCenter.x + faceW * 0.11)
        let noseBottomY = nosePts.map(\.y).max() ?? (noseCenter.y + faceH * 0.07)

        let lipPts = (landmarks.outerLips?.normalizedPoints ?? []).map(toMetalUV)
        let mouthCenter = average(lipPts, fallback: SIMD2<Float>(boxCenter.x, boxCenter.y + faceH * 0.24))
        let leftMouth = lipPts.min(by: { $0.x < $1.x }) ?? SIMD2<Float>(mouthCenter.x - faceW * 0.17, mouthCenter.y)
        let rightMouth = lipPts.max(by: { $0.x < $1.x }) ?? SIMD2<Float>(mouthCenter.x + faceW * 0.17, mouthCenter.y)
        let mouthHalfW = max(0.02, (rightMouth.x - leftMouth.x) * 0.56)
        let mouthHalfH: Float = {
            if !lipPts.isEmpty {
                let ys = lipPts.map(\.y)
                return max(0.012, (ys.max()! - ys.min()!) * 0.58)
            }
            return faceH * 0.06
        }()

        let contourPts = (landmarks.faceContour?.normalizedPoints ?? []).map(toMetalUV)
        let leftCheekAnchor: SIMD2<Float>
        let leftJawAnchor: SIMD2<Float>
        let rightCheekAnchor: SIMD2<Float>
        let rightJawAnchor: SIMD2<Float>

        if contourPts.count >= 11 {
            let ordered = (contourPts.first!.x <= contourPts.last!.x) ? contourPts : contourPts.reversed()
            let n = ordered.count
            leftCheekAnchor = ordered[max(0, Int(Float(n) * 0.18))]
            leftJawAnchor = ordered[max(0, Int(Float(n) * 0.32))]
            rightJawAnchor = ordered[min(n - 1, Int(Float(n) * 0.68))]
            rightCheekAnchor = ordered[min(n - 1, Int(Float(n) * 0.82))]
        } else {
            leftCheekAnchor = SIMD2<Float>(Float(box.minX) + faceW * 0.08, noseCenter.y + faceH * 0.04)
            leftJawAnchor = SIMD2<Float>(Float(box.minX) + faceW * 0.16, mouthCenter.y + faceH * 0.06)
            rightJawAnchor = SIMD2<Float>(Float(box.maxX) - faceW * 0.16, mouthCenter.y + faceH * 0.06)
            rightCheekAnchor = SIMD2<Float>(Float(box.maxX) - faceW * 0.08, noseCenter.y + faceH * 0.04)
        }

        func underEyeArc(from eyePts: [SIMD2<Float>], center: SIMD2<Float>) -> (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) {
            let minX = eyePts.map(\.x).min() ?? (center.x - eyeSpanX)
            let maxX = eyePts.map(\.x).max() ?? (center.x + eyeSpanX)
            let bottomY = eyePts.map(\.y).max() ?? (center.y + faceH * 0.03)
            let dropY = bottomY + faceH * 0.036
            return (
                SIMD2<Float>(minX + (maxX - minX) * 0.08, dropY - faceH * 0.005),
                SIMD2<Float>((minX + maxX) * 0.5, dropY + faceH * 0.006),
                SIMD2<Float>(minX + (maxX - minX) * 0.92, dropY - faceH * 0.005)
            )
        }
        let (lUEIn, lUEMid, lUEOut) = underEyeArc(from: leftEyePts, center: leftEyeCenter)
        let (rUEIn, rUEMid, rUEOut) = underEyeArc(from: rightEyePts, center: rightEyeCenter)

        let lFoldStart = SIMD2<Float>(noseLeftX - faceW * 0.025, noseBottomY - faceH * 0.015)
        let lFoldEnd = SIMD2<Float>(leftMouth.x - faceW * 0.030, leftMouth.y + faceH * 0.018)
        let lFoldMid = SIMD2<Float>((lFoldStart.x + lFoldEnd.x) * 0.5 - faceW * 0.034, (lFoldStart.y + lFoldEnd.y) * 0.5 - faceH * 0.008)

        let rFoldStart = SIMD2<Float>(noseRightX + faceW * 0.025, noseBottomY - faceH * 0.015)
        let rFoldEnd = SIMD2<Float>(rightMouth.x + faceW * 0.030, rightMouth.y + faceH * 0.018)
        let rFoldMid = SIMD2<Float>((rFoldStart.x + rFoldEnd.x) * 0.5 + faceW * 0.034, (rFoldStart.y + rFoldEnd.y) * 0.5 - faceH * 0.008)

        return TrackedFaceAnchors(
            faceWidth: faceW,
            eyeRadius: eyeSpanX,
            leftEyeCenter: leftEyeCenter,
            rightEyeCenter: rightEyeCenter,
            noseCenter: noseCenter,
            mouthCenter: mouthCenter,
            mouthRadius: SIMD2<Float>(mouthHalfW, mouthHalfH),
            leftCheekAnchor: leftCheekAnchor,
            leftJawAnchor: leftJawAnchor,
            rightCheekAnchor: rightCheekAnchor,
            rightJawAnchor: rightJawAnchor,
            leftUnderEyeInner: lUEIn,
            leftUnderEyeMid: lUEMid,
            leftUnderEyeOuter: lUEOut,
            rightUnderEyeInner: rUEIn,
            rightUnderEyeMid: rUEMid,
            rightUnderEyeOuter: rUEOut,
            leftFoldStart: lFoldStart,
            leftFoldMid: lFoldMid,
            leftFoldEnd: lFoldEnd,
            rightFoldStart: rFoldStart,
            rightFoldMid: rFoldMid,
            rightFoldEnd: rFoldEnd,
            updatedAt: CACurrentMediaTime()
        )
    }
}
