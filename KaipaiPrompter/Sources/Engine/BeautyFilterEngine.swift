import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import QuartzCore
import Vision

/// 基于 Vision 端侧 AI 人脸关键点提取的局部修容坐标（全图归一化坐标，左下原点，与 CoreImage 一致）
private struct FaceRetouchZones: Sendable {
    var leftNasolabialPoints: [CGPoint]
    var rightNasolabialPoints: [CGPoint]
    var leftUnderEyePoints: [CGPoint]
    var rightUnderEyePoints: [CGPoint]
    var faceWidthNormalized: CGFloat
    var updatedAt: CFTimeInterval

    func smoothed(toward next: FaceRetouchZones, alpha: CGFloat = 0.42) -> FaceRetouchZones {
        func lerpPts(_ a: [CGPoint], _ b: [CGPoint]) -> [CGPoint] {
            guard a.count == b.count else { return b }
            return zip(a, b).map { p0, p1 in
                CGPoint(
                    x: p0.x + (p1.x - p0.x) * alpha,
                    y: p0.y + (p1.y - p0.y) * alpha
                )
            }
        }
        return FaceRetouchZones(
            leftNasolabialPoints: lerpPts(leftNasolabialPoints, next.leftNasolabialPoints),
            rightNasolabialPoints: lerpPts(rightNasolabialPoints, next.rightNasolabialPoints),
            leftUnderEyePoints: lerpPts(leftUnderEyePoints, next.leftUnderEyePoints),
            rightUnderEyePoints: lerpPts(rightUnderEyePoints, next.rightUnderEyePoints),
            faceWidthNormalized: faceWidthNormalized + (next.faceWidthNormalized - faceWidthNormalized) * alpha,
            updatedAt: next.updatedAt
        )
    }
}

/// 基于原生 Metal / CoreImage + Apple Vision 端侧人脸关键点 AI 的实时美颜管线：
/// - 磨皮柔肤（保边降噪 + 高频细节回锐）
/// - 美白提亮 & 红润气色
/// - **AI 精准去法令纹**：异步追踪鼻翼两侧至嘴角的法令纹弧线，仅在阴影沟壑区柔化并局部提亮，不糊五官与背景
/// - **AI 淡化黑眼圈/泪沟**：异步追踪双眸下方泪沟区域，柔和提亮暗沉
/// - 6 款口播质感色彩滤镜
public final class BeautyFilterEngine: @unchecked Sendable {

    private let lock = NSLock()
    private var _parameters: BeautyParameters = .naturalDefault

    // Vision 异步人脸关键点追踪状态（绝不阻塞 60fps 视频渲染线程）
    private let visionQueue = DispatchQueue(label: "com.xianshi.kaipaiprompter.vision", qos: .userInitiated)
    private let zoneLock = NSLock()
    private var latestFaceZones: FaceRetouchZones?
    private var isVisionBusy: Bool = false
    private var frameCounter: Int = 0

    public var parameters: BeautyParameters {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _parameters
        }
        set {
            lock.lock()
            _parameters = newValue
            lock.unlock()
        }
    }

    public init(initial: BeautyParameters = .naturalDefault) {
        self._parameters = initial
    }

    /// 在 GPUPixel 已完成高反差磨皮、肤色查找表美白、瘦脸、大眼、口红与腮红的基础上，
    /// 仅叠加 AI 去法令纹、淡黑眼圈、红润气色与 6 款口播质感滤镜，避免重复磨皮发糊。
    public func processPostGPUPixel(_ gpImage: CIImage) -> CIImage {
        let params = self.parameters
        guard params.isEnabled else { return gpImage }

        let extent = gpImage.extent
        guard !extent.isEmpty, !extent.isInfinite else { return gpImage }

        let needsFaceRetouch = params.nasolabialRemoval > 0.01 || params.darkCircleRemoval > 0.01
        if needsFaceRetouch {
            scheduleFaceLandmarkTrackingIfNeeded(for: gpImage)
        }

        var working = gpImage

        // 1. AI 区域精准去法令纹 & 淡化黑眼圈
        if needsFaceRetouch, let zones = currentFreshFaceZones() {
            if params.nasolabialRemoval > 0.01 {
                working = applyLocalizedShadowLift(
                    to: working,
                    extent: extent,
                    normalizedPoints: zones.leftNasolabialPoints + zones.rightNasolabialPoints,
                    brushRadiusPx: max(14.0, extent.width * zones.faceWidthNormalized * 0.068),
                    strength: params.nasolabialRemoval,
                    blurFactor: 1.0,
                    evBoost: 0.28,
                    shadowLift: 0.65
                )
            }

            if params.darkCircleRemoval > 0.01 {
                working = applyLocalizedShadowLift(
                    to: working,
                    extent: extent,
                    normalizedPoints: zones.leftUnderEyePoints + zones.rightUnderEyePoints,
                    brushRadiusPx: max(12.0, extent.width * zones.faceWidthNormalized * 0.056),
                    strength: params.darkCircleRemoval,
                    blurFactor: 0.85,
                    evBoost: 0.24,
                    shadowLift: 0.58
                )
            }
        }

        // 2. 红润气色微调
        let rosy = max(0.0, min(1.0, params.rosyComplexion))
        if rosy > 0.01 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = working
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(
                x: 6500 - CGFloat(rosy * 260),
                y: CGFloat(-rosy * 16)
            )
            if let tempOut = temp.outputImage?.cropped(to: extent) {
                working = tempOut
            }

            let vib = CIFilter.vibrance()
            vib.inputImage = working
            vib.amount = Float(rosy * 0.24)
            if let vibOut = vib.outputImage?.cropped(to: extent) {
                working = vibOut
            }
        }

        // 3. 6 款口播色彩滤镜
        working = applyColorPreset(params.filterPreset, to: working, extent: extent)
        return working
    }

    /// 兜底全原生 CoreImage 管线（当 GPUPixel 暂时退后台或不可用时无缝接管，确保预览不黑屏）。
    public func process(_ inputImage: CIImage) -> CIImage {
        let params = self.parameters
        guard params.isEnabled, params.hasActiveAdjustments else {
            return inputImage
        }

        let extent = inputImage.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return inputImage
        }

        // 若开启了去法令纹或淡黑眼圈，每 3 帧异步调度一次苹果端侧 Vision 人脸 76 点关键点追踪
        let needsFaceRetouch = params.nasolabialRemoval > 0.01 || params.darkCircleRemoval > 0.01
        if needsFaceRetouch {
            scheduleFaceLandmarkTrackingIfNeeded(for: inputImage)
        }

        var working = inputImage

        // 1. 全脸自然磨皮柔肤（保边降噪 + 柔光融合，保留眉毛/眼睛/眼镜锐度）
        let smooth = max(0.0, min(1.0, params.skinSmoothing))
        if smooth > 0.01 {
            let nr = CIFilter.noiseReduction()
            nr.inputImage = working
            nr.noiseLevel = Float(0.015 + smooth * 0.055)
            nr.sharpness = Float(0.42 + params.clarity * 0.35)
            if let denoised = nr.outputImage?.cropped(to: extent) {
                working = denoised
            }

            let sigma = 2.8 + smooth * 4.2
            let blurred = working
                .clampedToExtent()
                .applyingGaussianBlur(sigma: sigma)
                .cropped(to: extent)

            let blendAlpha = CGFloat(smooth * 0.38)
            let alphaFilter = CIFilter.colorMatrix()
            alphaFilter.inputImage = blurred
            alphaFilter.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
            alphaFilter.gVector = CIVector(x: 0, y: 1, z: 0, w: 0)
            alphaFilter.bVector = CIVector(x: 0, y: 0, z: 1, w: 0)
            alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: blendAlpha)
            alphaFilter.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

            if let softLayer = alphaFilter.outputImage?.cropped(to: extent) {
                working = softLayer.composited(over: working).cropped(to: extent)
            }
        }

        // 2. AI 区域精准去法令纹 & 淡化黑眼圈（纯 GPU 羽化遮罩局部柔化 + 阴影提亮填充）
        if needsFaceRetouch, let zones = currentFreshFaceZones() {
            if params.nasolabialRemoval > 0.01 {
                working = applyLocalizedShadowLift(
                    to: working,
                    extent: extent,
                    normalizedPoints: zones.leftNasolabialPoints + zones.rightNasolabialPoints,
                    brushRadiusPx: max(14.0, extent.width * zones.faceWidthNormalized * 0.068),
                    strength: params.nasolabialRemoval,
                    blurFactor: 1.0,
                    evBoost: 0.28,
                    shadowLift: 0.65
                )
            }

            if params.darkCircleRemoval > 0.01 {
                working = applyLocalizedShadowLift(
                    to: working,
                    extent: extent,
                    normalizedPoints: zones.leftUnderEyePoints + zones.rightUnderEyePoints,
                    brushRadiusPx: max(12.0, extent.width * zones.faceWidthNormalized * 0.056),
                    strength: params.darkCircleRemoval,
                    blurFactor: 0.85,
                    evBoost: 0.24,
                    shadowLift: 0.58
                )
            }
        }

        // 3. 美白提亮（保护高光不过曝，重点拉升中间调肤色通透感）
        let whiten = max(0.0, min(1.0, params.skinWhitening))
        if whiten > 0.01 {
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = working
            hs.shadowAmount = Float(whiten * 0.32)
            hs.highlightAmount = Float(1.0 - whiten * 0.10)
            if let hsOut = hs.outputImage?.cropped(to: extent) {
                working = hsOut
            }

            let curve = CIFilter.toneCurve()
            curve.inputImage = working
            curve.point0 = CGPoint(x: 0.00, y: 0.00)
            curve.point1 = CGPoint(x: 0.25, y: min(0.40, 0.25 + whiten * 0.065))
            curve.point2 = CGPoint(x: 0.50, y: min(0.68, 0.50 + whiten * 0.095))
            curve.point3 = CGPoint(x: 0.75, y: min(0.89, 0.75 + whiten * 0.055))
            curve.point4 = CGPoint(x: 1.00, y: 1.00)
            if let curveOut = curve.outputImage?.cropped(to: extent) {
                working = curveOut
            }
        }

        // 4. 红润气色（自然暖粉肤色偏移 + 智能自然饱和度 Vibrance）
        let rosy = max(0.0, min(1.0, params.rosyComplexion))
        if rosy > 0.01 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = working
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(
                x: 6500 - CGFloat(rosy * 280),
                y: CGFloat(-rosy * 18)
            )
            if let tempOut = temp.outputImage?.cropped(to: extent) {
                working = tempOut
            }

            let vib = CIFilter.vibrance()
            vib.inputImage = working
            vib.amount = Float(rosy * 0.28)
            if let vibOut = vib.outputImage?.cropped(to: extent) {
                working = vibOut
            }
        }

        // 5. 色彩风格滤镜预设
        working = applyColorPreset(params.filterPreset, to: working, extent: extent)

        // 6. 五官清晰度微锐化
        let effectiveClarity = max(0.0, min(1.0, params.clarity + smooth * 0.22))
        if effectiveClarity > 0.01 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = working
            sharpen.radius = 1.45
            sharpen.sharpness = Float(effectiveClarity * 0.62)
            if let sharpOut = sharpen.outputImage?.cropped(to: extent) {
                working = sharpOut
            }
        }

        return working
    }

    // MARK: - 纯 GPU 羽化蒙版局部去纹/淡化阴影核心实现

    private func applyLocalizedShadowLift(
        to image: CIImage,
        extent: CGRect,
        normalizedPoints: [CGPoint],
        brushRadiusPx: CGFloat,
        strength: Double,
        blurFactor: Double,
        evBoost: Double,
        shadowLift: Double
    ) -> CIImage {
        let clampedStrength = max(0.0, min(1.0, strength))
        guard clampedStrength > 0.01, !normalizedPoints.isEmpty else { return image }

        // 1. 用纯 GPU 径向羽化渐变沿纹路点合成为柔和遮罩（黑底白亮区，零 CPU 位图分配）
        var maskImage = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: extent)
        let peakWhite = CGFloat(min(0.92, clampedStrength * 0.88))

        for normPt in normalizedPoints {
            let centerPx = CGPoint(
                x: extent.origin.x + normPt.x * extent.width,
                y: extent.origin.y + normPt.y * extent.height
            )
            let grad = CIFilter.radialGradient()
            grad.center = centerPx
            grad.radius0 = Float(brushRadiusPx * 0.14)
            grad.radius1 = Float(brushRadiusPx)
            grad.color0 = CIColor(red: peakWhite, green: peakWhite, blue: peakWhite, alpha: 1.0)
            grad.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1.0)

            if let dot = grad.outputImage?.cropped(to: extent) {
                let maxComp = CIFilter.maximumCompositing()
                maxComp.inputImage = dot
                maxComp.backgroundImage = maskImage
                if let merged = maxComp.outputImage?.cropped(to: extent) {
                    maskImage = merged
                }
            }
        }

        // 2. 生成局部“抹平阴影+柔化沟壑”修容层（法令纹本质上是凹陷暗影线，提亮暗部+平滑高频即可视觉抹平）
        let sigma = max(3.5, Double(brushRadiusPx) * 0.24 * blurFactor)
        var retouched = image
            .clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .cropped(to: extent)

        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = retouched
        hs.shadowAmount = Float(clampedStrength * shadowLift)
        hs.highlightAmount = 1.0
        if let lifted = hs.outputImage?.cropped(to: extent) {
            retouched = lifted
        }

        let exp = CIFilter.exposureAdjust()
        exp.inputImage = retouched
        exp.ev = Float(clampedStrength * evBoost)
        if let brightened = exp.outputImage?.cropped(to: extent) {
            retouched = brightened
        }

        // 3. 仅在法令纹/眼下羽化遮罩内融合，脸颊其他纹理、鼻孔、唇线与眼镜完全不受影响
        let blend = CIFilter.blendWithMask()
        blend.inputImage = retouched
        blend.backgroundImage = image
        blend.maskImage = maskImage
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    // MARK: - Apple Vision 异步人脸关键点追踪（鼻翼-嘴角法令纹 + 双眸下方泪沟）

    private func currentFreshFaceZones() -> FaceRetouchZones? {
        zoneLock.lock()
        defer { zoneLock.unlock() }
        guard let z = latestFaceZones else { return nil }
        // 若人脸离开画面超过 0.7 秒则自动淡出遮罩
        if CACurrentMediaTime() - z.updatedAt > 0.7 {
            return nil
        }
        return z
    }

    private func scheduleFaceLandmarkTrackingIfNeeded(for ciImage: CIImage) {
        zoneLock.lock()
        frameCounter += 1
        let shouldRun = (frameCounter % 3 == 1) && !isVisionBusy
        if shouldRun {
            isVisionBusy = true
        }
        zoneLock.unlock()

        guard shouldRun else { return }

        // 降采样到 ~360px 宽度送入 Vision ANE，推理耗时 < 3ms 且完全不占 1080p 渲染带宽
        let srcW = ciImage.extent.width
        let scale = srcW > 380 ? (360.0 / srcW) : 1.0
        let smallImage = (scale < 0.99)
            ? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : ciImage

        visionQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.zoneLock.lock()
                self.isVisionBusy = false
                self.zoneLock.unlock()
            }

            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(ciImage: smallImage, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return
            }

            // 取画面中面积最大的主讲人人脸
            guard let faces = request.results,
                  let primaryFace = faces.max(by: {
                      ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
                  }),
                  let landmarks = primaryFace.landmarks,
                  let extracted = Self.extractRetouchZones(from: primaryFace, landmarks: landmarks) else {
                return
            }

            self.zoneLock.lock()
            if let prev = self.latestFaceZones, CACurrentMediaTime() - prev.updatedAt < 0.5 {
                self.latestFaceZones = prev.smoothed(toward: extracted, alpha: 0.42)
            } else {
                self.latestFaceZones = extracted
            }
            self.zoneLock.unlock()
        }
    }

    private static func extractRetouchZones(
        from face: VNFaceObservation,
        landmarks: VNFaceLandmarks2D
    ) -> FaceRetouchZones? {
        let box = face.boundingBox
        guard box.width > 0.05, box.height > 0.05 else { return nil }

        func toImageNorm(_ pt: CGPoint) -> CGPoint {
            CGPoint(
                x: box.origin.x + pt.x * box.size.width,
                y: box.origin.y + pt.y * box.size.height
            )
        }

        // 1. 提取左右法令纹弧线（鼻翼外缘 -> 颊侧微弧 -> 嘴角外缘）
        var leftFold: [CGPoint] = []
        var rightFold: [CGPoint] = []

        if let nosePts = landmarks.nose?.normalizedPoints, !nosePts.isEmpty,
           let lipPts = landmarks.outerLips?.normalizedPoints, !lipPts.isEmpty {
            let imgNose = nosePts.map(toImageNorm)
            let imgLips = lipPts.map(toImageNorm)

            let noseLeftX = imgNose.map(\.x).min() ?? (box.midX - box.width * 0.12)
            let noseRightX = imgNose.map(\.x).max() ?? (box.midX + box.width * 0.12)
            let noseBaseY = imgNose.map(\.y).min() ?? box.midY

            let leftMouth = imgLips.min(by: { $0.x < $1.x }) ?? CGPoint(x: box.midX - box.width * 0.16, y: box.minY + box.height * 0.25)
            let rightMouth = imgLips.max(by: { $0.x < $1.x }) ?? CGPoint(x: box.midX + box.width * 0.16, y: box.minY + box.height * 0.25)

            // 左侧法令纹 4 点采样（从鼻翼外侧顺着笑纹自然向外弯曲至嘴角外侧）
            let lStart = CGPoint(x: noseLeftX - box.width * 0.025, y: noseBaseY + box.height * 0.015)
            let lEnd = CGPoint(x: leftMouth.x - box.width * 0.032, y: leftMouth.y - box.height * 0.018)
            leftFold = sampleQuadraticArc(
                start: lStart,
                control: CGPoint(
                    x: (lStart.x + lEnd.x) * 0.5 - box.width * 0.042,
                    y: (lStart.y + lEnd.y) * 0.5 + box.height * 0.01
                ),
                end: lEnd,
                steps: 4
            )

            // 右侧法令纹 4 点采样
            let rStart = CGPoint(x: noseRightX + box.width * 0.025, y: noseBaseY + box.height * 0.015)
            let rEnd = CGPoint(x: rightMouth.x + box.width * 0.032, y: rightMouth.y - box.height * 0.018)
            rightFold = sampleQuadraticArc(
                start: rStart,
                control: CGPoint(
                    x: (rStart.x + rEnd.x) * 0.5 + box.width * 0.042,
                    y: (rStart.y + rEnd.y) * 0.5 + box.height * 0.01
                ),
                end: rEnd,
                steps: 4
            )
        }

        // 2. 提取双眸下方黑眼圈/泪沟弧线
        var leftUnderEye: [CGPoint] = []
        var rightUnderEye: [CGPoint] = []

        if let lePts = landmarks.leftEye?.normalizedPoints, !lePts.isEmpty {
            let imgLE = lePts.map(toImageNorm)
            let minX = imgLE.map(\.x).min() ?? box.midX
            let maxX = imgLE.map(\.x).max() ?? box.midX
            let bottomY = imgLE.map(\.y).min() ?? box.midY
            let dropY = bottomY - box.height * 0.048
            leftUnderEye = [
                CGPoint(x: minX + (maxX - minX) * 0.18, y: dropY),
                CGPoint(x: (minX + maxX) * 0.5, y: dropY - box.height * 0.012),
                CGPoint(x: minX + (maxX - minX) * 0.82, y: dropY)
            ]
        }

        if let rePts = landmarks.rightEye?.normalizedPoints, !rePts.isEmpty {
            let imgRE = rePts.map(toImageNorm)
            let minX = imgRE.map(\.x).min() ?? box.midX
            let maxX = imgRE.map(\.x).max() ?? box.midX
            let bottomY = imgRE.map(\.y).min() ?? box.midY
            let dropY = bottomY - box.height * 0.048
            rightUnderEye = [
                CGPoint(x: minX + (maxX - minX) * 0.18, y: dropY),
                CGPoint(x: (minX + maxX) * 0.5, y: dropY - box.height * 0.012),
                CGPoint(x: minX + (maxX - minX) * 0.82, y: dropY)
            ]
        }

        return FaceRetouchZones(
            leftNasolabialPoints: leftFold,
            rightNasolabialPoints: rightFold,
            leftUnderEyePoints: leftUnderEye,
            rightUnderEyePoints: rightUnderEye,
            faceWidthNormalized: box.width,
            updatedAt: CACurrentMediaTime()
        )
    }

    private static func sampleQuadraticArc(
        start: CGPoint,
        control: CGPoint,
        end: CGPoint,
        steps: Int
    ) -> [CGPoint] {
        guard steps >= 2 else { return [start] }
        return (0..<steps).map { idx in
            let t = CGFloat(idx) / CGFloat(steps - 1)
            let inv = 1.0 - t
            let x = inv * inv * start.x + 2 * inv * t * control.x + t * t * end.x
            let y = inv * inv * start.y + 2 * inv * t * control.y + t * t * end.y
            return CGPoint(x: x, y: y)
        }
    }

    // MARK: - 6 款口播质感滤镜

    private func applyColorPreset(_ preset: ColorFilterPreset, to image: CIImage, extent: CGRect) -> CIImage {
        switch preset {
        case .original:
            return image

        case .cleanNatural:
            let cc = CIFilter.colorControls()
            cc.inputImage = image
            cc.contrast = 1.03
            cc.saturation = 1.04
            cc.brightness = 0.01
            return cc.outputImage?.cropped(to: extent) ?? image

        case .coolPorcelain:
            var out = image
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = out
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 7050, y: -6)
            if let t = temp.outputImage?.cropped(to: extent) {
                out = t
            }
            let curve = CIFilter.toneCurve()
            curve.inputImage = out
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            curve.point1 = CGPoint(x: 0.25, y: 0.275)
            curve.point2 = CGPoint(x: 0.50, y: 0.545)
            curve.point3 = CGPoint(x: 0.75, y: 0.785)
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
            return curve.outputImage?.cropped(to: extent) ?? out

        case .creamySkin:
            var out = image
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = out
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 6250, y: -4)
            if let t = temp.outputImage?.cropped(to: extent) {
                out = t
            }
            let curve = CIFilter.toneCurve()
            curve.inputImage = out
            curve.point0 = CGPoint(x: 0.0, y: 0.025)
            curve.point1 = CGPoint(x: 0.25, y: 0.275)
            curve.point2 = CGPoint(x: 0.50, y: 0.53)
            curve.point3 = CGPoint(x: 0.75, y: 0.77)
            curve.point4 = CGPoint(x: 1.0, y: 0.985)
            return curve.outputImage?.cropped(to: extent) ?? out

        case .peachGlow:
            var out = image
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = out
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 6200, y: -16)
            if let t = temp.outputImage?.cropped(to: extent) {
                out = t
            }
            let vib = CIFilter.vibrance()
            vib.inputImage = out
            vib.amount = 0.22
            return vib.outputImage?.cropped(to: extent) ?? out

        case .studioCinema:
            var out = image
            let curve = CIFilter.toneCurve()
            curve.inputImage = out
            curve.point0 = CGPoint(x: 0.0, y: 0.01)
            curve.point1 = CGPoint(x: 0.25, y: 0.235)
            curve.point2 = CGPoint(x: 0.50, y: 0.515)
            curve.point3 = CGPoint(x: 0.75, y: 0.775)
            curve.point4 = CGPoint(x: 1.0, y: 0.99)
            if let c = curve.outputImage?.cropped(to: extent) {
                out = c
            }
            let cc = CIFilter.colorControls()
            cc.inputImage = out
            cc.saturation = 0.95
            cc.contrast = 1.04
            return cc.outputImage?.cropped(to: extent) ?? out
        }
    }
}
