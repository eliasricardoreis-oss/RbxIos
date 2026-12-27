import Metal

// OpenGL: o Klepton pede aqui a textura Metal de cada olho (uma camada por olho)
enum EyeTextures {
    static var store: [Int32: MTLTexture] = [:]
    static let lock = NSLock()
    static var fence: MTLSharedEvent?

    static func install() {
        guard kl_glfb_mtl_device() != nil else { NSLog("ANGLE sem MTLDevice"); return }
        if let raw = kl_glfb_mtl_device(),
           let device = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? MTLDevice,
           let ev = device.makeSharedEvent() {
            fence = ev
            kl_glfb_set_gpu_fence(Unmanaged.passUnretained(ev as AnyObject).toOpaque())
        }
        kl_glfb_set_mtl_provider({ eye, stage, w, h, fmt, out, _ in
            guard let out, let raw = kl_glfb_mtl_device(),
                  let device = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? MTLDevice
            else { return 0 }
            let format: MTLPixelFormat
            switch fmt {
            case 0x881A: format = .rgba16Float
            case 0x8C43: format = .rgba8Unorm_srgb
            case 0x8058: format = .rgba8Unorm
            default: return 0
            }
            EyeTextures.lock.lock()
            defer { EyeTextures.lock.unlock() }
            var tex = EyeTextures.store[stage]
            if tex == nil || tex!.width != Int(w) || tex!.height != Int(h) || tex!.pixelFormat != format {
                let d = MTLTextureDescriptor()
                d.textureType = .type2DArray
                d.pixelFormat = format
                d.width = Int(w)
                d.height = Int(h)
                d.arrayLength = 2
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                tex = device.makeTexture(descriptor: d)
                EyeTextures.store[stage] = tex
            }
            guard let t = tex else { return 0 }
            out.pointee = kl_mtl_eye_texture(texture: Unmanaged.passUnretained(t as AnyObject).toOpaque(),
                                             slice: eye, w: w, h: h)
            return 1
        }, nil)
    }
}
