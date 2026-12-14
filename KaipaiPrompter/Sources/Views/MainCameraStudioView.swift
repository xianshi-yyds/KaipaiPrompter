import SwiftUI
import UIKit

/// 开拍同款主拍摄工作台：
/// - 底层：60fps 实时 GPU 自然美颜相机预览（纯净画面，悬浮层绝不录进最终视频）
/// - 上层：默认贴近顶部前置镜头正下方的半透明可拖拽/可缩放 AI 语速跟随提词卡片
/// - 右侧：0.5x（广角显脸小）/ 1x 视角快切球
/// - 底部：提词器、美颜、滤镜、调节、台词库五宫格 + 标志性蓝/红录像快门
public struct MainCameraStudioView: View {
    @StateObject private var cameraManager = CameraRecorderManager()
    @StateObject private var voiceTracker = VoicePrompterTracker()
    @StateObject private var scriptStore = ScriptStore()

    @State private var isPrompterVisible: Bool = true
    @State private var prompterAppearance = PrompterAppearance()

    @State private var isDrawerPresented: Bool = false
    @State private var activeDrawerTab: StudioDrawerTab = .beauty
    @State private var isScriptSheetPresented: Bool = false

    @State private var focusIndicatorPoint: CGPoint? = nil

    public init() {}

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                // 1. 全屏实时美颜相机画面
                MetalCameraPreview(cameraManager: cameraManager) { tapPoint in
                    showFocusReticle(at: tapPoint)
                }
                .ignoresSafeArea()

                // 2. 可选构图九宫格辅助线
                if cameraManager.isGridVisible {
                    compositionGridOverlay
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                // 3. 可选暗光屏幕柔光补光环（夜间自拍提亮面部眼神光）
                if cameraManager.isScreenFillLightOn {
                    screenFillLightOverlay
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                // 4. 点击对焦动画框
                if let pt = focusIndicatorPoint {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.yellow, lineWidth: 1.8)
                        .frame(width: 68, height: 68)
                        .position(pt)
                        .allowsHitTesting(false)
                        .transition(.scale.combined(with: .opacity))
                }

                // 5. 主 UI 层（顶部相机栏 + 镜头下方悬浮提词窗 + 右侧变焦球 + 底部工具与录制栏）
                VStack(spacing: 0) {
                    topCameraControlBar
                        .padding(.top, 4)

                    // 悬浮提词卡片默认锚定在顶部栏正下方（最靠近灵动岛/前置镜头）
                    if isPrompterVisible {
                        FloatingPrompterCardView(
                            tracker: voiceTracker,
                            appearance: $prompterAppearance,
                            isVisible: $isPrompterVisible,
                            containerSize: geo.size,
                            onOpenScriptEditor: {
                                isScriptSheetPresented = true
                            }
                        )
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }

                    Spacer(minLength: 0)

                    // 右侧 0.5x / 1x 广角变焦切换球
                    HStack {
                        Spacer()
                        Button {
                            cameraManager.toggleZoomPreset()
                        } label: {
                            Text(cameraManager.zoomDisplayLabel)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(
                                    Circle()
                                        .fill(Color.black.opacity(0.45))
                                        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                                )
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                    }

                    // 吐司提示条
                    if let toast = cameraManager.statusToastMessage {
                        Text(toast)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.72)))
                            .padding(.bottom, 10)
                            .transition(.opacity)
                    }

                    // 底部美颜抽屉或常规五键拍摄栏
                    if isDrawerPresented {
                        BeautyFilterDrawerView(
                            cameraManager: cameraManager,
                            activeTab: $activeDrawerTab,
                            onDismiss: {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    isDrawerPresented = false
                                }
                            }
                        )
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        bottomFeatureAndShutterArea
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            // 将相机采集到的同一路音频流绑定到语音跟随追踪器
            let trackerRef = voiceTracker
            cameraManager.onAudioSampleBuffer = { sampleBuffer in
                trackerRef.appendAudioSampleBuffer(sampleBuffer)
            }
            voiceTracker.loadScript(scriptStore.currentScript.content, resetCursor: true)
            cameraManager.prepareAndStart()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            voiceTracker.pause()
            cameraManager.stopSession()
        }
        .sheet(isPresented: $isScriptSheetPresented) {
            ScriptLibrarySheetView(scriptStore: scriptStore) { selectedScript in
                voiceTracker.loadScript(selectedScript.content, resetCursor: true)
                isPrompterVisible = true
            }
        }
        .alert("权限提示", isPresented: Binding(
            get: { cameraManager.permissionAlertMessage != nil },
            set: { if !$0 { cameraManager.permissionAlertMessage = nil } }
        )) {
            Button("去系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                cameraManager.permissionAlertMessage = nil
            }
            Button("知道了", role: .cancel) {
                cameraManager.permissionAlertMessage = nil
            }
        } message: {
            Text(cameraManager.permissionAlertMessage ?? "")
        }
    }

    // MARK: - 顶部相机状态与分辨率控制栏（1:1 还原截图顶部布局）

    private var topCameraControlBar: some View {
        HStack(spacing: 16) {
            // 左上角：文稿库快捷入口
            Button {
                isScriptSheetPresented = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 15, weight: .semibold))
                    Text("换稿")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.38)))
            }
            .buttonStyle(.plain)

            Spacer()

            // 录制中显示鲜红实时计时胶囊
            if cameraManager.isRecording {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                    Text(formattedDuration(cameraManager.recordingDurationSeconds))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.red.opacity(0.28)))
            }

            Spacer()

            // 构图线开关
            Button {
                cameraManager.isGridVisible.toggle()
            } label: {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(cameraManager.isGridVisible ? .yellow : .white)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)

            // 1080P / 4K 分辨率框（与截图一致的圆角框标签）
            Button {
                cameraManager.toggleResolution()
            } label: {
                Text(cameraManager.resolutionPreset.rawValue)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.88), lineWidth: 1.3)
                    )
            }
            .buttonStyle(.plain)

            // 前后置摄像头翻转
            Button {
                cameraManager.flipCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    // MARK: - 底部五项功能栏 + 标志性蓝色录像快门（1:1 还原截图底部设计）

    private var bottomFeatureAndShutterArea: some View {
        VStack(spacing: 18) {
            // 五宫格功能图标：提词器 | 美颜 | 滤镜 | 调节 | 台词库
            HStack(spacing: 0) {
                bottomFeatureButton(
                    icon: "text.below.photo",
                    title: "提词器",
                    isActive: isPrompterVisible
                ) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        isPrompterVisible.toggle()
                    }
                }

                bottomFeatureButton(
                    icon: "wand.and.stars",
                    title: "美颜",
                    isActive: cameraManager.beautyParams.isEnabled && cameraManager.beautyParams.skinSmoothing > 0.01
                ) {
                    activeDrawerTab = .beauty
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isDrawerPresented = true
                    }
                }

                bottomFeatureButton(
                    icon: "camera.filters",
                    title: "滤镜",
                    isActive: cameraManager.beautyParams.isEnabled && (cameraManager.beautyParams.skinWhitening > 0.01 || abs(cameraManager.beautyParams.skinColdWarm) > 0.01)
                ) {
                    activeDrawerTab = .filter
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isDrawerPresented = true
                    }
                }

                bottomFeatureButton(
                    icon: "slider.horizontal.3",
                    title: "调节",
                    isActive: cameraManager.isScreenFillLightOn || abs(cameraManager.exposureBias) > 0.05
                ) {
                    activeDrawerTab = .adjust
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isDrawerPresented = true
                    }
                }

                bottomFeatureButton(
                    icon: "doc.richtext",
                    title: "台词稿",
                    isActive: false
                ) {
                    isScriptSheetPresented = true
                }
            }
            .padding(.horizontal, 10)

            // 快门行：左侧最新成片缩略图 | 中央蓝/红录制大圆钮 | 右侧单独试读/跟读开关
            HStack {
                // 左下角：最近保存成片缩略图（点击跳转系统相册查看）
                Button {
                    if let photosURL = URL(string: "photos-redirect://") {
                        UIApplication.shared.open(photosURL)
                    }
                } label: {
                    if let thumb = cameraManager.lastSavedThumbnail {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 46, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.8), lineWidth: 1.5)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 18))
                                    .foregroundColor(.white.opacity(0.75))
                            )
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 72)

                Spacer()

                // 中央开拍标志性蓝色录像快门（点击开拍同时自动激活 AI 语速跟随！）
                Button {
                    handleRecordShutterTapped()
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(Color.white, lineWidth: 4)
                            .frame(width: 76, height: 76)

                        if cameraManager.isRecording {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(red: 0.96, green: 0.22, blue: 0.26))
                                .frame(width: 30, height: 30)
                        } else {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.23, green: 0.36, blue: 0.98),
                                            Color(red: 0.18, green: 0.28, blue: 0.92)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 62, height: 62)

                            Image(systemName: "video.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(.white)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                // 右下角：无需录像也可单独排练开启/暂停语速跟读
                Button {
                    if !isPrompterVisible {
                        isPrompterVisible = true
                    }
                    voiceTracker.toggleActive()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: voiceTracker.isTrackingActive ? "waveform.circle.fill" : "mic.circle")
                            .font(.system(size: 26))
                            .foregroundColor(
                                voiceTracker.isTrackingActive
                                    ? Color(red: 0.20, green: 0.92, blue: 0.50)
                                    : .white.opacity(0.88)
                            )
                        Text(voiceTracker.isTrackingActive ? "跟读中" : "试读")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 72)
            }
            .padding(.horizontal, 24)

            // 底部模式标识（视频 · 美颜提词一体）
            VStack(spacing: 4) {
                Text("视频")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                Circle()
                    .fill(Color.white)
                    .frame(width: 4, height: 4)
            }
            .padding(.bottom, 6)
        }
        .padding(.top, 12)
        .background(
            LinearGradient(
                colors: [
                    Color.black.opacity(0.0),
                    Color.black.opacity(0.55),
                    Color.black.opacity(0.82)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func bottomFeatureButton(
        icon: String,
        title: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.4), radius: 3, x: 0, y: 1)

                    if isActive {
                        Circle()
                            .fill(Color(red: 0.30, green: 0.56, blue: 1.0))
                            .frame(width: 6, height: 6)
                            .offset(x: 4, y: -2)
                    }
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 辅助图层与事件

    private func handleRecordShutterTapped() {
        if cameraManager.isRecording {
            cameraManager.stopRecording()
            voiceTracker.pause()
        } else {
            cameraManager.startRecording()
            // 开始录像时，若悬浮提词框处于显示状态且尚未启动滚动，自动帮用户开启 AI 语速跟随！
            if isPrompterVisible && !voiceTracker.isTrackingActive {
                voiceTracker.start()
            }
        }
    }

    private func showFocusReticle(at point: CGPoint) {
        withAnimation(.easeOut(duration: 0.15)) {
            focusIndicatorPoint = point
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            withAnimation(.easeIn(duration: 0.2)) {
                focusIndicatorPoint = nil
            }
        }
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private var compositionGridOverlay: some View {
        GeometryReader { g in
            Path { path in
                let w = g.size.width
                let h = g.size.height
                path.move(to: CGPoint(x: w / 3, y: 0))
                path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: 2 * w / 3, y: 0))
                path.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3))
                path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: 2 * h / 3))
                path.addLine(to: CGPoint(x: w, y: 2 * h / 3))
            }
            .stroke(Color.white.opacity(0.26), lineWidth: 0.7)
        }
    }

    private var screenFillLightOverlay: some View {
        RoundedRectangle(cornerRadius: 44, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color(red: 1.0, green: 0.96, blue: 0.90).opacity(0.88),
                        Color(red: 1.0, green: 0.92, blue: 0.85).opacity(0.75)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 26
            )
            .blur(radius: 8)
    }
}
