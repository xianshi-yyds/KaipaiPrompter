import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import QuartzCore
import Vision
import simd

// MARK: - Swift <-> Metal 共享 Uniform 结构（与 BeautyShaders.metal 中的 BeautyUniforms 严格 16 字节对齐，240 bytes）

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
    public var pad0: Float = 0.0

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
    public var leftUnderEyeOuter: SIMD2<Float> = .zero
    public var rightUnderEyeInner: SIMD2<Float> = .zero

    // Row 11
    public var rightUnderEyeOuter: SIMD2<Float> = .zero
    public var leftFoldStart: SIMD2<Float> = .zero

    // Row 12
    public var leftFoldMid: SIMD2<Float> = .zero
    public var leftFoldEnd: SIMD2<Float> = .zero

    // Row 13
    public var rightFoldStart: SIMD2<Float> = .zero
    public var rightFoldMid: SIMD2<Float> = .zero

    // Row 14
    public var rightFoldEnd: SIMD2<Float> = .zero
    public var padTail: SIMD2<Float> = .zero

    public init() {}
}

/// 异步 Vision 人脸 76 点关键点提取后的锚点（Metal Top-Left UV 0...1）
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
    var leftUnderEyeOuter: SIMD2<Float>
    var rightUnderEyeInner: SIMD2<Float>
    var rightUnderEyeOuter: SIMD2<Float>
    var leftFoldStart: SIMD2<Float>
    var leftFoldMid: SIMD2<Float>
    var leftFoldEnd: SIMD2<Float>
    var rightFoldStart: SIMD2<Float>
    var rightFoldMid: SIMD2<Float>
    var rightFoldEnd: SIMD2<Float>
    var updatedAt: CFTimeInterval

    func smoothed(toward next: TrackedFaceAnchors, alpha: Float = 0.45) -> TrackedFaceAnchors {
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
            leftUnderEyeOuter: mix2(leftUnderEyeOuter, next.leftUnderEyeOuter),
            rightUnderEyeInner: mix2(rightUnderEyeInner, next.rightUnderEyeInner),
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

/// 100% 纯原生 Apple Metal 零拷贝 5-Pass 开拍 4.4.75 原版美颜管线 (v5.0)：
/// - Pass 1: 美型形变 (Catmull-Rom) + 开拍原版 HSV 肤色检测 (`MTFilter_DetectionSkinMask`)
/// - Pass 2 & 3: 开拍原版 9-tap 可分离模糊 (`MTFilter_Blur`)
/// - Pass 4: 开拍原版 4x 强光去暗瑕磨皮 + 3x3 立体锐化 + 官方 3D LUT 美白/冷暖 (`MTFilter_SkinBeautify`)
/// - Pass 5: 开拍原版 Anatta 三合一精修（去黑眼圈 + 亮眼 + `TeethWhiteLut` 白牙），由 Apple Vision 76 点精准驱动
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

    // 异步 Vision 76 点人脸追踪状态
    private let visionQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.vision.metal", qos: .userInitiated)
    private let faceLock = NSLock()
    private var latestFace: TrackedFaceAnchors?
    private var isVisionBusy: Bool = false
    private var frameCounter: Int = 0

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

    /// 零拷贝处理单帧 32BGRA `CVPixelBuffer`（5-Pass 纯开拍美颜管线）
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

        if params.isEnabled && params.needsFaceLandmarks {
            scheduleAsyncFaceTrackingIfNeeded(for: inputPixelBuffer)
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

        var uniforms = buildUniforms(
            params: params,
            width: width,
            height: height,
            hasWhitenLut: hasActiveWhiten,
            whitenIs8x8: resolvedIs8x8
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

        // Pass 1: FaceWarp + Kaipai HSV SkinMask
        encoder.setComputePipelineState(pWarp)
        encoder.setTexture(inTexture, index: 0)
        encoder.setTexture(tWarped, index: 1)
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

        // Pass 5: Kaipai Anatta Final (RemovePouch + BrightEye + WhiteTeeth)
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
        whitenIs8x8: Bool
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
            u.leftUnderEyeOuter = face.leftUnderEyeOuter
            u.rightUnderEyeInner = face.rightUnderEyeInner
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

    // MARK: - 异步 Apple Vision 76 点人脸追踪（跑在神经网络引擎 ANE）

    private func currentFreshFaceAnchors() -> TrackedFaceAnchors? {
        faceLock.lock()
        defer { faceLock.unlock() }
        guard let f = latestFace else { return nil }
        if CACurrentMediaTime() - f.updatedAt > 0.75 {
            return nil
        }
        return f
    }

    private func scheduleAsyncFaceTrackingIfNeeded(for pixelBuffer: CVPixelBuffer) {
        faceLock.lock()
        frameCounter += 1
        let shouldRun = (frameCounter % 3 == 1) && !isVisionBusy
        if shouldRun {
            isVisionBusy = true
        }
        faceLock.unlock()

        guard shouldRun else { return }

        visionQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.faceLock.lock()
                self.isVisionBusy = false
                self.faceLock.unlock()
            }

            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return
            }

            guard let faces = request.results,
                  let primary = faces.max(by: {
                      ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
                  }),
                  let landmarks = primary.landmarks,
                  let extracted = Self.extractMetalFaceAnchors(from: primary, landmarks: landmarks) else {
                return
            }

            self.faceLock.lock()
            if let prev = self.latestFace, CACurrentMediaTime() - prev.updatedAt < 0.55 {
                self.latestFace = prev.smoothed(toward: extracted, alpha: 0.45)
            } else {
                self.latestFace = extracted
            }
            self.faceLock.unlock()
        }
    }

    /// 将 Vision（左下原点）76 点关键点精确转换为 Metal 纹理 UV（左上原点：v = 1 - y）
    private static func extractMetalFaceAnchors(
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
            let sum = pts.reduce(SIMD2<Float>.zero, +)
            return sum / Float(pts.count)
        }

        let faceW = Float(box.width)
        let faceH = Float(box.height)
        let boxCenter = SIMD2<Float>(Float(box.midX), Float(1.0 - box.midY))

        // 1. 双眼中心与单眼宽度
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

        // 2. 鼻子与鼻翼
        let nosePts = (landmarks.nose?.normalizedPoints ?? []).map(toMetalUV)
        let noseCenter = average(nosePts, fallback: SIMD2<Float>(boxCenter.x, boxCenter.y + faceH * 0.04))
        let noseLeftX = nosePts.map(\.x).min() ?? (noseCenter.x - faceW * 0.11)
        let noseRightX = nosePts.map(\.x).max() ?? (noseCenter.x + faceW * 0.11)
        let noseBottomY = nosePts.map(\.y).max() ?? (noseCenter.y + faceH * 0.07)

        // 3. 嘴唇中心与口腔半径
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

        // 4. 脸颊与下颌瘦脸锚点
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

        // 5. 双眼下方黑眼圈/眼袋胶囊端点（Top-Left UV 中眼下即 y 增大）
        func underEyeSegment(from eyePts: [SIMD2<Float>], center: SIMD2<Float>) -> (SIMD2<Float>, SIMD2<Float>) {
            let minX = eyePts.map(\.x).min() ?? (center.x - eyeSpanX)
            let maxX = eyePts.map(\.x).max() ?? (center.x + eyeSpanX)
            let bottomY = eyePts.map(\.y).max() ?? (center.y + faceH * 0.03)
            let dropY = bottomY + faceH * 0.036
            return (
                SIMD2<Float>(minX + (maxX - minX) * 0.08, dropY),
                SIMD2<Float>(minX + (maxX - minX) * 0.92, dropY)
            )
        }
        let (lUEInner, lUEOuter) = underEyeSegment(from: leftEyePts, center: leftEyeCenter)
        let (rUEInner, rUEOuter) = underEyeSegment(from: rightEyePts, center: rightEyeCenter)

        // 6. 左右法令纹三点弧线（鼻翼外侧 -> 颊侧外弧 -> 嘴角外侧）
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
            leftUnderEyeInner: lUEInner,
            leftUnderEyeOuter: lUEOuter,
            rightUnderEyeInner: rUEInner,
            rightUnderEyeOuter: rUEOuter,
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
