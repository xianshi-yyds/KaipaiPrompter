import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// 基于原生 Metal / CoreImage 的低延迟实时人像自然美颜与口播质感滤镜管线。
/// 在不引入笨重 C++ 第三方依赖的前提下，实现磨皮柔肤、肤色提亮美白、气色红润、五官锐化清晰度以及 6 款口播滤镜。
public final class BeautyFilterEngine: @unchecked Sendable {

    private let lock = NSLock()
    private var _parameters: BeautyParameters = .naturalDefault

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

    /// 对单帧 CIImage 施加实时美颜与滤镜链，保持原图 extent 尺寸与方向不变。
    public func process(_ inputImage: CIImage) -> CIImage {
        let params = self.parameters
        guard params.isEnabled, params.hasActiveAdjustments else {
            return inputImage
        }

        let extent = inputImage.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return inputImage
        }

        var working = inputImage

        // 1. 磨皮柔肤（保边降噪 + 柔光表皮匀化 + 细节回锐，避免眼睛发丝变糊）
        let smooth = max(0.0, min(1.0, params.skinSmoothing))
        if smooth > 0.01 {
            // 第一层：各向异性小波降噪平滑皮肤颗粒感
            let nr = CIFilter.noiseReduction()
            nr.inputImage = working
            nr.noiseLevel = Float(0.015 + smooth * 0.055)
            nr.sharpness = Float(0.42 + params.clarity * 0.35)
            if let denoised = nr.outputImage?.cropped(to: extent) {
                working = denoised
            }

            // 第二层：高频保留型柔焦融合，消除局部毛孔暗斑但保留五官轮廓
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

        // 2. 美白提亮（保护高光不过曝，重点拉升中间调肤色通透感与暗部阴影）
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

        // 3. 红润气色（自然暖粉肤色偏移 + 智能自然饱和度 Vibrance，避免背景过艳）
        let rosy = max(0.0, min(1.0, params.rosyComplexion))
        if rosy > 0.01 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = working
            temp.neutral = CIVector(x: 6500, y: 0)
            // targetNeutral: y 负向/正向微调品红气色，x 略微回暖提升血色感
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

        // 4. 色彩风格滤镜预设
        working = applyColorPreset(params.filterPreset, to: working, extent: extent)

        // 5. 五官清晰度（在磨皮之后对亮度通道微锐化，让眼神光、眉毛、眼镜框与唇线保持清脆）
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

    private func applyColorPreset(_ preset: ColorFilterPreset, to image: CIImage, extent: CGRect) -> CIImage {
        switch preset {
        case .original:
            return image

        case .cleanNatural:
            // 自然清透：轻微通透对比度 + 干净冷暖平衡
            let cc = CIFilter.colorControls()
            cc.inputImage = image
            cc.contrast = 1.03
            cc.saturation = 1.04
            cc.brightness = 0.01
            return cc.outputImage?.cropped(to: extent) ?? image

        case .coolPorcelain:
            // 冷白皮：冷调降黄气 + 高光柔白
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
            // 奶油肌：柔和低反差暖调柔光感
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
            // 元气蜜桃：粉嫩气色 + 柔和提亮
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
            // 高级感知识博主口播色调：沉稳暗部 + 质感 S 曲线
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
