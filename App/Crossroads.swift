import SceneKit
import simd

// mapa do .rbxl desenhado pelo SceneKit; 1 stud = 0,28 m
final class Crossroads {
    private struct Mapa: Decodable { let spawn: [Float]; let parts: [[Float]] }
    private let world = SCNNode(), ring = SCNNode(), knob = SCNNode()
    private var boxes: [(min: simd_float3, max: simd_float3)] = []
    private var pos = simd_float3(0, 10, 0), spawn = simd_float3(0, 10, 0)
    private var fall: Float = 0, grounded = false, jump = false
    private var pinched = [false, false], seen: [Double] = [0, 0]
    private var anchor: simd_float3?, stick = simd_float2(0, 0), tip = simd_float3(0, 0, 0)
    private var camera = simd_float3(0, 0, 0)
    private(set) var character: Character!

    private static let colors: [Int: UInt32] = [1: 0xF2F3F3, 5: 0xD7C59A, 11: 0x80BBDB, 21: 0xC4281C, 23: 0x0D69AC,
        24: 0xF5CD30, 26: 0x1B2A35, 27: 0x6D6E6C, 28: 0x287F47, 29: 0xA1C48C, 37: 0x4B974B, 38: 0xA05F35,
        39: 0xC1CADE, 45: 0xB4D2E4, 102: 0x6E99CA, 105: 0xE29B40, 106: 0xDA8541, 107: 0x008F9C, 119: 0xA4BD47,
        141: 0x27462D, 149: 0x161D32, 151: 0x789082, 153: 0x957977, 179: 0x898788, 192: 0x694028,
        194: 0xA3A2A5, 196: 0x23478B, 199: 0x635F62, 208: 0xE5E4DF, 217: 0x7C5C46, 226: 0xFDEA8D]

    init(scene: SCNScene) {
        scene.background.contents = UIColor(red: 0.55, green: 0.73, blue: 0.95, alpha: 1)
        for (type, level) in [(SCNLight.LightType.ambient, CGFloat(500)), (.directional, 700)] {
            let n = SCNNode()
            n.light = SCNLight()
            n.light?.type = type
            n.light?.intensity = level
            n.eulerAngles = SCNVector3(-1.0, 0.6, 0)
            scene.rootNode.addChildNode(n)
        }
        let all = SCNNode()
        var materials: [String: SCNMaterial] = [:]
        if let url = Bundle.main.url(forResource: "mapa", withExtension: "json"),
           let raw = try? Foundation.Data(contentsOf: url),
           let map = try? JSONDecoder().decode(Mapa.self, from: raw) {
            spawn = simd_float3(map.spawn[0], map.spawn[1], map.spawn[2])
            for p in map.parts where p.count == 19 {
                let c = simd_float3(p[0], p[1], p[2]), s = simd_float3(p[12], p[13], p[14])
                let x = simd_float3(p[3], p[6], p[9]), y = simd_float3(p[4], p[7], p[10]), z = simd_float3(p[5], p[8], p[11])
                if p[18] > 0 {
                    let half = (simd_abs(x) * s.x + simd_abs(y) * s.y + simd_abs(z) * s.z) / 2
                    boxes.append((c - half, c + half))
                }
                if p[17] >= 1 { continue }
                let key = "\(Int(p[15])) \(p[17])"
                if materials[key] == nil {
                    let hex = Self.colors[Int(p[15])] ?? 0xA3A2A5
                    let m = SCNMaterial()
                    m.lightingModel = .lambert
                    m.diffuse.contents = UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                                                 blue: CGFloat(hex & 255) / 255, alpha: CGFloat(1 - p[17]))
                    materials[key] = m
                }
                let g: SCNGeometry = p[16] == 0 ? SCNSphere(radius: CGFloat(s.x / 2))
                    : SCNBox(width: CGFloat(s.x), height: CGFloat(s.y), length: CGFloat(s.z), chamferRadius: 0)
                g.materials = [materials[key]!]
                let n = SCNNode(geometry: g)
                n.simdTransform = simd_float4x4(simd_float4(x, 0), simd_float4(y, 0), simd_float4(z, 0), simd_float4(c, 1))
                all.addChildNode(n)
            }
        }
        pos = spawn + simd_float3(0, 0.5, 0)
        world.addChildNode(all.flattenedClone())   // junta por material: bem mais rapido
        world.simdScale = simd_float3(repeating: 0.28)
        scene.rootNode.addChildNode(world)
        character = Character(scene: scene, world: world)
        ring.geometry = SCNTorus(ringRadius: 0.06, pipeRadius: 0.004)
        knob.geometry = SCNSphere(radius: 0.015)
        for n in [ring, knob] {
            n.geometry?.firstMaterial?.diffuse.contents = UIColor.white
            n.geometry?.firstMaterial?.readsFromDepthBuffer = false
            n.renderingOrder = 10
            n.isHidden = true
            scene.rootNode.addChildNode(n)
        }
    }

    // pinca polegar + indicador: esquerda vira analogico, direita pula
    func hand(_ h: Int, thumb: simd_float3?, index: simd_float3?) {
        guard let a = thumb, let b = index else { return }
        seen[h] = CACurrentMediaTime()
        let was = pinched[h]
        pinched[h] = simd_distance(a, b) < (was ? 0.045 : 0.025)
        if h == 1 && pinched[h] && !was { jump = true }
        if h != 0 { return }
        tip = (a + b) / 2 - camera
        if pinched[0] && !was { anchor = tip }
        if !pinched[0] { anchor = nil }
    }

    private func blocked(_ p: simd_float3) -> Bool {
        boxes.contains { b in
            p.x + 1 > b.min.x && p.x - 1 < b.max.x && p.z + 1 > b.min.z && p.z - 1 < b.max.z
                && b.max.y > p.y + 2 && b.min.y < p.y + 5
        }
    }

    func step(camera cam: simd_float3, dt: Float) {
        camera = cam
        if CACurrentMediaTime() - seen[0] > 0.4 { anchor = nil; pinched[0] = false }
        stick = .zero
        if let a = anchor {
            let d = simd_float2(tip.x - a.x, tip.z - a.z) / 0.08
            let l = simd_length(d)
            if l > 0.2 { stick = d / l * min((l - 0.2) / 0.8, 1) }
            ring.simdPosition = cam + a
            knob.simdPosition = cam + tip
        }
        ring.isHidden = anchor == nil
        knob.isHidden = anchor == nil
        let real = simd_float3(cam.x, 0, cam.z) / 0.28   // andar de verdade tambem conta
        var feet = pos + real
        for axis in [0, 2] {
            var next = feet
            next[axis] += (axis == 0 ? stick.x : stick.y) * 12 * dt
            if !blocked(next) { feet = next }
        }
        if jump && grounded { fall = 50 }
        jump = false
        fall -= 150 * dt
        var y = feet.y + fall * dt
        grounded = false
        for b in boxes where feet.x + 0.8 > b.min.x && feet.x - 0.8 < b.max.x
            && feet.z + 0.8 > b.min.z && feet.z - 0.8 < b.max.z {
            if fall <= 0 && b.max.y >= y && b.max.y <= feet.y + 2.1 { y = b.max.y; fall = 0; grounded = true }
        }
        feet.y = y
        if y < -100 { feet = spawn; fall = 0 }
        pos = feet - real
        world.simdPosition = simd_float3(-pos.x * 0.28, -1.5 - pos.y * 0.28, -pos.z * 0.28)
        character.step(camera: cam, dt: dt) { p in
            boxes.contains { p.x > $0.min.x && p.x < $0.max.x && p.y > $0.min.y && p.y < $0.max.y
                && p.z > $0.min.z && p.z < $0.max.z }
        }
    }
}
