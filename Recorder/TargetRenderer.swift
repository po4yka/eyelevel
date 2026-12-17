import AppKit
import Metal
import QuartzCore

/// Only a drawable presentation confirms a change. GPU command completion cannot do this.
@MainActor
final class TargetRenderer {
    static let symbolPoints = 28.0
    let layer = CAMetalLayer()
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let kernel = try device.makeDefaultLibrary(bundle: Bundle(for: TargetRenderer.self))
                .makeFunction(name: "fixationSymbol")
        else { throw RecorderError.file("cannot create the target renderer") }
        self.queue = queue
        pipeline = try device.makeComputePipelineState(function: kernel)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.displaySyncEnabled = true
        layer.allowsNextDrawableTimeout = true
    }

    private var ready: (@MainActor @Sendable () -> Void)?
    private var seedTime = 0.0

    /// Seed the layer with a neutral surface. The first drawable of a new layer can be discarded.
    /// No target or timing interval depends on this surface.
    func prepare(view: NSView, ready: @escaping @MainActor @Sendable () -> Void) throws {
        try present(nil, size: view.bounds.size, inset: 0) { [self] _ in
            self.ready = ready
            seedTime = hostSeconds()
            view.displayLink(target: self, selector: #selector(refresh)).add(to: .main, forMode: .common)
        }
    }

    @objc private func refresh(_ link: CADisplayLink) {
        // Allow the window server to attach the layer before the first measured background.
        guard link.timestamp > seedTime + 3 * link.duration else { return }
        link.invalidate()
        let callback = ready
        ready = nil
        callback?()
    }

    func present(
        _ target: FixationTarget?, size: CGSize, inset: Double,
        completion: @escaping @MainActor @Sendable (Double) -> Void
    ) throws {
        guard size.width > 0, size.height > inset, let drawable = layer.nextDrawable(),
            let command = queue.makeCommandBuffer()
        else { throw RecorderError.file("no drawable for the target") }
        try encode(target, size: size, inset: inset, into: drawable.texture, command: command)
        drawable.addPresentedHandler { shown in
            let time = shown.presentedTime
            DispatchQueue.main.async { completion(time) }
        }
        command.present(drawable)
        command.commit()
    }

    func encode(
        _ target: FixationTarget?, size: CGSize, inset: Double, into texture: MTLTexture,
        command: MTLCommandBuffer
    ) throws {
        guard let encoder = command.makeComputeCommandEncoder() else { throw RecorderError.file("no target encoder") }
        let sx = Double(texture.width) / size.width
        let sy = Double(texture.height) / size.height
        let x = (target?.x ?? -1) * size.width
        let y = inset + (target?.y ?? 0) * (size.height - inset)
        let unit = Self.symbolPoints / 5
        var geometry = SIMD4<Float>(Float(x * sx), Float(y * sy), Float(unit * sx), Float(unit * sy))
        var direction: SIMD2<Float> =
            switch target?.orientation {
            case .up: SIMD2(0, -1)
            case .down: SIMD2(0, 1)
            case .left: SIMD2(-1, 0)
            case .right: SIMD2(1, 0)
            case nil: SIMD2(0, 0)
            }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&geometry, length: MemoryLayout.size(ofValue: geometry), index: 0)
        encoder.setBytes(&direction, length: MemoryLayout.size(ofValue: direction), index: 1)
        encoder.dispatchThreads(
            MTLSize(width: texture.width, height: texture.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }
}
