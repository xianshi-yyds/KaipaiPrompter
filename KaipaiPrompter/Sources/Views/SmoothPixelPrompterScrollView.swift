import QuartzCore
import SwiftUI
import UIKit

/// 120Hz ProMotion `CADisplayLink` 逐像素平滑动量滚屏引擎：
/// - 彻底告别 SwiftUI `ScrollViewReader` 按行跳动的阶梯感；
/// - 实时查询当前朗读字符的精确像素坐标 (`caretRect`) 并叠加行内横向进度插值，文字像流水般连续顺滑上漂；
/// - 支持手指随时上下自由拖动不抢控制权，以及点击任意一个字瞬间跳到该处起读。
public struct SmoothPixelPrompterScrollView: UIViewRepresentable {
    public var text: String
    public var cursorCharOffset: Int
    public var fontSize: CGFloat
    public var isMirrored: Bool
    public var isTrackingActive: Bool
    public var onVisibleCharRangeChanged: ((Int, Int) -> Void)?
    public var onTapCharOffset: (Int) -> Void

    public init(
        text: String,
        cursorCharOffset: Int,
        fontSize: CGFloat,
        isMirrored: Bool,
        isTrackingActive: Bool,
        onVisibleCharRangeChanged: ((Int, Int) -> Void)? = nil,
        onTapCharOffset: @escaping (Int) -> Void
    ) {
        self.text = text
        self.cursorCharOffset = cursorCharOffset
        self.fontSize = fontSize
        self.isMirrored = isMirrored
        self.isTrackingActive = isTrackingActive
        self.onVisibleCharRangeChanged = onVisibleCharRangeChanged
        self.onTapCharOffset = onTapCharOffset
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onTapCharOffset: onTapCharOffset, onVisibleCharRangeChanged: onVisibleCharRangeChanged)
    }

    public func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        textView.backgroundColor = .clear
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 160, right: 16)
        textView.delegate = context.coordinator

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        textView.addGestureRecognizer(tap)

        context.coordinator.attach(to: textView)
        return textView
    }

    public func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onTapCharOffset = onTapCharOffset
        context.coordinator.onVisibleCharRangeChanged = onVisibleCharRangeChanged
        context.coordinator.update(
            textView: uiView,
            text: text,
            cursorCharOffset: cursorCharOffset,
            fontSize: fontSize,
            isMirrored: isMirrored,
            isTrackingActive: isTrackingActive
        )
    }

    public static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.stopDisplayLink()
    }

    // MARK: - 120Hz 物理动量滚屏控制器

    public final class Coordinator: NSObject, UITextViewDelegate {
        var onTapCharOffset: (Int) -> Void
        var onVisibleCharRangeChanged: ((Int, Int) -> Void)?
        private weak var textView: UITextView?
        private var displayLink: CADisplayLink?

        private var lastRenderedText: String = ""
        private var lastRenderedCursor: Int = -1
        private var lastRenderedFontSize: CGFloat = -1
        private var lastTimestamp: CFTimeInterval = 0
        private var lastReportedVisibleRange: (Int, Int) = (-1, -1)

        private var targetOffsetY: CGFloat = 0
        private var isTrackingActive: Bool = false
        private var isUserDragging: Bool = false
        private var userDragCooldownUntil: CFTimeInterval = 0

        init(
            onTapCharOffset: @escaping (Int) -> Void,
            onVisibleCharRangeChanged: ((Int, Int) -> Void)? = nil
        ) {
            self.onTapCharOffset = onTapCharOffset
            self.onVisibleCharRangeChanged = onVisibleCharRangeChanged
            super.init()
        }

        deinit {
            stopDisplayLink()
        }

        func attach(to view: UITextView) {
            self.textView = view
            startDisplayLink()
        }

        private func startDisplayLink() {
            stopDisplayLink()
            let link = CADisplayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            }
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTimestamp = CACurrentMediaTime()
        }

        func stopDisplayLink() {
            displayLink?.invalidate()
            displayLink = nil
        }

        func update(
            textView: UITextView,
            text: String,
            cursorCharOffset: Int,
            fontSize: CGFloat,
            isMirrored: Bool,
            isTrackingActive: Bool
        ) {
            self.isTrackingActive = isTrackingActive

            // 动态保持底部留白，使文稿最后一行也能平滑滚到顶部黄金视线位
            let desiredBottomInset = max(140, textView.bounds.height * 0.62)
            if abs(textView.textContainerInset.bottom - desiredBottomInset) > 8 {
                textView.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: desiredBottomInset, right: 16)
            }

            let targetTransform: CGAffineTransform = isMirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity
            if textView.transform != targetTransform {
                textView.transform = targetTransform
            }

            let needsAttrRebuild = (text != lastRenderedText)
                || (cursorCharOffset != lastRenderedCursor)
                || (abs(fontSize - lastRenderedFontSize) > 0.25)

            if needsAttrRebuild {
                let textChanged = (text != lastRenderedText)
                let savedOffset = textView.contentOffset

                textView.attributedText = buildAttributedText(
                    text: text,
                    cursorCharOffset: cursorCharOffset,
                    fontSize: fontSize
                )

                // 恢复 offset，避免 attributedText 替换瞬间闪烁回顶部
                if !textChanged {
                    textView.contentOffset = savedOffset
                } else {
                    textView.contentOffset = .zero
                    targetOffsetY = 0
                }

                lastRenderedText = text
                lastRenderedCursor = cursorCharOffset
                lastRenderedFontSize = fontSize

                // 剪映 PromptPanelViewModel 核心体验：视觉超前 3 字预滚（Math.min(iB + 3, len - 1)），保持眼睛预判感
                if cursorCharOffset == 0 {
                    targetOffsetY = 0
                } else {
                    let lookaheadOffset = min(text.count, cursorCharOffset + 3)
                    targetOffsetY = computeTargetScrollY(in: textView, text: text, charOffset: lookaheadOffset)
                }
                reportVisibleRangeIfNeeded(in: textView)
            }
        }

        private func reportVisibleRangeIfNeeded(in tv: UITextView) {
            guard !lastRenderedText.isEmpty, tv.bounds.height > 20, let cb = onVisibleCharRangeChanged else { return }
            let topPt = CGPoint(x: 16, y: max(0, tv.contentOffset.y + 8))
            let botPt = CGPoint(x: max(16, tv.bounds.width - 16), y: max(0, tv.contentOffset.y + tv.bounds.height - 8))
            guard let topPos = tv.closestPosition(to: topPt),
                  let botPos = tv.closestPosition(to: botPt) else { return }
            let startU16 = max(0, min(lastRenderedText.utf16.count, tv.offset(from: tv.beginningOfDocument, to: topPos)))
            let endU16 = max(startU16, min(lastRenderedText.utf16.count, tv.offset(from: tv.beginningOfDocument, to: botPos)))
            let sIdx = lastRenderedText.utf16.index(lastRenderedText.utf16.startIndex, offsetBy: startU16)
            let eIdx = lastRenderedText.utf16.index(lastRenderedText.utf16.startIndex, offsetBy: endU16)
            guard let cStart = String.Index(sIdx, within: lastRenderedText),
                  let cEnd = String.Index(eIdx, within: lastRenderedText) else { return }
            let startChar = lastRenderedText.distance(from: lastRenderedText.startIndex, to: cStart)
            let endChar = lastRenderedText.distance(from: lastRenderedText.startIndex, to: cEnd)
            if abs(startChar - lastReportedVisibleRange.0) >= 2 || abs(endChar - lastReportedVisibleRange.1) >= 2 {
                lastReportedVisibleRange = (startChar, endChar)
                cb(startChar, endChar)
            }
        }

        private func buildAttributedText(text: String, cursorCharOffset: Int, fontSize: CGFloat) -> NSAttributedString {
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = fontSize * 0.36
            paragraphStyle.paragraphSpacing = fontSize * 0.28
            paragraphStyle.lineBreakMode = .byWordWrapping

            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.58)
            shadow.shadowBlurRadius = 3.0
            shadow.shadowOffset = CGSize(width: 0, height: 1)

            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.96),
                .paragraphStyle: paragraphStyle,
                .shadow: shadow
            ]

            let attr = NSMutableAttributedString(string: text, attributes: baseAttrs)
            let nsLen = attr.length
            guard nsLen > 0, cursorCharOffset > 0 else {
                return attr
            }

            let safeCharIdx = min(cursorCharOffset, text.count)
            let swiftIndex = text.index(text.startIndex, offsetBy: safeCharIdx)
            let utf16Cursor = text.utf16.distance(from: text.startIndex, to: swiftIndex)

            // 1. 已读过：柔和变暗，视线自然聚焦下文
            let readEnd = max(0, min(nsLen, utf16Cursor - 1))
            if readEnd > 0 {
                attr.addAttribute(
                    .foregroundColor,
                    value: UIColor.white.withAlphaComponent(0.36),
                    range: NSRange(location: 0, length: readEnd)
                )
            }

            // 2. 当前朗读焦点词组：暖金色醒目高亮
            let highlightStart = readEnd
            let highlightEnd = min(nsLen, utf16Cursor + 6)
            if highlightEnd > highlightStart {
                attr.addAttribute(
                    .foregroundColor,
                    value: UIColor(red: 1.0, green: 0.88, blue: 0.34, alpha: 1.0),
                    range: NSRange(location: highlightStart, length: highlightEnd - highlightStart)
                )
            }

            return attr
        }

        /// 通过 `UITextView.caretRect(for:)` 获取字符精确像素坐标，并叠加行内横向进度实现逐字连续微滑
        private func computeTargetScrollY(in textView: UITextView, text: String, charOffset: Int) -> CGFloat {
            guard !text.isEmpty, textView.bounds.height > 20 else { return 0 }
            textView.layoutIfNeeded()

            let safeCharIdx = max(0, min(charOffset, text.count))
            let swiftIndex = text.index(text.startIndex, offsetBy: safeCharIdx)
            let utf16Offset = min(
                (textView.text as NSString).length,
                text.utf16.distance(from: text.startIndex, to: swiftIndex)
            )

            guard let textPos = textView.position(from: textView.beginningOfDocument, offset: utf16Offset) else {
                return targetOffsetY
            }

            let caret = textView.caretRect(for: textPos)
            guard caret.minY.isFinite && caret.height.isFinite else {
                return targetOffsetY
            }

            // 行内横向阅读进度 (0.0 -> 1.0)，让文字在同一行从左读到右的过程中也匀速微微上漂！
            let usableW = max(1.0, textView.bounds.width - 32.0)
            let lineProgress = min(1.0, max(0.0, (caret.minX - 16.0) / usableW))
            let continuousY = caret.minY + lineProgress * caret.height * 0.82

            // 将当前焦点锁在悬浮卡片上方 20% 处（最贴近前置镜头黄金视线位）
            let eyeLineAnchorY = textView.bounds.height * 0.20
            let maxScrollY = max(0, textView.contentSize.height - textView.bounds.height)
            return min(max(0, continuousY - eyeLineAnchorY), maxScrollY)
        }

        @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
            guard let tv = textView else { return }
            let now = link.timestamp
            let dt = min(0.05, max(0.001, now - lastTimestamp))
            lastTimestamp = now

            // 用户手动拖拽期间或刚松手 0.7 秒内，完全不抢控制权
            if isUserDragging || now < userDragCooldownUntil {
                return
            }

            let currentY = tv.contentOffset.y
            let maxScrollY = max(0, tv.contentSize.height - tv.bounds.height)
            let clampedTarget = min(max(0, targetOffsetY), maxScrollY)
            let delta = clampedTarget - currentY

            if abs(delta) < 0.25 {
                return
            }

            // 临界阻尼指数平滑：近距离温柔跟嘴，跨句大跳时限速丝滑滑过不闪瞎眼
            let responsiveness: CGFloat = isTrackingActive ? 6.8 : 9.5
            let alpha = 1.0 - exp(-CGFloat(dt) * responsiveness)
            let step = delta * alpha
            let maxStepPerFrame = CGFloat(dt) * 920.0
            let clampedStep = min(max(-maxStepPerFrame, step), maxStepPerFrame)

            tv.contentOffset = CGPoint(x: 0, y: currentY + clampedStep)
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let tv = textView, !lastRenderedText.isEmpty else { return }
            let point = recognizer.location(in: tv)
            guard let closestPos = tv.closestPosition(to: point) else { return }
            let utf16Offset = tv.offset(from: tv.beginningOfDocument, to: closestPos)
            let clampedUTF16 = max(0, min(lastRenderedText.utf16.count, utf16Offset))

            let utf16Idx = lastRenderedText.utf16.index(lastRenderedText.utf16.startIndex, offsetBy: clampedUTF16)
            if let charIdx = String.Index(utf16Idx, within: lastRenderedText) {
                let charOffset = lastRenderedText.distance(from: lastRenderedText.startIndex, to: charIdx)
                userDragCooldownUntil = 0
                onTapCharOffset(charOffset)
            }
        }

        public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            isUserDragging = true
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                isUserDragging = false
                // 对应剪映 ScrollTextView.java: 松手延迟 400ms 自动恢复跟读滚动
                userDragCooldownUntil = CACurrentMediaTime() + 0.40
                if let tv = textView { reportVisibleRangeIfNeeded(in: tv) }
            }
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            isUserDragging = false
            userDragCooldownUntil = CACurrentMediaTime() + 0.40
            if let tv = textView { reportVisibleRangeIfNeeded(in: tv) }
        }
    }
}
