import SwiftUI

/// 1:1 还原开拍截图的半透明悬浮提词卡片：
/// - 默认贴近屏幕顶部前置摄像头正下方，保证口播眼神自然直视镜头；
/// - 支持左上角 / 顶栏自由拖拽位置，右下角对角线自由缩放卡片宽高；
/// - 已读文字自动柔化变暗、当前朗读短语暖金高亮、未读文字清晰纯白，并随语速自动平滑滚至视线黄金位；
/// - 点击任意一句即可瞬移跟读位置；该卡片仅作为屏幕悬浮层，绝不会被录进最终视频。
public struct FloatingPrompterCardView: View {
    @ObservedObject public var tracker: VoicePrompterTracker
    @Binding public var appearance: PrompterAppearance
    @Binding public var isVisible: Bool
    public var containerSize: CGSize
    public var onOpenScriptEditor: () -> Void

    // 卡片位置与尺寸状态（相对于顶部默认黄金视线位的偏移）
    @State private var cardOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize? = nil

    @State private var cardWidth: CGFloat = 0
    @State private var cardHeight: CGFloat = 295
    @State private var resizeStartSize: CGSize? = nil

    @State private var showInlineSettings: Bool = false

    public init(
        tracker: VoicePrompterTracker,
        appearance: Binding<PrompterAppearance>,
        isVisible: Binding<Bool>,
        containerSize: CGSize,
        onOpenScriptEditor: @escaping () -> Void
    ) {
        self.tracker = tracker
        self._appearance = appearance
        self._isVisible = isVisible
        self.containerSize = containerSize
        self.onOpenScriptEditor = onOpenScriptEditor
    }

    private var effectiveWidth: CGFloat {
        let defaultW = max(260, containerSize.width - 28)
        let current = (cardWidth <= 10) ? defaultW : cardWidth
        return min(max(230, current), max(260, containerSize.width - 16))
    }

    private var effectiveHeight: CGFloat {
        let maxH = max(220, containerSize.height * 0.62)
        return min(max(175, cardHeight), maxH)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().background(Color.white.opacity(0.10))

            scriptScrollArea

            if showInlineSettings {
                inlineQuickSettingsPanel
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            bottomActionToolbar
        }
        .frame(width: effectiveWidth, height: effectiveHeight)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(appearance.backgroundOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                )
        )
        .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 6)
        .offset(clampedOffset(cardOffset))
        .onAppear {
            if cardWidth <= 10 {
                cardWidth = max(260, containerSize.width - 28)
            }
            tracker.appearance = appearance
            tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(appearance.fontSize))
        }
        .onChange(of: containerSize.width) { newW in
            if newW > 100 && abs(cardWidth - newW) < 40 {
                cardWidth = newW - 28
            }
            tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(appearance.fontSize))
        }
        .onChange(of: appearance) { newValue in
            tracker.appearance = newValue
            tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(newValue.fontSize))
        }
    }

    // MARK: - 1. 顶部拖拽与语音状态栏（还原截图紫白胶囊样式，但完全免费不限时）

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            // 左上角四向拖拽手柄
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white.opacity(0.88))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())

            Spacer(minLength: 4)

            // 中央状态胶囊（点击开始/暂停跟读）
            Button {
                tracker.toggleActive()
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(tracker.isTrackingActive ? Color(red: 0.16, green: 0.88, blue: 0.44) : Color.gray)
                        .frame(width: 7, height: 7)

                    Text(centerBadgeText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.14, green: 0.12, blue: 0.22))
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.92, green: 0.85, blue: 1.0),
                                    Color(red: 0.85, green: 0.90, blue: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
            }
            .buttonStyle(.plain)

            // 模式快切按钮（AI语速 / 匀速）
            Button {
                tracker.scrollMode = (tracker.scrollMode == .voiceFollow) ? .constantSpeed : .voiceFollow
            } label: {
                Text(tracker.scrollMode == .voiceFollow ? "AI跟读" : "匀速")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            // 重置回开头按钮
            Button {
                tracker.resetToStart()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            // 右上角隐藏提词窗
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isVisible = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .gesture(cardMoveGesture)
    }

    private var centerBadgeText: String {
        if tracker.isTrackingActive {
            return tracker.scrollMode == .voiceFollow ? "AI语速跟随中 · 停顿即停" : "匀速提词中 · 点击暂停"
        } else {
            return tracker.scrollMode == .voiceFollow ? "点击开启 AI语速跟随" : "点击开启匀速滚动"
        }
    }

    // MARK: - 2. 核心平滑滚词区域（靠近镜头黄金视线锚点）

    private var scriptScrollArea: some View {
        ZStack(alignment: .leading) {
            // 左侧黄金视线指示槽（提示视线保持在卡片偏上方最贴近前置镜头）
            VStack(spacing: 0) {
                Spacer().frame(height: max(22, effectiveHeight * 0.16))
                Capsule()
                    .fill(Color(red: 1.0, green: 0.86, blue: 0.35).opacity(0.85))
                    .frame(width: 3.5, height: CGFloat(appearance.fontSize * 1.25))
                Spacer()
            }
            .padding(.leading, 5)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: CGFloat(appearance.fontSize * 0.42)) {
                        // 顶部小留白，使首行就处于偏上近镜头位置
                        Color.clear
                            .frame(height: 10)
                            .id("prompter_top_pad")

                        ForEach(tracker.displayLines) { line in
                            Text(styledAttributedLine(for: line))
                                .font(.system(size: CGFloat(appearance.fontSize), weight: .semibold))
                                .shadow(color: Color.black.opacity(0.55), radius: 2, x: 0, y: 1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                                .id(line.id)
                                .onTapGesture {
                                    tracker.jumpToLine(line)
                                }
                        }

                        // 底部留白，确保最后几行也能顺利上滚到镜头正下方的黄金视线区
                        Color.clear
                            .frame(height: max(110, effectiveHeight * 0.56))
                    }
                    .padding(.horizontal, 16)
                }
                .scaleEffect(x: appearance.isMirroredHorizontally ? -1 : 1, y: 1)
                .onChange(of: tracker.activeLineIndex) { newLineID in
                    withAnimation(.interpolatingSpring(stiffness: 155, damping: 23)) {
                        proxy.scrollTo(newLineID, anchor: UnitPoint(x: 0.5, y: 0.20))
                    }
                }
                .onChange(of: tracker.displayLines.count) { _ in
                    proxy.scrollTo(tracker.activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.20))
                }
            }
        }
    }

    /// 构造单行的三段式视觉高亮：已读柔化变暗 -> 正在读的词暖金高亮 -> 未读正文高对比纯白
    private func styledAttributedLine(for line: PrompterDisplayLine) -> AttributedString {
        let cursorChar = tracker.currentGlobalCharOffset
        let chars = Array(line.text)
        var result = AttributedString()

        // 估算该行内每个字符对应的全局偏移
        for (offset, ch) in chars.enumerated() {
            let globalPos = line.globalCharStart + offset
            var piece = AttributedString(String(ch))

            if cursorChar <= 0 {
                // 尚未开始跟读：首行微亮提示，其余纯白
                piece.foregroundColor = .white.opacity(0.96)
            } else if globalPos < cursorChar - 1 {
                // 已读过：柔和半透明，避免视线回看串行
                piece.foregroundColor = .white.opacity(0.38)
            } else if globalPos >= cursorChar - 1 && globalPos < cursorChar + 5 {
                // 当前正在朗读的焦点字词：醒目暖金高亮
                piece.foregroundColor = Color(red: 1.0, green: 0.88, blue: 0.34)
            } else {
                // 待读下文：清晰高对比纯白
                piece.foregroundColor = .white.opacity(0.96)
            }
            result.append(piece)
        }
        return result
    }

    // MARK: - 3. 卡片内嵌快捷设置面板（点左下角齿轮展开）

    private var inlineQuickSettingsPanel: some View {
        VStack(spacing: 8) {
            Divider().background(Color.white.opacity(0.14))

            HStack(spacing: 10) {
                Text("底色透明")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                Slider(value: $appearance.backgroundOpacity, in: 0.18...0.88)
                    .tint(.white)
                Text("\(Int(appearance.backgroundOpacity * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.75))
                    .frame(width: 34, alignment: .trailing)
            }

            if tracker.scrollMode == .constantSpeed {
                HStack(spacing: 10) {
                    Text("匀速语速")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                    Slider(value: $appearance.constantWordsPerMinute, in: 100...360, step: 10)
                        .tint(Color(red: 0.45, green: 0.68, blue: 1.0))
                    Text("\(Int(appearance.constantWordsPerMinute))字/分")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 54, alignment: .trailing)
                }
            }

            HStack(spacing: 12) {
                Toggle("说“重来”退回上一句", isOn: $appearance.voiceRedoCommandEnabled)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.88))
                    .toggleStyle(SwitchToggleStyle(tint: Color(red: 0.28, green: 0.52, blue: 1.0)))

                Button {
                    appearance.isMirroredHorizontally.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        Text("镜像")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(appearance.isMirroredHorizontally ? .black : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(appearance.isMirroredHorizontally ? Color.yellow : Color.white.opacity(0.16))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - 4. 底部五键工具栏（1:1 对应截图：设置齿轮、编辑文稿、A+、A-、右下角拖拽缩放）

    private var bottomActionToolbar: some View {
        HStack(spacing: 0) {
            // 1. 提词框设置
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showInlineSettings.toggle()
                }
            } label: {
                Image(systemName: showInlineSettings ? "gearshape.fill" : "gearshape")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(showInlineSettings ? Color(red: 0.62, green: 0.78, blue: 1.0) : .white.opacity(0.9))
                    .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.plain)

            // 2. 编辑/切换口播稿
            Button {
                onOpenScriptEditor()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.plain)

            // 3. A+ 放大字号
            Button {
                appearance.fontSize = min(46, appearance.fontSize + 2)
            } label: {
                Text("A+")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.plain)

            // 4. A- 缩小字号
            Button {
                appearance.fontSize = max(18, appearance.fontSize - 2)
            } label: {
                Text("A-")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.plain)

            // 5. 右下角无级缩放手柄
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
                .gesture(cardResizeGesture)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
    }

    // MARK: - Gestures (Move & Resize)

    private var cardMoveGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if dragStartOffset == nil {
                    dragStartOffset = cardOffset
                }
                let base = dragStartOffset ?? .zero
                cardOffset = clampedOffset(CGSize(
                    width: base.width + value.translation.width,
                    height: base.height + value.translation.height
                ))
            }
            .onEnded { _ in
                dragStartOffset = nil
            }
    }

    private var cardResizeGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if resizeStartSize == nil {
                    resizeStartSize = CGSize(width: effectiveWidth, height: effectiveHeight)
                }
                guard let start = resizeStartSize else { return }
                let newW = min(max(230, start.width + value.translation.width * 1.4), max(260, containerSize.width - 16))
                let newH = min(max(175, start.height + value.translation.height), max(220, containerSize.height * 0.62))
                cardWidth = newW
                cardHeight = newH
                tracker.updateCardMetrics(cardWidth: newW, fontSize: CGFloat(appearance.fontSize))
            }
            .onEnded { _ in
                resizeStartSize = nil
            }
    }

    private func clampedOffset(_ raw: CGSize) -> CGSize {
        let maxX = max(0, (containerSize.width - effectiveWidth) * 0.5)
        let minY: CGFloat = -12
        let maxY = max(40, containerSize.height - effectiveHeight - 190)
        return CGSize(
            width: min(max(-maxX, raw.width), maxX),
            height: min(max(minY, raw.height), maxY)
        )
    }
}
