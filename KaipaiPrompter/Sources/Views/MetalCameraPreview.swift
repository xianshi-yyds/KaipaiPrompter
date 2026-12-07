import CoreImage
import Metal
import MetalKit
import SwiftUI
import UIKit

/// 基于 `MTKView` + `CIRenderDestination(isFlipped: true)` 的 60fps 零 CPU 拷贝实时美颜取景视图。
public struct MetalCameraPreview: UIViewRepresentable {
    @ObservedObject public var cameraManager: CameraRecorderManager
    public var onTapFocusPoint: ((CGPoint) -> Void)?

    public init(
        cameraManager: CameraRecorderManager,
        onTapFocusPoint: ((CGPoint) -> Void)? = nil
    ) {
        self.cameraManager = cameraManager
        self.onTapFocusPoint = onTapFocusPoint
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(cameraManager: cameraManager, onTapFocusPoint: onTapFocusPoint)
    }

    public func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: cameraManager.metalDevice)
        mtkView.framebufferOnly = false
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = false
        mtkView.backgroundColor = .black
        mtkView.contentMode = .scaleAspectFill
        mtkView.clipsToBounds = true
        mtkView.delegate = context.coordinator

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        mtkView.addGestureRecognizer(tap)

        context.coordinator.bind(to: mtkView)
        return mtkView
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.onTapFocusPoint = onTapFocusPoint
    }

    public final class Coordinator: NSObject, MTKViewDelegate {
        private let cameraManager: CameraRecorderManager
        var onTapFocusPoint: ((CGPoint) -> Void)?
        private weak var mtkView: MTKView?

        private let frameLock = NSLock()
        private var latestImage: CIImage?
        private var isDrawScheduled: Bool = false

        init(cameraManager: CameraRecorderManager, onTapFocusPoint: ((CGPoint) -> Void)?) {
            self.cameraManager = cameraManager
            self.onTapFocusPoint = onTapFocusPoint
            super.init()
        }

        func bind(to view: MTKView) {
            self.mtkView = view
            cameraManager.onPreviewImage = { [weak self] ciImage in
                guard let self = self else { return }
                self.frameLock.lock()
                self.latestImage = ciImage
                let shouldSchedule = !self.isDrawScheduled
                if shouldSchedule {
                    self.isDrawScheduled = true
                }
                self.frameLock.unlock()

                if shouldSchedule {
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        self.mtkView?.draw()
                    }
                }
            }
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view, view.bounds.width > 0, view.bounds.height > 0 else { return }
            let location = recognizer.location(in: view)
            let normalized = CGPoint(
                x: location.x / view.bounds.width,
                y: location.y / view.bounds.height
            )
            cameraManager.focusAndExpose(at: normalized)
            onTapFocusPoint?(location)
        }

        public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        public func draw(in view: MTKView) {
            frameLock.lock()
            let imageOpt = latestImage
            isDrawScheduled = false
            frameLock.unlock()

            guard let image = imageOpt,
                  let drawable = view.currentDrawable,
                  let commandQueue = cameraManager.metalCommandQueue else {
                return
            }

            let drawableWidth = view.drawableSize.width
            let drawableHeight = view.drawableSize.height
            guard drawableWidth > 1, drawableHeight > 1 else { return }

            let srcExtent = image.extent
            guard srcExtent.width > 1, srcExtent.height > 1 else { return }

            // Aspect-Fill 等比铺满整个屏幕并居中裁剪，不变形不拉伸
            let scaleX = drawableWidth / srcExtent.width
            let scaleY = drawableHeight / srcExtent.height
            let fillScale = max(scaleX, scaleY)

            let scaledWidth = srcExtent.width * fillScale
            let scaledHeight = srcExtent.height * fillScale
            let offsetX = (drawableWidth - scaledWidth) * 0.5 - (srcExtent.origin.x * fillScale)
            let offsetY = (drawableHeight - scaledHeight) * 0.5 - (srcExtent.origin.y * fillScale)

            let transformed = image
                .transformed(by: CGAffineTransform(scaleX: fillScale, y: fillScale))
                .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
                .cropped(to: CGRect(x: 0, y: 0, width: drawableWidth, height: drawableHeight))

            let destination = CIRenderDestination(
                width: Int(drawableWidth),
                height: Int(drawableHeight),
                pixelFormat: view.colorPixelFormat,
                commandBuffer: nil,
                mtlTextureProvider: {
                    drawable.texture
                }
            )
            // CoreImage 逻辑原点在左下，Metal 纹理原点在左上，开启 isFlipped 保持正立方向
            destination.isFlipped = true

            do {
                _ = try cameraManager.ciContext.startTask(toRender: transformed, to: destination)
            } catch {
                return
            }

            if let presentCmd = commandQueue.makeCommandBuffer() {
                presentCmd.present(drawable)
                presentCmd.commit()
            }
        }
    }
}
