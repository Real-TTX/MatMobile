import MatRemoteCore
import Metal
import QuartzCore
import UIKit

/// The picture of a session (docs/MATGATE.md › 6): the framebuffer of the backend drawn where the `ViewTransform` puts it (aspect fit, zoom, pan).
/// Metal: one `bgra8Unorm` texture per framebuffer generation, only the changed rectangles uploaded (`takeDirty` → `texture.replace` under
/// `withLockedPixels`), one quad, a shader that forces alpha to 1 (the fourth byte of BGRX is unused), linear below zoom 2, nearest from 2. Without a
/// Metal device, or with `MATGATE_RENDER=cg` (DEBUG), CoreGraphics: a CGImage of the framebuffer as the contents of a layer. The view itself only draws
/// when `draw` is called (the display link of `SessionCanvas`).
final class RenderView: UIView {
    private let metal: MetalRenderer?
    private let pictureLayer = CALayer()

    private weak var framebuffer: Framebuffer?
    private var generation: UInt64 = .max
    private var shownTransform: ViewTransform?
    private var needsFull = true

    /// How many times the picture was drawn (the DEBUG probe).
    private(set) var drawn = 0
    /// How many of them showed something new of the remote desktop (not only a zoom or a pan): the meter's pictures a second.
    private(set) var pictures = 0

    override init(frame: CGRect) {
        var useMetal = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["MATGATE_RENDER"] == "cg" { useMetal = false }
        #endif
        metal = useMetal ? MetalRenderer() : nil
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        if let metal {
            layer.addSublayer(metal.layer)
        } else {
            pictureLayer.contentsGravity = .resize
            pictureLayer.backgroundColor = UIColor.black.cgColor
            layer.addSublayer(pictureLayer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var usesMetal: Bool { metal != nil }

    /// The size of the picture shown (the old one stays while a reconnect has none yet).
    var pictureSize: PixelSize { framebuffer?.size ?? .zero }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let metal {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metal.layer.frame = bounds
            metal.layer.contentsScale = window?.screen.scale ?? UIScreen.main.scale
            metal.layer.drawableSize = CGSize(width: bounds.width * metal.layer.contentsScale, height: bounds.height * metal.layer.contentsScale)
            CATransaction.commit()
            needsDraw = true
        }
    }

    private var needsDraw = true

    /// Shows this framebuffer (a new backend after a reconnect: the old picture stays until the new one has a size).
    func show(_ framebuffer: Framebuffer?) {
        guard let framebuffer, framebuffer !== self.framebuffer else { return }
        if framebuffer.size.isEmpty && self.framebuffer != nil { return }
        self.framebuffer = framebuffer
        generation = .max
        needsFull = true
    }

    /// Everything again (a view that was hidden, a texture dropped on a memory warning).
    func invalidate() {
        needsFull = true
        needsDraw = true
    }

    /// Drops the texture (a memory warning while hidden); `invalidate` uploads it again.
    func dropTexture() {
        metal?.dropTexture()
        generation = .max
        needsFull = true
    }

    /// One display frame: uploads what changed and draws when anything did (the picture or the transform).
    func draw(_ transform: ViewTransform) {
        guard let framebuffer else { return }
        var changed = transform != shownTransform || needsDraw
        shownTransform = transform
        needsDraw = false

        let size = framebuffer.size
        if size.isEmpty { return }
        let currentGeneration = framebuffer.generation
        if currentGeneration != generation {
            generation = currentGeneration
            needsFull = true
        }
        var dirty = framebuffer.takeDirty()
        if needsFull {
            needsFull = false
            dirty = [PixelRect(x: 0, y: 0, width: size.width, height: size.height)]
        }
        if !dirty.isEmpty { changed = true }
        guard changed else { return }

        if let metal {
            if !metal.upload(framebuffer, rects: dirty) {
                needsFull = true
            }
            if !metal.draw(picture: transform.picture, in: bounds.size, nearest: transform.zoom >= 2) {
                // no drawable this frame (the layer had none free, no size yet): the next frame draws again, the upload stays done
                needsDraw = true
                return
            }
        } else {
            if !dirty.isEmpty, let image = Self.image(of: framebuffer) {
                pictureLayer.contents = image
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let picture = transform.picture
            pictureLayer.frame = CGRect(x: picture.x, y: picture.y, width: picture.width, height: picture.height)
            pictureLayer.magnificationFilter = transform.zoom >= 2 ? .nearest : .linear
            CATransaction.commit()
        }
        drawn += 1
        if !dirty.isEmpty { pictures += 1 }
    }

    /// The framebuffer as a CGImage (BGRX → 32 bits little-endian, alpha skipped).
    static func image(of framebuffer: Framebuffer) -> CGImage? {
        framebuffer.withLockedPixels { pixels, stride, size -> CGImage? in
            guard let pixels, !size.isEmpty else { return nil }
            let data = Data(bytes: pixels, count: stride * size.height)
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            return CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true,
                           intent: .defaultIntent)
        }
    }
}

/// Metal: a quad over the picture's rectangle, the texture of the framebuffer, alpha forced to 1.
final class MetalRenderer {
    let layer = CAMetalLayer()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let linear: MTLSamplerState
    private let nearest: MTLSamplerState
    private var texture: MTLTexture?

    // compiled when the renderer is made: no .metal file, so no Metal toolchain is needed to build the app
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Vertex { float2 position; float2 texture; };
    struct Shaded { float4 position [[position]]; float2 texture; };

    vertex Shaded matgate_vertex(uint index [[vertex_id]], constant Vertex *vertices [[buffer(0)]]) {
        Shaded out;
        out.position = float4(vertices[index].position, 0.0, 1.0);
        out.texture = vertices[index].texture;
        return out;
    }

    fragment float4 matgate_fragment(Shaded in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler sampling [[sampler(0)]]) {
        // BGRX: the fourth byte means nothing – always opaque
        return float4(picture.sample(sampling, in.texture).rgb, 1.0);
    }
    """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "matgate_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "matgate_fragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            return nil
        }

        func sampler(_ filter: MTLSamplerMinMagFilter) -> MTLSamplerState? {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = .linear
            descriptor.magFilter = filter
            descriptor.sAddressMode = .clampToEdge
            descriptor.tAddressMode = .clampToEdge
            return device.makeSamplerState(descriptor: descriptor)
        }
        guard let linear = sampler(.linear), let nearest = sampler(.nearest) else { return nil }
        self.device = device
        self.queue = queue
        self.linear = linear
        self.nearest = nearest
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.backgroundColor = UIColor.black.cgColor
    }

    func dropTexture() {
        texture = nil
    }

    /// Copies the changed rectangles into the texture (a new one for a new size); false when the size changed meanwhile (all again next time).
    func upload(_ framebuffer: Framebuffer, rects: [PixelRect]) -> Bool {
        framebuffer.withLockedPixels { pixels, stride, size -> Bool in
            guard let pixels, !size.isEmpty else { return false }
            var full = false
            if texture == nil || texture!.width != size.width || texture!.height != size.height {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size.width, height: size.height,
                                                                          mipmapped: false)
                descriptor.usage = .shaderRead
                descriptor.storageMode = .shared
                texture = device.makeTexture(descriptor: descriptor)
                full = true
            }
            guard let texture else { return false }
            let regions = full ? [PixelRect(x: 0, y: 0, width: size.width, height: size.height)] : rects
            for rect in regions {
                let r = rect.clamped(to: size)
                if r.isEmpty { continue }
                texture.replace(region: MTLRegionMake2D(r.x, r.y, r.width, r.height), mipmapLevel: 0,
                                withBytes: pixels + r.y * stride + r.x * 4, bytesPerRow: stride)
            }
            return true
        }
    }

    /// Draws the quad; false when there was nothing to draw into.
    @discardableResult
    func draw(picture: ViewRect, in size: CGSize, nearest useNearest: Bool) -> Bool {
        guard size.width > 0, size.height > 0, let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        if let texture {
            // the picture's rectangle in points → clip space (y up)
            let w = Float(size.width), h = Float(size.height)
            let x0 = Float(picture.x) / w * 2 - 1, x1 = Float(picture.maxX) / w * 2 - 1
            let y0 = 1 - Float(picture.y) / h * 2, y1 = 1 - Float(picture.maxY) / h * 2
            let vertices: [Float] = [
                x0, y0, 0, 0,
                x1, y0, 1, 0,
                x0, y1, 0, 1,
                x1, y1, 1, 1,
            ]
            encoder.setRenderPipelineState(pipeline)
            vertices.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(useNearest ? nearest : linear, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        return true
    }
}
