import SceneKit
import simd

// braços de boneco de Roblox nas suas mãos; fechar o punho (grip) = clique do mouse,
// que dispara um foguete na direção ombro -> mão
final class Character {
    private let world: SCNNode
    private let torso: SCNNode
    private var arms: [SCNNode] = []
    private var seen: [Double] = [0, 0], down = [false, false]
    private var rockets: [(node: SCNNode, dir: simd_float3, life: Float)] = []

    private static func block(_ w: CGFloat, _ h: CGFloat, _ l: CGFloat, _ color: UIColor) -> SCNNode {
        let g = SCNBox(width: w, height: h, length: l, chamferRadius: 0)
        g.firstMaterial?.lightingModel = .lambert
        g.firstMaterial?.diffuse.contents = color
        return SCNNode(geometry: g)
    }

    init(scene: SCNScene, world: SCNNode) {
        self.world = world
        torso = Self.block(0.4, 0.45, 0.2, UIColor(red: 0.05, green: 0.41, blue: 0.67, alpha: 1))
        scene.rootNode.addChildNode(torso)
        for _ in 0..<2 {
            let a = Self.block(0.08, 0.08, 1, UIColor(red: 0.96, green: 0.8, blue: 0.19, alpha: 1))
            a.isHidden = true
            scene.rootNode.addChildNode(a)
            arms.append(a)
        }
    }

    func arm(_ h: Int, wrist: simd_float3?, grip: Bool, camera: simd_float4x4) {
        guard let hand = wrist else { return }
        let c = camera.columns.3
        var right = simd_float3(camera.columns.0.x, 0, camera.columns.0.z)
        right = simd_length(right) > 0.01 ? simd_normalize(right) : simd_float3(1, 0, 0)
        let shoulder = simd_float3(c.x, c.y - 0.22, c.z) + right * (h == 0 ? -0.2 : 0.2)
        let v = hand - shoulder
        let length = simd_length(v)
        if length < 0.05 { return }
        let dir = v / length
        arms[h].simdPosition = shoulder + v / 2
        arms[h].simdOrientation = simd_quatf(from: simd_float3(0, 0, 1), to: dir)
        arms[h].simdScale = simd_float3(1, 1, length)
        arms[h].isHidden = false
        seen[h] = CACurrentMediaTime()
        if grip && !down[h] { fire(from: hand, dir: dir) }
        down[h] = grip
    }

    private func fire(from p: simd_float3, dir: simd_float3) {
        let n = Self.block(0.6, 0.6, 2, .darkGray) // em studs: filho do mapa
        n.simdPosition = (p - world.simdPosition) / world.simdScale.x
        n.simdOrientation = simd_quatf(from: simd_float3(0, 0, 1), to: dir)
        world.addChildNode(n)
        rockets.append((n, dir, 4))
    }

    private func explode(at p: simd_float3) {
        let g = SCNSphere(radius: 4)
        g.firstMaterial?.lightingModel = .constant
        g.firstMaterial?.diffuse.contents = UIColor.orange.withAlphaComponent(0.7)
        let n = SCNNode(geometry: g)
        n.simdPosition = p
        world.addChildNode(n)
        n.runAction(.sequence([.group([.scale(to: 2, duration: 0.3), .fadeOut(duration: 0.3)]),
                               .removeFromParentNode()]))
    }

    func step(camera: simd_float3, dt: Float, hit: (simd_float3) -> Bool) {
        torso.simdPosition = camera + simd_float3(0, -0.55, 0)
        for h in 0..<2 where CACurrentMediaTime() - seen[h] > 0.4 {
            arms[h].isHidden = true
            down[h] = false
        }
        for i in rockets.indices.reversed() {
            rockets[i].life -= dt
            var p = rockets[i].node.simdPosition
            var boom = false
            for _ in 0..<4 where !boom { // passos curtos para nao atravessar parede
                p += rockets[i].dir * (60 * dt / 4)
                boom = hit(p)
            }
            rockets[i].node.simdPosition = p
            if boom { explode(at: p) }
            if boom || rockets[i].life <= 0 {
                rockets[i].node.removeFromParentNode()
                rockets.remove(at: i)
            }
        }
    }
}
