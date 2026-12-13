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

// MARK: - 实时自然美颜参数

public struct BeautyParameters: Codable, Equatable, Sendable {
    /// GPUPixel 高反差磨皮柔肤 (0.0 ... 1.0)
    public var skinSmoothing: Double
    /// GPUPixel 肤色查找表美白 (0.0 ... 1.0)
    public var skinWhitening: Double
    /// GPUPixel 106点 AI 瘦脸 (0.0 ... 1.0)
    public var faceSlimming: Double
    /// GPUPixel 106点 AI 大眼 (0.0 ... 1.0)
    public var eyeEnlarging: Double
    /// GPUPixel 106点自然口红 (0.0 ... 1.0)
    public var lipstick: Double
    /// GPUPixel 106点元气腮红 (0.0 ... 1.0)
    public var blusher: Double
    /// 红润气色 (0.0 ... 1.0)
    public var rosyComplexion: Double
    /// AI 去法令纹 (0.0 ... 1.0，基于 Vision 人脸鼻翼-嘴角区域定位柔化提亮)
    public var nasolabialRemoval: Double
    /// AI 淡化黑眼圈/泪沟 (0.0 ... 1.0，基于 Vision 眼下区域定位提亮)
    public var darkCircleRemoval: Double
    /// 五官清晰锐化 (0.0 ... 1.0)
    public var clarity: Double
    /// 叠加色彩滤镜
    public var filterPreset: ColorFilterPreset
    /// 总开关（用于长按对比原图）
    public var isEnabled: Bool

    public init(
        skinSmoothing: Double = 0.56,
        skinWhitening: Double = 0.36,
        faceSlimming: Double = 0.38,
        eyeEnlarging: Double = 0.24,
        lipstick: Double = 0.16,
        blusher: Double = 0.14,
        rosyComplexion: Double = 0.18,
        nasolabialRemoval: Double = 0.58,
        darkCircleRemoval: Double = 0.38,
        clarity: Double = 0.30,
        filterPreset: ColorFilterPreset = .cleanNatural,
        isEnabled: Bool = true
    ) {
        self.skinSmoothing = skinSmoothing
        self.skinWhitening = skinWhitening
        self.faceSlimming = faceSlimming
        self.eyeEnlarging = eyeEnlarging
        self.lipstick = lipstick
        self.blusher = blusher
        self.rosyComplexion = rosyComplexion
        self.nasolabialRemoval = nasolabialRemoval
        self.darkCircleRemoval = darkCircleRemoval
        self.clarity = clarity
        self.filterPreset = filterPreset
        self.isEnabled = isEnabled
    }

    public static let off = BeautyParameters(
        skinSmoothing: 0,
        skinWhitening: 0,
        faceSlimming: 0,
        eyeEnlarging: 0,
        lipstick: 0,
        blusher: 0,
        rosyComplexion: 0,
        nasolabialRemoval: 0,
        darkCircleRemoval: 0,
        clarity: 0,
        filterPreset: .original,
        isEnabled: false
    )

    public static let naturalDefault = BeautyParameters(
        skinSmoothing: 0.56,
        skinWhitening: 0.36,
        faceSlimming: 0.38,
        eyeEnlarging: 0.24,
        lipstick: 0.16,
        blusher: 0.14,
        rosyComplexion: 0.18,
        nasolabialRemoval: 0.58,
        darkCircleRemoval: 0.38,
        clarity: 0.30,
        filterPreset: .cleanNatural,
        isEnabled: true
    )

    public static let goddessPreset = BeautyParameters(
        skinSmoothing: 0.72,
        skinWhitening: 0.52,
        faceSlimming: 0.58,
        eyeEnlarging: 0.42,
        lipstick: 0.36,
        blusher: 0.28,
        rosyComplexion: 0.24,
        nasolabialRemoval: 0.72,
        darkCircleRemoval: 0.52,
        clarity: 0.35,
        filterPreset: .coolPorcelain,
        isEnabled: true
    )

    public static let crispCreatorPreset = BeautyParameters(
        skinSmoothing: 0.40,
        skinWhitening: 0.22,
        faceSlimming: 0.28,
        eyeEnlarging: 0.12,
        lipstick: 0.06,
        blusher: 0.05,
        rosyComplexion: 0.12,
        nasolabialRemoval: 0.48,
        darkCircleRemoval: 0.32,
        clarity: 0.42,
        filterPreset: .studioCinema,
        isEnabled: true
    )

    public var needsFaceLandmarks: Bool {
        guard isEnabled else { return false }
        return faceSlimming > 0.01
            || eyeEnlarging > 0.01
            || nasolabialRemoval > 0.01
            || darkCircleRemoval > 0.01
            || lipstick > 0.01
            || blusher > 0.01
    }

    public var hasActiveAdjustments: Bool {
        guard isEnabled else { return false }
        return skinSmoothing > 0.01
            || skinWhitening > 0.01
            || rosyComplexion > 0.01
            || clarity > 0.01
            || needsFaceLandmarks
            || filterPreset != .original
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
