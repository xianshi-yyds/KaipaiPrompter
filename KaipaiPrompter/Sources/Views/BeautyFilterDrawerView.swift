import SwiftUI

public enum StudioDrawerTab: String, CaseIterable, Identifiable {
    case beauty = "美颜"
    case filter = "滤镜"
    case adjust = "调节"

    public var id: String { rawValue }
}

public enum BeautySubSection: String, CaseIterable, Identifiable {
    case skin = "美肤 · 去纹"
    case reshapeMakeup = "瘦脸 · 美妆"

    public var id: String { rawValue }
}

/// 底部半透明毛玻璃美颜（GPUPixel 106点 + Vision AI 去法令纹）/ 滤镜 / 画面调节面板
public struct BeautyFilterDrawerView: View {
    @ObservedObject public var cameraManager: CameraRecorderManager
    @Binding public var activeTab: StudioDrawerTab
    public var onDismiss: () -> Void

    @State private var isPressingCompare: Bool = false
    @State private var beautySubSection: BeautySubSection = .skin

    public init(
        cameraManager: CameraRecorderManager,
        activeTab: Binding<StudioDrawerTab>,
        onDismiss: @escaping () -> Void
    ) {
        self.cameraManager = cameraManager
        self._activeTab = activeTab
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 14) {
            // 顶栏切换与“按住对比原图”按钮
            HStack(spacing: 18) {
                ForEach(StudioDrawerTab.allCases) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            activeTab = tab
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Text(tab.rawValue)
                                .font(.system(size: 15, weight: activeTab == tab ? .bold : .medium))
                                .foregroundColor(activeTab == tab ? .white : .white.opacity(0.55))
                            Circle()
                                .fill(activeTab == tab ? Color(red: 0.28, green: 0.50, blue: 1.0) : .clear)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                // 按住对比原图
                Text(isPressingCompare ? "原图预览中" : "按住对比")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isPressingCompare ? .black : .white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(isPressingCompare ? Color.yellow : Color.white.opacity(0.15))
                    )
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                if !isPressingCompare {
                                    isPressingCompare = true
                                    cameraManager.setTemporaryBypassBeauty(true)
                                }
                            }
                            .onEnded { _ in
                                isPressingCompare = false
                                cameraManager.setTemporaryBypassBeauty(false)
                            }
                    )

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }

            switch activeTab {
            case .beauty:
                beautySlidersContent
            case .filter:
                filterPresetsContent
            case .adjust:
                cameraAdjustContent
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 22)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.90))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                )
        )
    }

    // MARK: - Tab 1: GPUPixel 106点商业级美肤 + 美型美妆面板

    private var beautySlidersContent: some View {
        VStack(spacing: 10) {
            // 顶排：一键风格预设 + 子分区切换（美肤去纹 / 瘦脸美妆）
            HStack(spacing: 8) {
                ForEach(BeautySubSection.allCases) { sec in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            beautySubSection = sec
                        }
                    } label: {
                        Text(sec.rawValue)
                            .font(.system(size: 12, weight: beautySubSection == sec ? .bold : .medium))
                            .foregroundColor(beautySubSection == sec ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(
                                    beautySubSection == sec
                                        ? Color(red: 0.88, green: 0.93, blue: 1.0)
                                        : Color.white.opacity(0.12)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Text("Metal 60fps 零拷贝")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(red: 0.45, green: 0.92, blue: 0.68))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(red: 0.14, green: 0.62, blue: 0.36).opacity(0.24)))
            }

            // 一键风格预设条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    presetChip(title: "无美颜", target: .off)
                    presetChip(title: "自然推荐", target: .naturalDefault)
                    presetChip(title: "冷白女神", target: .goddessPreset)
                    presetChip(title: "清晰博主", target: .crispCreatorPreset)
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    if beautySubSection == .skin {
                        beautySliderRow(
                            title: "磨皮柔肤",
                            icon: "sparkles",
                            value: Binding(
                                get: { cameraManager.beautyParams.skinSmoothing },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.skinSmoothing = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "去法令纹",
                            icon: "face.smiling",
                            value: Binding(
                                get: { cameraManager.beautyParams.nasolabialRemoval },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.nasolabialRemoval = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "淡黑眼圈",
                            icon: "eye",
                            value: Binding(
                                get: { cameraManager.beautyParams.darkCircleRemoval },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.darkCircleRemoval = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "美白提亮",
                            icon: "sun.max",
                            value: Binding(
                                get: { cameraManager.beautyParams.skinWhitening },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.skinWhitening = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "红润气色",
                            icon: "drop.fill",
                            value: Binding(
                                get: { cameraManager.beautyParams.rosyComplexion },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.rosyComplexion = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "五官清晰",
                            icon: "viewfinder",
                            value: Binding(
                                get: { cameraManager.beautyParams.clarity },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.clarity = $0
                                }
                            )
                        )
                    } else {
                        beautySliderRow(
                            title: "AI 瘦脸",
                            icon: "face.dashed",
                            value: Binding(
                                get: { cameraManager.beautyParams.faceSlimming },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.faceSlimming = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "AI 大眼",
                            icon: "eye.circle",
                            value: Binding(
                                get: { cameraManager.beautyParams.eyeEnlarging },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.eyeEnlarging = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "自然口红",
                            icon: "mouth",
                            value: Binding(
                                get: { cameraManager.beautyParams.lipstick },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.lipstick = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "元气腮红",
                            icon: "heart.circle",
                            value: Binding(
                                get: { cameraManager.beautyParams.blusher },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.blusher = $0
                                }
                            )
                        )
                    }
                }
            }
            .frame(maxHeight: 225)
        }
    }

    private func presetChip(title: String, target: BeautyParameters) -> some View {
        let isSelected = (cameraManager.beautyParams == target)
        return Button {
            cameraManager.beautyParams = target
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(isSelected ? .white : .white.opacity(0.8))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        isSelected
                            ? Color(red: 0.25, green: 0.45, blue: 0.98)
                            : Color.white.opacity(0.12)
                    )
                )
        }
        .buttonStyle(.plain)
    }

    private func beautySliderRow(title: String, icon: String, value: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(Color(red: 0.56, green: 0.74, blue: 1.0))
                .frame(width: 18)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 58, alignment: .leading)

            Slider(value: value, in: 0.0...1.0)
                .tint(Color(red: 0.28, green: 0.50, blue: 1.0))

            Text("\(Int(round(value.wrappedValue * 100)))")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 30, alignment: .trailing)
        }
    }

    // MARK: - Tab 2: 色彩滤镜面板

    private var filterPresetsContent: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(ColorFilterPreset.allCases) { preset in
                    let isSelected = cameraManager.beautyParams.isEnabled
                        && cameraManager.beautyParams.filterPreset == preset
                    let rgb = preset.badgeColorHex

                    Button {
                        cameraManager.beautyParams.isEnabled = true
                        cameraManager.beautyParams.filterPreset = preset
                    } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                Color(red: rgb.0, green: rgb.1, blue: rgb.2),
                                                Color(red: rgb.0 * 0.65, green: rgb.1 * 0.65, blue: rgb.2 * 0.75)
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 52, height: 52)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                isSelected ? Color.white : Color.white.opacity(0.2),
                                                lineWidth: isSelected ? 2.5 : 1
                                            )
                                    )

                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.white)
                                }
                            }

                            Text(preset.title)
                                .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .white : .white.opacity(0.75))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - Tab 3: 曝光补偿、夜间屏幕柔光补光与构图线

    private var cameraAdjustContent: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sun.min.fill")
                    .foregroundColor(.yellow)
                Text("曝光亮度")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 58, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { Double(cameraManager.exposureBias) },
                        set: { cameraManager.setExposureCompensation(Float($0)) }
                    ),
                    in: -2.0...2.0
                )
                .tint(.yellow)

                Text(String(format: "%+.1f", cameraManager.exposureBias))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                    .frame(width: 38, alignment: .trailing)
            }

            HStack(spacing: 16) {
                Toggle(isOn: $cameraManager.isScreenFillLightOn) {
                    HStack(spacing: 6) {
                        Image(systemName: cameraManager.isScreenFillLightOn ? "lightbulb.fill" : "lightbulb")
                            .foregroundColor(.yellow)
                        Text("暗光屏幕环形补光")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
                .toggleStyle(SwitchToggleStyle(tint: Color(red: 0.28, green: 0.52, blue: 1.0)))

                Toggle(isOn: $cameraManager.isGridVisible) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.3x3")
                            .foregroundColor(.white.opacity(0.8))
                        Text("构图线")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
                .toggleStyle(SwitchToggleStyle(tint: Color(red: 0.28, green: 0.52, blue: 1.0)))
            }
        }
    }
}
