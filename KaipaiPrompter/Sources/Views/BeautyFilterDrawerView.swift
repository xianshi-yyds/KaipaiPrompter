import SwiftUI

public enum StudioDrawerTab: String, CaseIterable, Identifiable {
    case beauty = "开拍美颜"
    case filter = "风格预设"
    case adjust = "调节"

    public var id: String { rawValue }
}

public enum BeautySubSection: String, CaseIterable, Identifiable {
    case skin = "开拍美肤"
    case anatta = "精修美型"

    public var id: String { rawValue }
}

/// 底部半透明毛玻璃纯开拍美颜（MTFilter_SkinBeautify + Anatta + 官方 LUT）/ 预设 / 画面调节面板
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
                                .fill(activeTab == tab ? Color(red: 1.0, green: 0.30, blue: 0.47) : .clear)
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

    // MARK: - Tab 1: 纯开拍 4.4.75 原版美肤 + Anatta 精修美型

    private var beautySlidersContent: some View {
        VStack(spacing: 10) {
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
                                        ? Color(red: 1.0, green: 0.88, blue: 0.92)
                                        : Color.white.opacity(0.12)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Text("468点3D · 开拍美颜")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(red: 1.0, green: 0.52, blue: 0.65))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(red: 1.0, green: 0.30, blue: 0.47).opacity(0.22)))
            }

            // 一键开拍风格预设条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    presetChip(title: "原图", target: .off)
                    presetChip(title: "开拍自然", target: .naturalDefault)
                    presetChip(title: "开拍透亮", target: .goddessPreset)
                    presetChip(title: "开拍清透", target: .crispCreatorPreset)
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    if beautySubSection == .skin {
                        beautySliderRow(
                            title: "开拍磨皮",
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
                            title: "开拍美白",
                            icon: "sun.max",
                            value: Binding(
                                get: { cameraManager.beautyParams.skinWhitening },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.skinWhitening = $0
                                }
                            )
                        )

                        // 开拍官方美白 LUT 风格快速切换
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(KaipaiWhitenStyle.allCases) { style in
                                    let isCur = cameraManager.beautyParams.whitenStyle == style
                                    Button {
                                        cameraManager.beautyParams.isEnabled = true
                                        cameraManager.beautyParams.whitenStyle = style
                                    } label: {
                                        Text(style.title)
                                            .font(.system(size: 11, weight: isCur ? .bold : .medium))
                                            .foregroundColor(isCur ? .white : .white.opacity(0.75))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(
                                                Capsule().fill(
                                                    isCur
                                                        ? Color(red: 1.0, green: 0.30, blue: 0.47)
                                                        : Color.white.opacity(0.10)
                                                )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        beautySliderRow(
                            title: "去黑眼圈",
                            icon: "eye.slash",
                            value: Binding(
                                get: { cameraManager.beautyParams.removePouch },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.removePouch = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "去法令纹",
                            icon: "wand.and.stars",
                            value: Binding(
                                get: { cameraManager.beautyParams.removeNasolabial },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.removeNasolabial = $0
                                }
                            )
                        )

                        signedBeautySliderRow(
                            title: "冷暖肤色",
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
                            title: "立体清晰",
                            icon: "viewfinder",
                            value: Binding(
                                get: { cameraManager.beautyParams.sharpen },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.sharpen = $0
                                }
                            )
                        )
                    } else {
                        beautySliderRow(
                            title: "亮眼提神",
                            icon: "eye",
                            value: Binding(
                                get: { cameraManager.beautyParams.brightEyes },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.brightEyes = $0
                                }
                            )
                        )

                        beautySliderRow(
                            title: "牙齿美白",
                            icon: "mouth",
                            value: Binding(
                                get: { cameraManager.beautyParams.whiteTeeth },
                                set: {
                                    cameraManager.beautyParams.isEnabled = true
                                    cameraManager.beautyParams.whiteTeeth = $0
                                }
                            )
                        )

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
            .frame(maxHeight: 235)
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
                            ? Color(red: 1.0, green: 0.30, blue: 0.47)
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
                .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.68))
                .frame(width: 18)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 58, alignment: .leading)

            Slider(value: value, in: 0.0...1.0)
                .tint(Color(red: 1.0, green: 0.30, blue: 0.47))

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

    // MARK: - Tab 2: 开拍原版风格预设

    private var filterPresetsContent: some View {
        let presets: [(String, BeautyParameters, (Double, Double, Double))] = [
            ("原图", .off, (0.45, 0.48, 0.55)),
            ("开拍自然", .naturalDefault, (1.00, 0.45, 0.58)),
            ("开拍透亮", .goddessPreset, (0.76, 0.72, 1.00)),
            ("开拍清透", .crispCreatorPreset, (0.35, 0.78, 0.96))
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
                .toggleStyle(SwitchToggleStyle(tint: Color(red: 1.0, green: 0.30, blue: 0.47)))

                Toggle(isOn: $cameraManager.isGridVisible) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.3x3")
                            .foregroundColor(.white.opacity(0.8))
                        Text("构图线")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
                .toggleStyle(SwitchToggleStyle(tint: Color(red: 1.0, green: 0.30, blue: 0.47)))
            }
        }
    }
}
