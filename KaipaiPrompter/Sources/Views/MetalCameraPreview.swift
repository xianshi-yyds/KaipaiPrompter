import Metal
import MetalKit
import SwiftUI
import UIKit
import simd

private struct PreviewScaleUniforms {
    var uvScale: SIMD2<Float>
    var uvOffset: SIMD2<Float>
}

/// 纯原生 Metal Render Pipeline 全屏零拷贝预览视图（0.1ms 渲染耗时，直接绘制 `RenderedBeautyFrame.texture`）。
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
        mtkView.framebufferOnly = true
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
        private var renderPipelineState: MTLRenderPipelineState?

        private let frameLock = NSLock()
        private var latestFrame: RenderedBeautyFrame?
        private var isDrawScheduled: Bool = false

        init(cameraManager: CameraRecorderManager, onTapFocusPoint: ((CGPoint) -> Void)?) {
            self.cameraManager = cameraManager
            self.onTapFocusPoint = onTapFocusPoint
            super.init()
            setupRenderPipeline()
        }

        private func setupRenderPipeline() {
            guard let device = cameraManager.metalDevice,
                  let library = device.makeDefaultLibrary(),
                  let vFn = library.makeFunction(name: "previewVertexShader"),
                  let fFn = library.makeFunction(name: "previewFragmentShader") else {
                return
            }

            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vFn
            desc.fragmentFunction = fFn
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            renderPipelineState = try? device.makeRenderPipelineState(descriptor: desc)
        }

        func bind(to view: MTKView) {
            self.mtkView = view
            cameraManager.onPreviewFrame = { [weak self] frame in
                guard let self = self else { return }
                self.frameLock.lock()
                self.latestFrame = frame
                let shouldSchedule = !self.isDrawScheduled
                if shouldSchedule {
                    self.isDrawScheduled = true
                }
                self.frameLock.unlock()

                if shouldSchedule {
                    DispatchQueue.main.async { [weak self] in
                        self?.mtkView?.draw()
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
            let frameOpt = latestFrame
            isDrawScheduled = false
            frameLock.unlock()

            guard let frame = frameOpt,
                  let pipeline = renderPipelineState,
                  let commandQueue = cameraManager.metalCommandQueue,
                  let drawable = view.currentDrawable,
                  let passDesc = view.currentRenderPassDescriptor else {
                return
            }

            let viewW = Float(view.drawableSize.width)
            let viewH = Float(view.drawableSize.height)
            let texW = Float(frame.texture.width)
            let texH = Float(frame.texture.height)
            guard viewW > 1, viewH > 1, texW > 1, texH > 1 else { return }

            // 计算等比居中 Aspect-Fill UV 裁剪比例，铺满全屏不变形
            let viewAspect = viewW / viewH
            let texAspect = texW / texH
            let uvScale: SIMD2<Float>
            if viewAspect > texAspect {
                // 屏幕更宽：上下裁剪纹理
                uvScale = SIMD2<Float>(1.0, texAspect / viewAspect)
            } else {
                // 屏幕更窄（如全面屏 iPhone 19.5:9 显示 16:9 相机）：左右居中裁剪纹理
                uvScale = SIMD2<Float>(viewAspect / texAspect, 1.0)
            }
            let uvOffset = (SIMD2<Float>(1.0, 1.0) - uvScale) * 0.5
            var uniforms = PreviewScaleUniforms(uvScale: uvScale, uvOffset: uvOffset)

            guard let commandBuffer = commandQueue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDesc) else {
                return
            }

            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PreviewScaleUniforms>.stride, index: 0)
            encoder.setFragmentTexture(frame.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()

            // 保持 frame 生命周期至本次屏幕绘制完成
            commandBuffer.addCompletedHandler { _ in
                _ = frame
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
