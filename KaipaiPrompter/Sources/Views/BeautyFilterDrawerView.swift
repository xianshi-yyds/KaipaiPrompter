import SwiftUI

public enum StudioDrawerTab: String, CaseIterable, Identifiable {
    case beauty = "剪映美颜"
    case filter = "风格预设"
    case adjust = "调节"

    public var id: String { rawValue }
}

public enum BeautySubSection: String, CaseIterable, Identifiable {
    case skin = "剪映美肤"
    case reshapeMakeup = "剪映美型"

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

                Text("剪映 SmoothV12 · 4x LUT")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(red: 0.45, green: 0.92, blue: 0.68))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(red: 0.14, green: 0.62, blue: 0.36).opacity(0.24)))
            }

            // 一键剪映风格预设条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    presetChip(title: "原图", target: .off)
                    presetChip(title: "剪映自然", target: .naturalDefault)
                    presetChip(title: "奶油冷白", target: .goddessPreset)
                    presetChip(title: "质感清晰", target: .crispCreatorPreset)
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    if beautySubSection == .skin {
                        beautySliderRow(
                            title: "剪映磨皮",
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
                            title: "肤色美白",
                            icon: "sun.max",
                            value: Binding(
                                get: { cameraManager.beautyParams.skinWhitening },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.skinWhitening = $0
                                }
                            )
                        )

                        signedBeautySliderRow(
                            title: "肤色冷暖",
                            icon: "thermometer.medium",
                            value: Binding(
                                get: { cameraManager.beautyParams.skinColdWarm },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.skinColdWarm = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "祛暗斑",
                            icon: "wand.and.stars",
                            value: Binding(
                                get: { cameraManager.beautyParams.blemishBrighten },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.blemishBrighten = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "清晰度",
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
                            title: "瘦脸",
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
                            title: "大眼",
                            icon: "eye.circle",
                            value: Binding(
                                get: { cameraManager.beautyParams.eyeEnlarging },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.eyeEnlarging = $0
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

    private func signedBeautySliderRow(title: String, icon: String, value: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(Color(red: 0.96, green: 0.74, blue: 0.36))
                .frame(width: 18)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 58, alignment: .leading)

            Slider(value: value, in: -1.0...1.0)
                .tint(Color(red: 0.96, green: 0.74, blue: 0.36))

            Text(String(format: "%+d", Int(round(value.wrappedValue * 100))))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))
                .frame(width: 36, alignment: .trailing)
        }
    }

    // MARK: - Tab 2: 剪映原生美颜风格预设

    private var filterPresetsContent: some View {
        let presets: [(String, BeautyParameters, (Double, Double, Double))] = [
            ("原图", .off, (0.45, 0.48, 0.55)),
            ("剪映自然", .naturalDefault, (0.32, 0.72, 0.95)),
            ("奶油冷白", .goddessPreset, (0.72, 0.80, 1.00)),
            ("质感清晰", .crispCreatorPreset, (0.95, 0.72, 0.36))
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(presets, id: \.0) { item in
                    let isSelected = (cameraManager.beautyParams == item.1)
                    let rgb = item.2
                    Button {
                        cameraManager.beautyParams = item.1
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
                            Text(item.0)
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
