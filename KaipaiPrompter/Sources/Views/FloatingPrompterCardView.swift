import SwiftUI

/// 1:1 还原开拍截图的半透明悬浮提词卡片 (v1.1.0 丝滑跟手拖拽 + 全局坐标系缩放 + 实时声波反馈)：
/// - 使用 `coordinateSpace: .global` + 无隐式动画偏移，手指拖动与缩放 120Hz 像素级实时跟随，彻底杜绝“瞬移”卡顿；
/// - 顶栏与四向移动手柄均可随时拖动，右下角对角线手柄无级缩放宽高；
/// - 实时显示绿色麦克风声波反馈与 AI 识别状态；点击任意一行即可瞬移接续跟读。
public struct FloatingPrompterCardView: View {
    @ObservedObject public var tracker: VoicePrompterTracker
    @Binding public var appearance: PrompterAppearance
    @Binding public var isVisible: Bool
    public var containerSize: CGSize
    public var onOpenScriptEditor: () -> Void

    // 卡片位置状态：分离“已落位偏移”与“实时手势增量”，配合全局坐标系确保手指拖动零跳动
    @State private var committedOffset: CGSize = .zero
    @State private var liveDragDelta: CGSize = .zero
    @State private var isDraggingCard: Bool = false

    // 卡片宽高状态：同样采用全局坐标系分离“已落位尺寸”与“实时缩放增量”
    @State private var committedWidth: CGFloat = 0
    @State private var committedHeight: CGFloat = 295
    @State private var liveResizeDelta: CGSize = .zero
    @State private var isResizingCard: Bool = false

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
        let baseW = (committedWidth <= 10) ? defaultW : committedWidth
        let rawW = baseW + liveResizeDelta.width * 1.35
        return min(max(230, rawW), max(260, containerSize.width - 14))
    }

    private var effectiveHeight: CGFloat {
        let maxH = max(230, containerSize.height * 0.64)
        let rawH = committedHeight + liveResizeDelta.height
        return min(max(175, rawH), maxH)
    }

    private var effectiveOffset: CGSize {
        clampedOffset(CGSize(
            width: committedOffset.width + liveDragDelta.width,
            height: committedOffset.height + liveDragDelta.height
        ))
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider().background(Color.white.opacity(0.10))

            scriptScrollArea

            if tracker.isTrackingActive && tracker.scrollMode == .voiceFollow && !tracker.liveRecognizedSnippet.isEmpty {
                liveHearingStrip
            }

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
                        .strokeBorder(
                            (isDraggingCard || isResizingCard)
                                ? Color(red: 0.48, green: 0.72, blue: 1.0).opacity(0.85)
                                : Color.white.opacity(0.16),
                            lineWidth: (isDraggingCard || isResizingCard) ? 1.6 : 0.8
                        )
                )
        )
        .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 6)
        .offset(x: effectiveOffset.width, y: effectiveOffset.height)
        // 关键：禁止对拖拽偏移与尺寸套用隐式 SwiftUI 动画，确保手指拖动每一帧实时紧跟
        .transaction { tx in
            if isDraggingCard || isResizingCard {
                tx.animation = nil
            }
        }
        .onAppear {
            if committedWidth <= 10 {
                committedWidth = max(260, containerSize.width - 28)
            }
            tracker.appearance = appearance
            tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(appearance.fontSize))
        }
        .onChange(of: containerSize.width) { newW in
            if newW > 100 && committedWidth <= 10 {
                committedWidth = newW - 28
            }
            tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(appearance.fontSize))
        }
        .onChange(of: appearance) { newValue in
            tracker.appearance = newValue
            tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(newValue.fontSize))
        }
    }

    // MARK: - 1. 顶部丝滑拖拽栏与实时语音声波状态胶囊

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            // 左上角四向拖拽手柄（大热区，按下即可 1pt 零延迟拖拽整个悬浮框）
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(isDraggingCard ? Color(red: 0.55, green: 0.78, blue: 1.0) : .white.opacity(0.9))
                .frame(width: 40, height: 38)
                .contentShape(Rectangle())
                .highPriorityGesture(makeCardMoveGesture(minDistance: 1))

            Spacer(minLength: 2)

            // 中央状态胶囊（带麦克风实时声波绿点，点击开始/暂停）
            Button {
                tracker.toggleActive()
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        if tracker.isTrackingActive && tracker.isUserSpeaking {
                            Circle()
                                .fill(Color(red: 0.16, green: 0.88, blue: 0.44).opacity(0.35))
                                .frame(
                                    width: CGFloat(10 + min(8, tracker.liveAudioLevel * 10)),
                                    height: CGFloat(10 + min(8, tracker.liveAudioLevel * 10))
                                )
                        }
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)
                    }
                    .frame(width: 14, height: 14)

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

            // 模式快切按钮（AI跟读 / 匀速）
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

            Spacer(minLength: 2)

            // 重置回开头按钮
            Button {
                tracker.resetToStart()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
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
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .simultaneousGesture(makeCardMoveGesture(minDistance: 6))
    }

    private var statusDotColor: Color {
        guard tracker.isTrackingActive else { return .gray }
        if tracker.scrollMode == .constantSpeed {
            return Color(red: 0.28, green: 0.54, blue: 1.0)
        }
        return tracker.isUserSpeaking
            ? Color(red: 0.14, green: 0.88, blue: 0.44)
            : Color(red: 0.96, green: 0.72, blue: 0.20)
    }

    private var centerBadgeText: String {
        if tracker.isTrackingActive {
            if tracker.scrollMode == .constantSpeed {
                return "匀速提词中 · 点暂停"
            }
            return tracker.isUserSpeaking ? "正在听你说 · 实时跟随" : "等待开口 · 说话即走"
        } else {
            return tracker.scrollMode == .voiceFollow ? "点击开启 AI语速跟随" : "点击开启匀速滚动"
        }
    }

    // MARK: - 2. 核心平滑滚词区域（靠近镜头黄金视线锚点）

    private var scriptScrollArea: some View {
        ZStack(alignment: .leading) {
            // 左侧黄金视线指示槽
            VStack(spacing: 0) {
                Spacer().frame(height: max(20, effectiveHeight * 0.15))
                Capsule()
                    .fill(Color(red: 1.0, green: 0.86, blue: 0.35).opacity(0.85))
                    .frame(width: 3.5, height: CGFloat(appearance.fontSize * 1.25))
                Spacer()
            }
            .padding(.leading, 5)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: CGFloat(appearance.fontSize * 0.42)) {
                        Color.clear
                            .frame(height: 8)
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

                        Color.clear
                            .frame(height: max(110, effectiveHeight * 0.56))
                    }
                    .padding(.horizontal, 16)
                }
                .scaleEffect(x: appearance.isMirroredHorizontally ? -1 : 1, y: 1)
                .onChange(of: tracker.activeLineIndex) { newLineID in
                    withAnimation(.interpolatingSpring(stiffness: 155, damping: 24)) {
                        proxy.scrollTo(newLineID, anchor: UnitPoint(x: 0.5, y: 0.20))
                    }
                }
                .onChange(of: tracker.displayLines.count) { _ in
                    proxy.scrollTo(tracker.activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.20))
                }
            }
        }
    }

    private var liveHearingStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(tracker.isUserSpeaking ? Color(red: 0.24, green: 0.92, blue: 0.52) : .white.opacity(0.45))
            Text("实时听到：\(tracker.liveRecognizedSnippet)")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.62))
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .background(Color.white.opacity(0.05))
    }

    private func styledAttributedLine(for line: PrompterDisplayLine) -> AttributedString {
        let cursorChar = tracker.currentGlobalCharOffset
        let chars = Array(line.text)
        var result = AttributedString()

        for (offset, ch) in chars.enumerated() {
            let globalPos = line.globalCharStart + offset
            var piece = AttributedString(String(ch))

            if cursorChar <= 0 {
                piece.foregroundColor = .white.opacity(0.96)
            } else if globalPos < cursorChar - 1 {
                piece.foregroundColor = .white.opacity(0.36)
            } else if globalPos >= cursorChar - 1 && globalPos < cursorChar + 6 {
                piece.foregroundColor = Color(red: 1.0, green: 0.88, blue: 0.34)
            } else {
                piece.foregroundColor = .white.opacity(0.96)
            }
            result.append(piece)
        }
        return result
    }

    // MARK: - 3. 卡片内嵌快捷设置面板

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
            } else {
                Toggle("声控防卡顿兜底（开口必走）", isOn: $appearance.vadFallbackGlideEnabled)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.88))
                    .toggleStyle(SwitchToggleStyle(tint: Color(red: 0.28, green: 0.52, blue: 1.0)))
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

    // MARK: - 4. 底部五键工具栏

    private var bottomActionToolbar: some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showInlineSettings.toggle()
                }
            } label: {
                Image(systemName: showInlineSettings ? "gearshape.fill" : "gearshape")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(showInlineSettings ? Color(red: 0.62, green: 0.78, blue: 1.0) : .white.opacity(0.9))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.plain)

            Button {
                onOpenScriptEditor()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.plain)

            Button {
                appearance.fontSize = min(46, appearance.fontSize + 2)
            } label: {
                Text("A+")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.plain)

            Button {
                appearance.fontSize = max(18, appearance.fontSize - 2)
            } label: {
                Text("A-")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.plain)

            // 右下角无级缩放手柄（使用 .global 坐标系实时紧跟手指）
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(isResizingCard ? Color(red: 0.55, green: 0.78, blue: 1.0) : .white.opacity(0.92))
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
                .highPriorityGesture(cardResizeGesture)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
    }

    // MARK: - 全局坐标系 120Hz 实时跟手拖拽与缩放手势

    private func makeCardMoveGesture(minDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: minDistance, coordinateSpace: .global)
            .onChanged { value in
                isDraggingCard = true
                liveDragDelta = value.translation
            }
            .onEnded { value in
                committedOffset = clampedOffset(CGSize(
                    width: committedOffset.width + value.translation.width,
                    height: committedOffset.height + value.translation.height
                ))
                liveDragDelta = .zero
                isDraggingCard = false
            }
    }

    private var cardResizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                isResizingCard = true
                liveResizeDelta = value.translation
                tracker.updateCardMetrics(cardWidth: effectiveWidth, fontSize: CGFloat(appearance.fontSize))
            }
            .onEnded { value in
                let finalW = effectiveWidth
                let finalH = effectiveHeight
                committedWidth = finalW
                committedHeight = finalH
                liveResizeDelta = .zero
                isResizingCard = false
                tracker.updateCardMetrics(cardWidth: finalW, fontSize: CGFloat(appearance.fontSize))
            }
    }

    private func clampedOffset(_ raw: CGSize) -> CGSize {
        let maxX = max(0, (containerSize.width - effectiveWidth) * 0.5)
        let minY: CGFloat = -16
        let maxY = max(60, containerSize.height - effectiveHeight - 165)
        return CGSize(
            width: min(max(-maxX, raw.width), maxX),
            height: min(max(minY, raw.height), maxY)
        )
    }
}
