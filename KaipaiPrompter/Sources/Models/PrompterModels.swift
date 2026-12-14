import Foundation
import CoreGraphics

// MARK: - 提词滚动模式

public enum PrompterScrollMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case voiceFollow = "voiceFollow"
    case constantSpeed = "constantSpeed"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .voiceFollow: return "AI语速跟随"
        case .constantSpeed: return "匀速滚动"
        }
    }

    public var shortLabel: String {
        switch self {
        case .voiceFollow: return "语速跟随"
        case .constantSpeed: return "匀速提词"
        }
    }
}

// MARK: - 视频清晰度

public enum VideoResolutionPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case hd1080p = "1080P"
    case uhd4k = "4K"

    public var id: String { rawValue }
}

// MARK: - 色彩滤镜预设（对标开拍口播质感滤镜）

public enum ColorFilterPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case original = "original"
    case cleanNatural = "cleanNatural"
    case coolPorcelain = "coolPorcelain"
    case creamySkin = "creamySkin"
    case peachGlow = "peachGlow"
    case studioCinema = "studioCinema"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: return "原图"
        case .cleanNatural: return "清透"
        case .coolPorcelain: return "冷白皮"
        case .creamySkin: return "奶油肌"
        case .peachGlow: return "蜜桃"
        case .studioCinema: return "高级感"
        }
    }

    public var badgeColorHex: (Double, Double, Double) {
        switch self {
        case .original: return (0.55, 0.58, 0.65)
        case .cleanNatural: return (0.32, 0.72, 0.95)
        case .coolPorcelain: return (0.62, 0.75, 1.00)
        case .creamySkin: return (0.96, 0.84, 0.68)
        case .peachGlow: return (0.98, 0.56, 0.66)
        case .studioCinema: return (0.45, 0.52, 0.78)
        }
    }
}

// MARK: - 开拍原版美白 LUT 风格

public enum KaipaiWhitenStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case skinLookup512 = "skin_lookup_table"
    case ambiance512 = "ambianceSkin512"
    case tone7Plus = "7+tone"
    case tune2 = "skinBeautyTune2"
    case tune3 = "skinBeautyTune3"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .skinLookup512: return "开拍通透"
        case .ambiance512: return "开拍氛围"
        case .tone7Plus: return "7+白皙"
        case .tune2: return "开拍柔肤"
        case .tune3: return "开拍质感"
        }
    }

    public var is8x8: Bool {
        switch self {
        case .skinLookup512, .ambiance512: return true
        case .tone7Plus, .tune2, .tune3: return false
        }
    }
}

// MARK: - 纯净开拍 4.4.75 原版美颜参数（MTFilter_SkinBeautify + Anatta + 官方 LUT）

public struct BeautyParameters: Codable, Equatable, Sendable {
    /// 开拍 MTFilter_SkinBeautify 4x 强光高反差去暗瑕磨皮 (0.0 ... 1.0)
    public var skinSmoothing: Double
    /// 开拍官方 3D LUT 美白强度 (0.0 ... 1.0)
    public var skinWhitening: Double
    /// 开拍官方美白 LUT 风格
    public var whitenStyle: KaipaiWhitenStyle
    /// 开拍官方 cold_lut / warm_lut 肤色冷暖 (-1.0 ... +1.0)
    public var skinColdWarm: Double
    /// 开拍 MTFilter_SkinBeautify 3x3 高反差立体清晰 (0.0 ... 1.0)
    public var sharpen: Double
    /// 开拍 MTFilter_RemovePouchAnatta 去黑眼圈/眼袋 (0.0 ... 1.0)
    public var removePouch: Double
    /// 开拍暗纹提亮算法 去法令纹 (0.0 ... 1.0)
    public var removeNasolabial: Double
    /// 开拍 MTFilter_BrightEyeAnatta 亮眼提神 (0.0 ... 1.0)
    public var brightEyes: Double
    /// 开拍 MTFilter_WhiteTeethAnatta TeethWhiteLut 牙齿美白 (0.0 ... 1.0)
    public var whiteTeeth: Double
    /// 瘦脸 (0.0 ... 1.0)
    public var faceSlimming: Double
    /// 大眼 (0.0 ... 1.0)
    public var eyeEnlarging: Double
    /// 总开关（用于长按对比原图）
    public var isEnabled: Bool

    public init(
        skinSmoothing: Double = 0.50,
        skinWhitening: Double = 0.30,
        whitenStyle: KaipaiWhitenStyle = .skinLookup512,
        skinColdWarm: Double = 0.0,
        sharpen: Double = 0.25,
        removePouch: Double = 0.50,
        removeNasolabial: Double = 0.50,
        brightEyes: Double = 0.30,
        whiteTeeth: Double = 0.25,
        faceSlimming: Double = 0.28,
        eyeEnlarging: Double = 0.16,
        isEnabled: Bool = true
    ) {
        self.skinSmoothing = skinSmoothing
        self.skinWhitening = skinWhitening
        self.whitenStyle = whitenStyle
        self.skinColdWarm = skinColdWarm
        self.sharpen = sharpen
        self.removePouch = removePouch
        self.removeNasolabial = removeNasolabial
        self.brightEyes = brightEyes
        self.whiteTeeth = whiteTeeth
        self.faceSlimming = faceSlimming
        self.eyeEnlarging = eyeEnlarging
        self.isEnabled = isEnabled
    }

    public static let off = BeautyParameters(
        skinSmoothing: 0,
        skinWhitening: 0,
        whitenStyle: .skinLookup512,
        skinColdWarm: 0,
        sharpen: 0,
        removePouch: 0,
        removeNasolabial: 0,
        brightEyes: 0,
        whiteTeeth: 0,
        faceSlimming: 0,
        eyeEnlarging: 0,
        isEnabled: false
    )

    /// 开拍自然（默认）
    public static let naturalDefault = BeautyParameters(
        skinSmoothing: 0.50,
        skinWhitening: 0.30,
        whitenStyle: .skinLookup512,
        skinColdWarm: 0.0,
        sharpen: 0.25,
        removePouch: 0.50,
        removeNasolabial: 0.50,
        brightEyes: 0.30,
        whiteTeeth: 0.25,
        faceSlimming: 0.28,
        eyeEnlarging: 0.16,
        isEnabled: true
    )

    /// 开拍透亮
    public static let goddessPreset = BeautyParameters(
        skinSmoothing: 0.68,
        skinWhitening: 0.48,
        whitenStyle: .ambiance512,
        skinColdWarm: -0.08,
        sharpen: 0.30,
        removePouch: 0.65,
        removeNasolabial: 0.65,
        brightEyes: 0.40,
        whiteTeeth: 0.35,
        faceSlimming: 0.42,
        eyeEnlarging: 0.28,
        isEnabled: true
    )

    /// 开拍清透
    public static let crispCreatorPreset = BeautyParameters(
        skinSmoothing: 0.42,
        skinWhitening: 0.22,
        whitenStyle: .tone7Plus,
        skinColdWarm: 0.08,
        sharpen: 0.40,
        removePouch: 0.45,
        removeNasolabial: 0.45,
        brightEyes: 0.35,
        whiteTeeth: 0.25,
        faceSlimming: 0.20,
        eyeEnlarging: 0.12,
        isEnabled: true
    )

    public var needsFaceLandmarks: Bool {
        guard isEnabled else { return false }
        return faceSlimming > 0.01
            || eyeEnlarging > 0.01
            || skinSmoothing > 0.01
            || removePouch > 0.01
            || removeNasolabial > 0.01
            || brightEyes > 0.01
            || whiteTeeth > 0.01
    }

    public var hasActiveAdjustments: Bool {
        guard isEnabled else { return false }
        return skinSmoothing > 0.01
            || skinWhitening > 0.01
            || abs(skinColdWarm) > 0.01
            || sharpen > 0.01
            || removePouch > 0.01
            || removeNasolabial > 0.01
            || brightEyes > 0.01
            || whiteTeeth > 0.01
            || faceSlimming > 0.01
            || eyeEnlarging > 0.01
    }
}

public enum SpeechEngineChoice: String, CaseIterable, Codable, Identifiable, Sendable {
    case sherpaStreaming = "sherpaStreaming"
    case appleNative = "appleNative"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sherpaStreaming: return "Sherpa 流式 (超低延迟)"
        case .appleNative: return "苹果原生语音"
        }
    }

    public var shortLabel: String {
        switch self {
        case .sherpaStreaming: return "Sherpa"
        case .appleNative: return "系统语音"
        }
    }
}

// MARK: - 悬浮提词窗外观配置

public struct PrompterAppearance: Codable, Equatable {
    /// 字号 (18 ... 48 pt)
    public var fontSize: Double = 26
    /// 背景不透明度 (0.20 ... 0.88)
    public var backgroundOpacity: Double = 0.56
    /// 匀速模式下的语速（字/分钟，100 ... 380）
    public var constantWordsPerMinute: Double = 210
    /// 底层语音识别引擎选择（默认优先使用离线流式 Sherpa-ONNX Zipformer）
    public var speechEngine: SpeechEngineChoice = .sherpaStreaming
    /// 是否开启“说重来自动退回上一句”
    public var voiceRedoCommandEnabled: Bool = true
    /// 智能声控防卡死兜底（说话时若识别短暂未命中，按你的语速轻柔推进，停顿即停）
    public var vadFallbackGlideEnabled: Bool = true
    /// 水平镜像（外接分光提词器物理镜面时使用）
    public var isMirroredHorizontally: Bool = false

    public init() {}
}

// MARK: - 口播文稿模型与持久化仓库

public struct PrompterScript: Identifiable, Codable, Equatable {
    public var id: UUID
    public var title: String
    public var content: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        content: String,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.updatedAt = updatedAt
    }

    /// 有效字数（去除空白换行）
    public var characterCount: Int {
        content.filter { !$0.isWhitespace && !$0.isNewline }.count
    }

    /// 预计口播时长（按中文正常口播 220 字/分钟估算）
    public var estimatedDurationText: String {
        let totalSeconds = max(5, Int((Double(characterCount) / 220.0) * 60.0))
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

public final class ScriptStore: ObservableObject {
    @Published public var scripts: [PrompterScript] = []
    @Published public var selectedScriptID: UUID

    private let scriptsStorageKey = "kaipai.prompter.scripts.v1"
    private let selectedIDStorageKey = "kaipai.prompter.selectedScriptID.v1"

    public init() {
        let loaded: [PrompterScript]
        if let data = UserDefaults.standard.data(forKey: scriptsStorageKey),
           let decoded = try? JSONDecoder().decode([PrompterScript].self, from: data),
           !decoded.isEmpty {
            loaded = decoded
        } else {
            loaded = Self.defaultSampleScripts()
        }
        self.scripts = loaded

        if let idStr = UserDefaults.standard.string(forKey: selectedIDStorageKey),
           let savedUUID = UUID(uuidString: idStr),
           loaded.contains(where: { $0.id == savedUUID }) {
            self.selectedScriptID = savedUUID
        } else {
            self.selectedScriptID = loaded[0].id
        }
    }

    public var currentScript: PrompterScript {
        if let match = scripts.first(where: { $0.id == selectedScriptID }) {
            return match
        }
        return scripts.first ?? Self.defaultSampleScripts()[0]
    }

    public func select(_ script: PrompterScript) {
        selectedScriptID = script.id
        persist()
    }

    public func updateScript(id: UUID, title: String, content: String) {
        guard let idx = scripts.firstIndex(where: { $0.id == id }) else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        scripts[idx].title = trimmedTitle.isEmpty ? Self.inferTitle(from: content) : trimmedTitle
        scripts[idx].content = content
        scripts[idx].updatedAt = Date()
        persist()
    }

    @discardableResult
    public func createScript(title: String, content: String) -> PrompterScript {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? Self.inferTitle(from: content) : trimmedTitle
        let newScript = PrompterScript(title: finalTitle, content: content, updatedAt: Date())
        scripts.insert(newScript, at: 0)
        selectedScriptID = newScript.id
        persist()
        return newScript
    }

    public func deleteScript(id: UUID) {
        scripts.removeAll { $0.id == id }
        if scripts.isEmpty {
            scripts = Self.defaultSampleScripts()
        }
        if !scripts.contains(where: { $0.id == selectedScriptID }) {
            selectedScriptID = scripts[0].id
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(scripts) {
            UserDefaults.standard.set(data, forKey: scriptsStorageKey)
        }
        UserDefaults.standard.set(selectedScriptID.uuidString, forKey: selectedIDStorageKey)
    }

    public static func inferTitle(from content: String) -> String {
        let firstLine = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "新建口播稿"
        return String(firstLine.prefix(16))
    }

    public static func defaultSampleScripts() -> [PrompterScript] {
        [
            PrompterScript(
                title: "自媒体系统展示（示例稿）",
                content: """
你看，这是我换上这套自媒体系统之后，账号后台收到的 99+ 点赞收藏还有新增关注。
再看我电脑屏幕左边这一排，有点像微信通讯录一样：总编、选题、文案、审稿全都在里面随时待命。
以前我拍一条口播视频，光是背词和反复NG就要折腾两个小时，眼神还总是不自觉往旁边飘。
现在提词框就直接悬浮在镜头正下方，我读快它就走快，我停顿思考它就立刻停住等我，眼神全程自然看着镜头，一遍就能轻松过稿！
"""
            ),
            PrompterScript(
                title: "知识干货口播模板（60秒）",
                content: """
很多人问我，为什么同样是拍口播视频，别人的完播率能到百分之四十，而你的视频前三秒就被划走了？
核心原因其实只有两个字：眼神和节奏。
第一，提词区域一定要贴近前置摄像头，千万不要放在屏幕最底下，否则观众一眼就能看出你在低头念稿。
第二，善用自然的停顿和重音，不要像机器人一样匀速背书。现在打开语速跟随模式，你可以随时自由发挥，说完回到正文，字幕依然能稳稳接上你的节奏。
"""
            )
        ]
    }
}
