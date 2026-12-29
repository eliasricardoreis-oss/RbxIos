import ARKit
import MetalKit

// Detector de superficies (planos do ARKit, com classificacao) e tudo que sai
// dele: desenho na tela, altura do chao, aviso de parede e profundidade sem LiDAR.
enum Surfaces {
    struct Plane {
        var inverse: simd_float4x4   // mundo -> plano (o plano e o XZ local)
        var info: SIMD4<Float>       // meia largura, meia altura, tipo, 0
    }
    struct Room {
        var camera: simd_float4x4
        var opt: SIMD4<Float>        // planos, desenhar, tem LiDAR, 3D ligado
    }

    private static let names = ["superfície", "parede", "chão", "teto", "mesa", "assento", "janela", "porta"]
    private static var planes: [Plane] = []
    private static var camera = matrix_identity_float4x4
    private(set) static var depth: CVPixelBuffer?
    private(set) static var floorHeight: Float?      // metros da origem ate o chao
    private(set) static var wall: Float = 0          // 0..1: cabeca chegando na parede

    static var show: Bool { Cfg.b("surfaces", false) }
    static var depth3d: Bool { Cfg.b("depth3d", true) }
    private static var autoFloor: Bool { Cfg.b("autoFloor", true) }
    private static var wallWarn: Bool { Cfg.b("wallWarn", true) }
    static var needed: Bool { show || autoFloor || wallWarn || (depth3d && Passthrough.setting > 0) }
    static var eyeDistance: Float { Cfg.f("ipd", 0.063) }

    private static func kind(_ anchor: ARPlaneAnchor) -> Int {
        switch anchor.classification {
        case .wall: return 1
        case .floor: return 2
        case .ceiling: return 3
        case .table: return 4
        case .seat: return 5
        case .window: return 6
        case .door: return 7
        default: return 0
        }
    }

    static func update(_ frame: ARFrame) {
        camera = frame.camera.transform
        depth = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap

        let eye = camera.columns.3
        var found: [(distance: Float, plane: Plane)] = []
        var floor: Float?
        var near: Float = 0
        for case let anchor as ARPlaneAnchor in frame.anchors {
            var move = matrix_identity_float4x4
            move.columns.3 = SIMD4(anchor.center.x, anchor.center.y, anchor.center.z, 1)
            let turn = simd_float4x4(simd_quatf(angle: anchor.planeExtent.rotationOnYAxis,
                                                axis: simd_float3(0, 1, 0)))
            let world = anchor.transform * move * turn
            let type = kind(anchor)
            let half = simd_float2(anchor.planeExtent.width, anchor.planeExtent.height) / 2
            let inverse = world.inverse
            let local = inverse * eye
            let outside = simd_max(simd_abs(simd_float2(local.x, local.z)) - half, simd_float2(0, 0))
            found.append((simd_length(simd_float3(outside.x, local.y, outside.y)),
                          Plane(inverse: inverse, info: SIMD4(half.x, half.y, Float(type), 0))))
            if type == 2 { floor = min(floor ?? .greatestFiniteMagnitude, world.columns.3.y) }
            if (type == 1 || type == 6 || type == 7) && outside.x < 0.1 && outside.y < 0.1 {
                near = max(near, min(max((0.45 - abs(local.y)) / 0.25, 0), 1))
            }
        }
        planes = found.sorted { $0.distance < $1.distance }.prefix(24).map { $0.plane }
        wall = wallWarn ? near : 0

        if autoFloor, let floor {
            let target = min(max(-floor, 0.4), 2.2)
            floorHeight = floorHeight.map { $0 + (target - $0) * 0.05 } ?? target
        } else if !autoFloor {
            floorHeight = nil
        }
    }

    // depois de recentralizar a origem muda: mede o chao de novo
    static func reset() {
        floorHeight = nil
        planes = []
    }

    // o que esta no meio da visao, para o status na tela
    static func looking() -> String {
        let forward = -camera.columns.2
        var best: (t: Float, type: Int)?
        for p in planes {
            let o = p.inverse * camera.columns.3, d = p.inverse * forward
            if abs(d.y) < 1e-4 { continue }
            let t = -o.y / d.y
            if t <= 0.05 || t >= (best?.t ?? 8) { continue }
            if abs(o.x + d.x * t) > p.info.x || abs(o.z + d.z * t) > p.info.y { continue }
            best = (t, Int(p.info.z))
        }
        guard let best else { return "" }
        return String(format: " | %@ %.1fm", names[best.type], best.t)
    }

    // buffers 3 e 4 e a textura 3 do fragment shader
    static func bind(_ encoder: MTLRenderCommandEncoder, _ cmd: MTLCommandBuffer, _ textures: CameraTextures?) {
        let lidar = textures?.bindDepth(depth, encoder, cmd) ?? false
        var room = Room(camera: camera, opt: SIMD4(Float(planes.count), show ? 1 : 0,
                                                   lidar ? 1 : 0, depth3d ? 1 : 0))
        encoder.setFragmentBytes(&room, length: MemoryLayout<Room>.stride, index: 3)
        // o Metal nao aceita buffer vazio
        var list = planes.isEmpty ? [Plane(inverse: matrix_identity_float4x4, info: .zero)] : planes
        encoder.setFragmentBytes(&list, length: MemoryLayout<Plane>.stride * list.count, index: 4)
    }
}
