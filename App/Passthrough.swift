import ARKit
import MetalKit

// Passthrough "na gambiarra": a imagem da camera do celular vai por tras (ou no
// lugar) da imagem do jogo. E uma camera so, entao os dois olhos veem igual.
enum Passthrough {
    private(set) static var image: CVPixelBuffer?
    private static var intrinsics = SIMD4<Float>(0.75, 1, 0.5, 0.5)   // fx/w, fy/h, cx/w, cy/h
    static var toggled = false        // dois dedos na tela ou as duas palmas
    static var edge: Float = 0        // 0..1: chegando no limite da area de jogo
    static var peek: Float { toggled ? 1 : edge }
    static var setting: Int { Int(Cfg.f("pt", 0)) }

    static func store(_ frame: ARFrame) {
        image = frame.capturedImage
        let k = frame.camera.intrinsics, size = frame.camera.imageResolution
        let w = Float(size.width), h = Float(size.height)
        intrinsics = SIMD4(k[0][0] / w, k[1][1] / h, k[2][0] / w, k[2][1] / h)

        let radius = Cfg.f("guard", 0)
        if radius > 0 {
            let p = frame.camera.transform.columns.3
            let d = (p.x * p.x + p.z * p.z).squareRoot()
            edge = min(max((d - (radius - 0.25)) / 0.25, 0), 1)
        } else {
            edge = 0
        }
        edge = max(edge, Surfaces.wall)
    }

    // 0 = nada, 1 = alfa do jogo, 2 = transparente, 3 = chave de cor
    private static var shaderMode: Float {
        switch setting {
        case 1: return kl_openxr_passthrough_active() != 0 ? 1 : 0
        case 2: return 1
        case 3: return 2
        case 4: return 3
        default: return 0
        }
    }

    struct Params {
        var intrinsics: SIMD4<Float>
        var key: SIMD4<Float>      // cor, tolerancia
        var mode: SIMD4<Float>     // modo, opacidade, espiar, tem camera
    }

    static func params(hasCamera: Bool) -> Params {
        let colors: [SIMD3<Float>] = [[0, 0, 0], [0, 1, 0], [1, 0, 1]]
        let c = colors[min(max(Int(Cfg.f("ptKey", 0)), 0), 2)]
        return Params(intrinsics: intrinsics,
                      key: SIMD4(c.x, c.y, c.z, Cfg.f("ptTolerance", 0.12)),
                      mode: SIMD4(shaderMode, Cfg.f("ptOpacity", 0.6), peek, hasCamera ? 1 : 0))
    }
}

// transforma o quadro YUV do ARKit em duas texturas Metal, sem copiar
final class CameraTextures {
    private var cache: CVMetalTextureCache?

    init(device: MTLDevice?) {
        guard let device else { return }
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    // textura 3: profundidade do LiDAR em metros
    func bindDepth(_ depth: CVPixelBuffer?, _ encoder: MTLRenderCommandEncoder, _ cmd: MTLCommandBuffer) -> Bool {
        guard let cache, let depth else { return false }
        var out: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, depth, nil, .r32Float,
            CVPixelBufferGetWidth(depth), CVPixelBufferGetHeight(depth), 0, &out)
        guard let out, let texture = CVMetalTextureGetTexture(out) else { return false }
        encoder.setFragmentTexture(texture, index: 3)
        cmd.addCompletedHandler { _ in _ = out }
        return true
    }

    // liga as texturas 1 e 2 do fragment shader; devolve false sem camera
    func bind(_ encoder: MTLRenderCommandEncoder, _ cmd: MTLCommandBuffer) -> Bool {
        guard let cache, let image = Passthrough.image, CVPixelBufferGetPlaneCount(image) == 2 else { return false }
        var keep: [CVMetalTexture] = []
        for (plane, format) in [MTLPixelFormat.r8Unorm, .rg8Unorm].enumerated() {
            var out: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                nil, cache, image, nil, format,
                CVPixelBufferGetWidthOfPlane(image, plane),
                CVPixelBufferGetHeightOfPlane(image, plane), plane, &out)
            guard let out, let texture = CVMetalTextureGetTexture(out) else { return false }
            encoder.setFragmentTexture(texture, index: plane + 1)
            keep.append(out)
        }
        cmd.addCompletedHandler { _ in _ = keep }   // vivas ate a GPU terminar
        return true
    }
}

// fundo de camera do modo teste (as SCNViews ficam transparentes por cima)
final class CameraView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var camera: CameraTextures?

    init(area: CGRect) {
        let dev = MTLCreateSystemDefaultDevice()
        super.init(frame: area, device: dev)
        colorPixelFormat = .bgra8Unorm_srgb
        preferredFramesPerSecond = 60
        queue = dev?.makeCommandQueue()
        camera = CameraTextures(device: dev)
        if let lib = dev.flatMap(makeShaderLibrary) {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "gameVertex")
            d.fragmentFunction = lib.makeFunction(name: "cameraFragment")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? dev?.makeRenderPipelineState(descriptor: d)
        }
        delegate = self
    }

    required init(coder: NSCoder) { fatalError() }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cmd = queue?.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        Surfaces.bind(enc, cmd, camera)
        var params = Passthrough.params(hasCamera: camera?.bind(enc, cmd) ?? false)
        enc.setFragmentBytes(&params, length: MemoryLayout<Passthrough.Params>.stride, index: 0)
        let w = Double(drawableSize.width) / 2, h = Double(drawableSize.height)
        // mesmo campo de visao das cameras SceneKit (80 graus na vertical)
        let tanY = Float(tan(40 * Double.pi / 180))
        var extent = SIMD2<Float>(tanY * Float(w / h), tanY)
        enc.setFragmentBytes(&extent, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        for eye in 0..<2 {
            var eyeX = (eye == 0 ? -0.5 : 0.5) * Surfaces.eyeDistance
            enc.setFragmentBytes(&eyeX, length: 4, index: 5)
            enc.setViewport(MTLViewport(originX: Double(eye) * w, originY: 0, width: w, height: h,
                                        znear: 0, zfar: 1))
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
