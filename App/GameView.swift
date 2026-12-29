import simd
import MetalKit

// liga o jogo e mostra a imagem de cada olho na metade dele
final class GameView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private let status = UILabel()
    private static var started = false   // o Klepton so liga uma vez por processo
    private var shown = false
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
            d.fragmentFunction = lib.makeFunction(name: "gameFragment")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? dev?.makeRenderPipelineState(descriptor: d)
        }
        status.textColor = .green
        status.numberOfLines = 0
        status.textAlignment = .center
        status.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        status.text = "ligando o jogo..."
        addSubview(status)
        delegate = self
        start()
    }

    required init(coder: NSCoder) { fatalError() }

    private func start() {
        if Self.started { return }
        Self.started = true
        let res = Bundle.main.resourcePath ?? ""
        let docs = NSHomeDirectory() + "/Documents"
        let fm = FileManager.default
        // os dados ficam no app; o Klepton procura em Documents, entao criamos atalhos
        for dir in ["jogo", "android-files"] {
            try? fm.createDirectory(atPath: docs + "/" + dir, withIntermediateDirectories: true)
        }
        // motor detectado no build
        var obbDir = "obb"
        let conf = (try? String(contentsOfFile: res + "/jogo.conf", encoding: .utf8)) ?? ""
        for line in conf.split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 {
                setenv(pair[0], pair[1], 1)
                if pair[0] == "KL_JOGO_OBB" { obbDir = pair[1] }
            }
        }
        try? fm.createDirectory(atPath: docs + "/android-files/" + (obbDir as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        // qualidade de imagem (klepton-env.txt ainda manda mais)
        setenv("KL_OVRP_EYE_SCALE", String(Cfg.f("eyeScale", 1)), 1)
        setenv("KL_OVRP_MSAA", String(Int(Cfg.f("msaa", 4))), 1)
        for (from, to) in [("jogo.apk", "jogo.apk"), ("jogo-assets", "jogo/assets"), ("obb", "android-files/" + obbDir)]
        where fm.fileExists(atPath: res + "/" + from) {
            try? fm.removeItem(atPath: docs + "/" + to)
            try? fm.createSymbolicLink(atPath: docs + "/" + to, withDestinationPath: res + "/" + from)
        }
        // compatibilidade (klepton-env.txt tambem manda mais aqui)
        if Cfg.f("pt", 0) > 0 { setenv("KL_PASSTHROUGH", "1", 1) }
        if Cfg.b("quest3", false) {
            for (name, value) in [("KL_OVRP_HEADSET", "11"), ("KL_XR_SYSTEM_NAME", "Oculus Quest3"),
                                  ("KL_BUILD_MODEL", "Quest 3"), ("KL_BUILD_DEVICE", "eureka"),
                                  ("KL_BUILD_PRODUCT", "eureka")] {
                setenv(name, value, 1)
            }
        }
        if Cfg.b("permissive", false) { setenv("KL_PERMISSIVE", "1", 1) }
        setenv("KL_TARGET", "jogo", 1)
        setenv("KL_GLFB", "1", 1)
        // mostra o fim do log enquanto o jogo nao desenha, para ver onde parou
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            if self.shown { return timer.invalidate() }
            guard let log = try? String(contentsOfFile: docs + "/klepton-boot.log", encoding: .isoLatin1)
            else { return }
            let end = log.split(separator: "\n").suffix(18).joined(separator: "\n")
            self.status.text = "estado \(kl_app_guest_state())\n" + end
        }
        let thread = Thread { [weak self] in
            // modo Roblox: baixa as configuracoes publicas do perfil de Quest
            if getenv("KL_JOGO_KIND").map({ String(cString: $0) }) == "roblox",
               let url = URL(string: "https://clientsettingscdn.roblox.com/v2/settings/application/QuestVRApp"),
               let data = try? Data(contentsOf: url) {
                let path = docs + "/roblox-settings.json"
                try? data.write(to: URL(fileURLWithPath: path))
                setenv("KL_ROBLOX_SETTINGS", path, 1)
            }
            if getenv("KL_JOGO_KIND").map({ String(cString: $0) }) == "roblox" {
                setenv("KL_ROBLOX_ASSETS", docs + "/jogo/assets/content", 1)
                EyeTextures.install()   // antes da engine criar as imagens dos olhos
            }
            var ok = kl_app_configure(res, docs) == 0
            if ok { ok = kl_app_boot() == 0 }
            // modo Roblox: nao ha lifecycle de Unity; o log fica na tela ate sair imagem
            if ok && getenv("KL_JOGO_KIND").map({ String(cString: $0) }) == "roblox" {
                while true { Thread.sleep(forTimeInterval: 1) }
            }
            if ok {
                EyeTextures.install()
                // IPD do usuario e 60 Hz (a tela do iPhone 11) antes de o jogo perguntar
                let half = Cfg.f("ipd", 0.063) / 2   // o ajuste e em metros
                kl_ovrp_set_eye_offset(0, -half, 0, 0)
                kl_ovrp_set_eye_offset(1, half, 0, 0)
                kl_ovrp_set_display_frequency(60)
                ok = kl_app_guest_start() == 0
            }
            if !ok { DispatchQueue.main.async { self?.fail() } }
        }
        thread.stackSize = 8 << 20
        thread.start()
    }

    private func fail() {
        let msg = kl_app_status().map { String(cString: $0) } ?? "sem mensagem"
        status.isHidden = false
        status.text = "Falhou: \(msg)\nVeja klepton-boot.log no app Arquivos."
    }

    private var flat: Bool { !(UserDefaults.standard.object(forKey: "lens") as? Bool ?? true) }
    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { if flat { TouchInput.began(t, in: self) } else { super.touchesBegan(t, with: e) } }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) { TouchInput.moved(t, in: self) }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { TouchInput.ended(t); super.touchesEnded(t, with: e) }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { TouchInput.ended(t) }

    override func layoutSubviews() {
        super.layoutSubviews()
        status.frame = bounds.insetBy(dx: 30, dy: 30)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let state = kl_app_guest_state()
        if state == 1 { kl_app_guest_publish() }
        guard let pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cmd = queue?.makeCommandBuffer(),
              let enc = { () -> MTLRenderCommandEncoder? in
                  let value = kl_glfb_gpu_fence_value()   // espera a GPU do jogo terminar
                  if value != 0, let ev = EyeTextures.fence { cmd.encodeWaitForEvent(ev, value: value) }
                  return cmd.makeRenderCommandEncoder(descriptor: pass)
              }() else { return }
        enc.setRenderPipelineState(pipeline)
        let stage = kl_ovrp_last_complete_stage()
        let lens = UserDefaults.standard.object(forKey: "lens") as? Bool ?? true
        // sem lentes = tela normal: so o olho esquerdo, na tela inteira
        let w = Double(drawableSize.width) / (lens ? 2 : 1), h = Double(drawableSize.height)
        isMultipleTouchEnabled = true
        Surfaces.bind(enc, cmd, camera)
        var room = Passthrough.params(hasCamera: camera?.bind(enc, cmd) ?? false)
        enc.setFragmentBytes(&room, length: MemoryLayout<Passthrough.Params>.stride, index: 2)
        for eye in 0..<(lens ? 2 : 1) where stage >= 0 {
            var slice: Int32 = 0
            guard let raw = kl_glfb_eye_mtl_texture(Int32(eye), stage, &slice),
                  var tex = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? MTLTexture
            else { continue }
            if tex.textureType == .type2D, let v = tex.makeTextureView(
                pixelFormat: tex.pixelFormat, textureType: .type2DArray,
                levels: 0..<1, slices: 0..<1) {
                tex = v
            }
            if tex.textureType != .type2DArray { continue }
            var p = SIMD4<Float>(Float(slice), Float(kl_glfb_eye_mtl_origin_top_left(Int32(eye), stage)),
                                 lens ? 1 : 0, Float(w / h))
            enc.setViewport(MTLViewport(originX: Double(eye) * w, originY: 0, width: w, height: h,
                                        znear: 0, zfar: 1))
            enc.setFragmentBytes(&p, length: 16, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            var eyeX = lens ? (eye == 0 ? -0.5 : 0.5) * Surfaces.eyeDistance : 0
            enc.setFragmentBytes(&eyeX, length: 4, index: 5)
            var warp = Head.warp(from: app_stage_tag(stage))
            enc.setFragmentBytes(&warp, length: MemoryLayout<simd_float3x3>.size, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            shown = true
        }
        status.isHidden = shown && state >= 0
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
