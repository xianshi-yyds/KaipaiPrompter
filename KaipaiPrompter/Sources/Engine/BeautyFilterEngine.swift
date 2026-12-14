import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Metal
import QuartzCore
import Vision
import simd

// MARK: - Swift <-> Metal 共享 Uniform 结构（与 BeautyShaders.metal 中的 BeautyUniforms 字节级严格对齐）

public struct MetalBeautyUniforms {
    public var skinSmoothing: Float = 0
    public var skinWhitening: Float = 0
    public var rosyComplexion: Float = 0
    public var clarity: Float = 0

    public var faceSlimming: Float = 0
    public var eyeEnlarging: Float = 0
    public var nasolabialRemoval: Float = 0
    public var darkCircleRemoval: Float = 0

    public var lipstick: Float = 0
    public var blusher: Float = 0
    public var filterPreset: Int32 = 0
    public var hasFace: Int32 = 0

    public var aspectRatio: Float = 0.5625
    public var faceWidth: Float = 0.45
    public var eyeRadius: Float = 0.05
    public var isEnabled: Float = 1.0

    public var leftEyeCenter: SIMD2<Float> = .zero
    public var rightEyeCenter: SIMD2<Float> = .zero

    public var noseCenter: SIMD2<Float> = .zero
    public var mouthCenter: SIMD2<Float> = .zero

    public var leftCheekAnchor: SIMD2<Float> = .zero
    public var leftJawAnchor: SIMD2<Float> = .zero

    public var rightCheekAnchor: SIMD2<Float> = .zero
    public var rightJawAnchor: SIMD2<Float> = .zero

    public var leftFoldStart: SIMD2<Float> = .zero
    public var leftFoldMid: SIMD2<Float> = .zero
    public var leftFoldEnd: SIMD2<Float> = .zero
    public var mouthRadius: SIMD2<Float> = .zero

    public var rightFoldStart: SIMD2<Float> = .zero
    public var rightFoldMid: SIMD2<Float> = .zero
    public var rightFoldEnd: SIMD2<Float> = .zero
    public var leftBlushCenter: SIMD2<Float> = .zero

    public var rightBlushCenter: SIMD2<Float> = .zero
    public var leftUnderEyeInner: SIMD2<Float> = .zero
    public var leftUnderEyeOuter: SIMD2<Float> = .zero
    public var rightUnderEyeInner: SIMD2<Float> = .zero
    public var rightUnderEyeOuter: SIMD2<Float> = .zero
    public var chinPoint: SIMD2<Float> = .zero

    public init() {}
}

/// 异步 Vision 人脸 76 点关键点提取后的全套美型/去纹/美妆锚点（Metal Top-Left UV 0...1）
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
    var leftFoldStart: SIMD2<Float>
    var leftFoldMid: SIMD2<Float>
    var leftFoldEnd: SIMD2<Float>
    var rightFoldStart: SIMD2<Float>
    var rightFoldMid: SIMD2<Float>
    var rightFoldEnd: SIMD2<Float>
    var leftBlushCenter: SIMD2<Float>
    var rightBlushCenter: SIMD2<Float>
    var leftUnderEyeInner: SIMD2<Float>
    var leftUnderEyeOuter: SIMD2<Float>
    var rightUnderEyeInner: SIMD2<Float>
    var rightUnderEyeOuter: SIMD2<Float>
    var chinPoint: SIMD2<Float>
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
            leftFoldStart: mix2(leftFoldStart, next.leftFoldStart),
            leftFoldMid: mix2(leftFoldMid, next.leftFoldMid),
            leftFoldEnd: mix2(leftFoldEnd, next.leftFoldEnd),
            rightFoldStart: mix2(rightFoldStart, next.rightFoldStart),
            rightFoldMid: mix2(rightFoldMid, next.rightFoldMid),
            rightFoldEnd: mix2(rightFoldEnd, next.rightFoldEnd),
            leftBlushCenter: mix2(leftBlushCenter, next.leftBlushCenter),
            rightBlushCenter: mix2(rightBlushCenter, next.rightBlushCenter),
            leftUnderEyeInner: mix2(leftUnderEyeInner, next.leftUnderEyeInner),
            leftUnderEyeOuter: mix2(leftUnderEyeOuter, next.leftUnderEyeOuter),
            rightUnderEyeInner: mix2(rightUnderEyeInner, next.rightUnderEyeInner),
            rightUnderEyeOuter: mix2(rightUnderEyeOuter, next.rightUnderEyeOuter),
            chinPoint: mix2(chinPoint, next.chinPoint),
            updatedAt: next.updatedAt
        )
    }
}

/// 零拷贝输出句柄：保留 `CVMetalTexture` 生命周期，供 Metal 预览与 `AVAssetWriter` 直接零拷贝读取同一块 GPU 显存！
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

public struct ClarityFrameUniforms {
    public var frameIndex: Float = 0.0
    public var hasLut: Float = 0.0
    public var pad0: Float = 0.0
    public var pad1: Float = 0.0

    public init(frameIndex: Float = 0.0, hasLut: Float = 0.0) {
        self.frameIndex = frameIndex
        self.hasLut = hasLut
    }
}

/// 100% 纯原生 Apple Metal 零拷贝多 Pass 剪映原生美颜管线 (v4.0)：
/// - 0 次 `glReadPixels`，0 字节 CPU 像素拷贝；
/// - 完整移植剪映 `SmoothV12` (8-Pass 双边方差保边 + 暗斑 LUT 提亮 + 双级 36-tap 表面模糊 + PS 线性光高低频分离)
///   + 剪映 `ClarityAndFoundation` (奇偶帧 Ping-Pong 防闪烁清晰度) + 剪映 `FaceWarpX` (9-tap Catmull-Rom 形变重采样)；
/// - 异步降采样 Apple Vision 76 点人脸关键点追踪（跑在 iPhone 神经网络引擎 ANE，绝不阻塞视频帧）。
public final class BeautyFilterEngine: @unchecked Sendable {

    private let paramLock = NSLock()
    private var _parameters: BeautyParameters = .naturalDefault

    public let metalDevice: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    private var warpMaskPipeline: MTLComputePipelineState?
    private var bilateralHPipeline: MTLComputePipelineState?
    private var bilateralVPipeline: MTLComputePipelineState?
    private var blemishBrightenPipeline: MTLComputePipelineState?
    private var surfaceBlur3Pipeline: MTLComputePipelineState?
    private var surfaceBlur4Pipeline: MTLComputePipelineState?
    private var clarityPrefusionPipeline: MTLComputePipelineState?
    private var finalComposePipeline: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?

    // 剪映原版 512x512 暗斑提亮 3D LUT 纹理（若未找到则用 1x1 占位纹理并由 shader 走曲线回退）
    private var brightenLutTexture: MTLTexture?
    private var hasBrightenLut: Bool = false

    // GPU 私有中间纹理池（尺寸变化时重建，零 CPU 拷贝）
    private var texWidth: Int = 0
    private var texHeight: Int = 0
    private var warpedTex: MTLTexture?
    private var blur1Tex: MTLTexture?
    private var blur2Tex: MTLTexture?
    private var blendTex: MTLTexture?
    private var blur3Tex: MTLTexture?
    private var blur4Tex: MTLTexture?
    private var gradTexA: MTLTexture?
    private var gradTexB: MTLTexture?
    private var isFirstClarityFrame: Bool = true
    private var isOddClarityFrame: Bool = true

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
                self.warpMaskPipeline = makePipe("jyWarpAndSkinMaskKernel")
                self.bilateralHPipeline = makePipe("jyBilateralHKernel")
                self.bilateralVPipeline = makePipe("jyBilateralVKernel")
                self.blemishBrightenPipeline = makePipe("jyBlemishBrightenKernel")
                self.surfaceBlur3Pipeline = makePipe("jySurfaceBlur3Kernel")
                self.surfaceBlur4Pipeline = makePipe("jySurfaceBlur4Kernel")
                self.clarityPrefusionPipeline = makePipe("jyClarityPrefusionKernel")
                self.finalComposePipeline = makePipe("jyFinalComposeKernel")
            }

            if let lut = Self.loadBundledLUTTexture(device: dev, resourceName: "jy_brighten_lut") {
                self.brightenLutTexture = lut
                self.hasBrightenLut = true
            } else {
                self.brightenLutTexture = Self.makeDummy1x1Texture(device: dev)
                self.hasBrightenLut = false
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
        if texWidth == width && texHeight == height && warpedTex != nil && gradTexB != nil {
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

        warpedTex = dev.makeTexture(descriptor: desc)
        blur1Tex  = dev.makeTexture(descriptor: desc)
        blur2Tex  = dev.makeTexture(descriptor: desc)
        blendTex  = dev.makeTexture(descriptor: desc)
        blur3Tex  = dev.makeTexture(descriptor: desc)
        blur4Tex  = dev.makeTexture(descriptor: desc)
        gradTexA  = dev.makeTexture(descriptor: desc)
        gradTexB  = dev.makeTexture(descriptor: desc)
        texWidth = width
        texHeight = height
        isFirstClarityFrame = true
        return warpedTex != nil && blur4Tex != nil && gradTexB != nil
    }

    /// 零拷贝处理单帧 32BGRA `CVPixelBuffer`（8-Pass 剪映原生美颜管线）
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
              let pBlurH = bilateralHPipeline,
              let pBlurV = bilateralVPipeline,
              let pBright = blemishBrightenPipeline,
              let pBlur3 = surfaceBlur3Pipeline,
              let pBlur4 = surfaceBlur4Pipeline,
              let pClarity = clarityPrefusionPipeline,
              let pFinal = finalComposePipeline,
              let lutTex = brightenLutTexture else {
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
              let tBlur1 = blur1Tex,
              let tBlur2 = blur2Tex,
              let tBlend = blendTex,
              let tBlur3 = blur3Tex,
              let tBlur4 = blur4Tex,
              let tGradA = gradTexA,
              let tGradB = gradTexB,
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

        var uniforms = buildUniforms(params: params, width: width, height: height)
        var cf = ClarityFrameUniforms(
            frameIndex: isFirstClarityFrame ? 0.0 : 1.0,
            hasLut: hasBrightenLut ? 1.0 : 0.0
        )
        isFirstClarityFrame = false

        let lastGrad = isOddClarityFrame ? tGradB : tGradA
        let currGrad = isOddClarityFrame ? tGradA : tGradB
        isOddClarityFrame.toggle()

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
        let cfLen = MemoryLayout<ClarityFrameUniforms>.stride

        // Pass 1: FaceWarpX (Catmull-Rom) + SmoothV12 SkinMask
        encoder.setComputePipelineState(pWarp)
        encoder.setTexture(inTexture, index: 0)
        encoder.setTexture(tWarped, index: 1)
        encoder.setBytes(&uniforms, length: uLen, index: 0)
        encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

        let needsSmoothPasses = (uniforms.skinSmoothing > 0.005)
            || (uniforms.hasFace != 0 && (uniforms.nasolabialRemoval > 0.005 || uniforms.darkCircleRemoval > 0.005))

        if needsSmoothPasses {
            // Pass 2: SmoothV12 blur1 (水平 9-tap 双边)
            encoder.setComputePipelineState(pBlurH)
            encoder.setTexture(tWarped, index: 0)
            encoder.setTexture(tBlur1, index: 1)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

            // Pass 3: SmoothV12 blur2 (垂直 9-tap 双边 + 局部方差 varColor)
            encoder.setComputePipelineState(pBlurV)
            encoder.setTexture(tBlur1, index: 0)
            encoder.setTexture(tBlur2, index: 1)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

            // Pass 4: SmoothV12 blend (暗斑/痘印定向 512x512 LUT 提亮)
            encoder.setComputePipelineState(pBright)
            encoder.setTexture(tWarped, index: 0)
            encoder.setTexture(tBlur2, index: 1)
            encoder.setTexture(lutTex, index: 2)
            encoder.setTexture(tBlend, index: 3)
            encoder.setBytes(&uniforms, length: uLen, index: 0)
            encoder.setBytes(&cf, length: cfLen, index: 1)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

            // Pass 5: SmoothV12 blur3 (36-tap 多尺度星形表面模糊 valueFactor=50.0)
            encoder.setComputePipelineState(pBlur3)
            encoder.setTexture(tBlend, index: 0)
            encoder.setTexture(tWarped, index: 1)
            encoder.setTexture(tBlur3, index: 2)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)

            // Pass 6: SmoothV12 blur4 (36-tap 二次表面模糊 valueFactor=25.0)
            encoder.setComputePipelineState(pBlur4)
            encoder.setTexture(tBlur3, index: 0)
            encoder.setTexture(tWarped, index: 1)
            encoder.setTexture(tBlur4, index: 2)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)
        }

        // Pass 7: ClarityAndFoundation prefusion (奇偶帧 Ping-Pong 防闪烁时域梯度)
        if uniforms.clarity > 0.005 {
            encoder.setComputePipelineState(pClarity)
            encoder.setTexture(tWarped, index: 0)
            encoder.setTexture(lastGrad, index: 1)
            encoder.setTexture(currGrad, index: 2)
            encoder.setBytes(&cf, length: cfLen, index: 0)
            encoder.dispatchThreadgroups(threadGroups, threadsPerThreadgroup: threadsPerGroup)
        }

        // Pass 8: SmoothV12 blend2 (PS 线性光高低频) + 局部去纹/美妆/滤镜 + Clarity fusion
        encoder.setComputePipelineState(pFinal)
        encoder.setTexture(tWarped, index: 0)
        encoder.setTexture(needsSmoothPasses ? tBlend : tWarped, index: 1)
        encoder.setTexture(needsSmoothPasses ? tBlur3 : tWarped, index: 2)
        encoder.setTexture(needsSmoothPasses ? tBlur4 : tWarped, index: 3)
        encoder.setTexture(currGrad, index: 4)
        encoder.setTexture(outTexture, index: 5)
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

    private func buildUniforms(params: BeautyParameters, width: Int, height: Int) -> MetalBeautyUniforms {
        var u = MetalBeautyUniforms()
        u.skinSmoothing = Float(params.skinSmoothing)
        u.skinWhitening = Float(params.skinWhitening)
        u.rosyComplexion = Float(params.rosyComplexion)
        u.clarity = Float(params.clarity)

        u.faceSlimming = Float(params.faceSlimming)
        u.eyeEnlarging = Float(params.eyeEnlarging)
        u.nasolabialRemoval = Float(params.nasolabialRemoval)
        u.darkCircleRemoval = Float(params.darkCircleRemoval)

        u.lipstick = Float(params.lipstick)
        u.blusher = Float(params.blusher)
        u.filterPreset = Self.filterPresetIndex(params.filterPreset)
        u.aspectRatio = Float(width) / Float(max(1, height))
        u.isEnabled = params.isEnabled ? 1.0 : 0.0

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
            u.leftFoldStart = face.leftFoldStart
            u.leftFoldMid = face.leftFoldMid
            u.leftFoldEnd = face.leftFoldEnd
            u.rightFoldStart = face.rightFoldStart
            u.rightFoldMid = face.rightFoldMid
            u.rightFoldEnd = face.rightFoldEnd
            u.leftBlushCenter = face.leftBlushCenter
            u.rightBlushCenter = face.rightBlushCenter
            u.leftUnderEyeInner = face.leftUnderEyeInner
            u.leftUnderEyeOuter = face.leftUnderEyeOuter
            u.rightUnderEyeInner = face.rightUnderEyeInner
            u.rightUnderEyeOuter = face.rightUnderEyeOuter
            u.chinPoint = face.chinPoint
        } else {
            u.hasFace = 0
        }

        return u
    }

    private static func filterPresetIndex(_ preset: ColorFilterPreset) -> Int32 {
        switch preset {
        case .original: return 0
        case .cleanNatural: return 1
        case .coolPorcelain: return 2
        case .creamySkin: return 3
        case .peachGlow: return 4
        case .studioCinema: return 5
        }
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

    // MARK: - 异步 Apple Vision 76 点人脸追踪（跑在神经网络引擎 ANE，绝不卡主线程与渲染流）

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

        // 1. 双眼中心与单眼宽度（按屏幕左右位置自动区分左眼/右眼，免受镜像翻转干扰）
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
        // 在 Metal Top-Left UV 中，y 越大越靠下，所以鼻底为 max(y)
        let noseBottomY = nosePts.map(\.y).max() ?? (noseCenter.y + faceH * 0.07)

        // 3. 嘴唇中心、嘴角与唇形半径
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

        // 4. 脸颊与下颌瘦脸锚点（直接采样 Vision 17 点脸部外轮廓 faceContour）
        let contourPts = (landmarks.faceContour?.normalizedPoints ?? []).map(toMetalUV)
        let leftCheekAnchor: SIMD2<Float>
        let leftJawAnchor: SIMD2<Float>
        let rightCheekAnchor: SIMD2<Float>
        let rightJawAnchor: SIMD2<Float>
        let chinPoint: SIMD2<Float>

        if contourPts.count >= 11 {
            // 确保轮廓按屏幕从左到右排列
            let ordered = (contourPts.first!.x <= contourPts.last!.x) ? contourPts : contourPts.reversed()
            let n = ordered.count
            leftCheekAnchor = ordered[max(0, Int(Float(n) * 0.18))]
            leftJawAnchor = ordered[max(0, Int(Float(n) * 0.32))]
            chinPoint = ordered[n / 2]
            rightJawAnchor = ordered[min(n - 1, Int(Float(n) * 0.68))]
            rightCheekAnchor = ordered[min(n - 1, Int(Float(n) * 0.82))]
        } else {
            leftCheekAnchor = SIMD2<Float>(Float(box.minX) + faceW * 0.08, noseCenter.y + faceH * 0.04)
            leftJawAnchor = SIMD2<Float>(Float(box.minX) + faceW * 0.16, mouthCenter.y + faceH * 0.06)
            chinPoint = SIMD2<Float>(boxCenter.x, Float(1.0 - box.minY) - faceH * 0.04)
            rightJawAnchor = SIMD2<Float>(Float(box.maxX) - faceW * 0.16, mouthCenter.y + faceH * 0.06)
            rightCheekAnchor = SIMD2<Float>(Float(box.maxX) - faceW * 0.08, noseCenter.y + faceH * 0.04)
        }

        // 5. 左右法令纹精准三点弧线（鼻翼外侧 -> 颊侧外弧 -> 嘴角外侧）
        let lFoldStart = SIMD2<Float>(noseLeftX - faceW * 0.025, noseBottomY - faceH * 0.015)
        let lFoldEnd = SIMD2<Float>(leftMouth.x - faceW * 0.032, leftMouth.y + faceH * 0.018)
        let lFoldMid = SIMD2<Float>((lFoldStart.x + lFoldEnd.x) * 0.5 - faceW * 0.036, (lFoldStart.y + lFoldEnd.y) * 0.5 - faceH * 0.008)

        let rFoldStart = SIMD2<Float>(noseRightX + faceW * 0.025, noseBottomY - faceH * 0.015)
        let rFoldEnd = SIMD2<Float>(rightMouth.x + faceW * 0.032, rightMouth.y + faceH * 0.018)
        let rFoldMid = SIMD2<Float>((rFoldStart.x + rFoldEnd.x) * 0.5 + faceW * 0.036, (rFoldStart.y + rFoldEnd.y) * 0.5 - faceH * 0.008)

        // 6. 双眸下方黑眼圈/泪沟弧线（Top-Left UV 中眼下即 y 增大）
        func underEyeSegment(from eyePts: [SIMD2<Float>], center: SIMD2<Float>) -> (SIMD2<Float>, SIMD2<Float>) {
            let minX = eyePts.map(\.x).min() ?? (center.x - eyeSpanX)
            let maxX = eyePts.map(\.x).max() ?? (center.x + eyeSpanX)
            let bottomY = eyePts.map(\.y).max() ?? (center.y + faceH * 0.03)
            let dropY = bottomY + faceH * 0.045
            return (
                SIMD2<Float>(minX + (maxX - minX) * 0.15, dropY),
                SIMD2<Float>(minX + (maxX - minX) * 0.85, dropY)
            )
        }
        let (lUEInner, lUEOuter) = underEyeSegment(from: leftEyePts, center: leftEyeCenter)
        let (rUEInner, rUEOuter) = underEyeSegment(from: rightEyePts, center: rightEyeCenter)

        // 7. 左右苹果肌腮红中心（眼珠外下方、与鼻中段齐平）
        let leftBlushCenter = SIMD2<Float>(leftEyeCenter.x - faceW * 0.06, (leftEyeCenter.y + noseBottomY) * 0.55)
        let rightBlushCenter = SIMD2<Float>(rightEyeCenter.x + faceW * 0.06, (rightEyeCenter.y + noseBottomY) * 0.55)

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
            leftFoldStart: lFoldStart,
            leftFoldMid: lFoldMid,
            leftFoldEnd: lFoldEnd,
            rightFoldStart: rFoldStart,
            rightFoldMid: rFoldMid,
            rightFoldEnd: rFoldEnd,
            leftBlushCenter: leftBlushCenter,
            rightBlushCenter: rightBlushCenter,
            leftUnderEyeInner: lUEInner,
            leftUnderEyeOuter: lUEOuter,
            rightUnderEyeInner: rUEInner,
            rightUnderEyeOuter: rUEOuter,
            chinPoint: chinPoint,
            updatedAt: CACurrentMediaTime()
        )
    }
}
