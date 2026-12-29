import UIKit
import SceneKit

// cubos do modo teste: feche o punho perto para pegar, abra para arremessar
final class Toys {
    private struct Cube {
        let node: SCNNode
        var velocity = simd_float3(0, 0, 0)
        var holder: Int?
        var falling = false
    }
    private var cubes: [Cube] = []
    private var wasGrip = [false, false]

    init(parent: SCNNode) {
        let colors: [UIColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple]
        for c in colors {
            let box = SCNBox(width: 0.07, height: 0.07, length: 0.07, chamferRadius: 0.008)
            box.firstMaterial?.diffuse.contents = c
            box.firstMaterial?.lightingModel = .constant
            let n = SCNNode(geometry: box)
            parent.addChildNode(n)
            cubes.append(Cube(node: n))
        }
        reset()
    }

    func reset() {
        for i in cubes.indices {
            cubes[i].node.simdPosition = simd_float3(Float(i) * 0.12 - 0.3, -0.25, -0.5)
            cubes[i].node.simdOrientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            cubes[i].velocity = .zero
            cubes[i].holder = nil
            cubes[i].falling = false
        }
    }

    func step(_ hands: HandControllers, dt: Float) {
        for h in 0..<2 {
            let grip = hands.gripping(h)
            if grip && !wasGrip[h], let p = hands.position(h) {
                let free = cubes.indices.filter { cubes[$0].holder == nil }
                if let i = free.min(by: { simd_distance(cubes[$0].node.simdPosition, p)
                                        < simd_distance(cubes[$1].node.simdPosition, p) }),
                   simd_distance(cubes[i].node.simdPosition, p) < 0.12 {
                    cubes[i].holder = h
                }
            }
            wasGrip[h] = grip
        }
        for i in cubes.indices {
            if let h = cubes[i].holder {
                if hands.gripping(h), let p = hands.position(h) {
                    cubes[i].node.simdPosition = p
                    cubes[i].node.simdOrientation = hands.rotation(h)
                    cubes[i].velocity = hands.velocity(h)
                    continue
                }
                cubes[i].holder = nil
                cubes[i].falling = true
            }
            guard cubes[i].falling else { continue }
            cubes[i].velocity.y -= 9.8 * dt
            var p = cubes[i].node.simdPosition + cubes[i].velocity * dt
            if p.y < -1.365 {
                p.y = -1.365
                cubes[i].velocity *= simd_float3(0.8, -0.45, 0.8)
                if simd_length(cubes[i].velocity) < 0.15 { cubes[i].falling = false; cubes[i].velocity = .zero }
            }
            cubes[i].node.simdPosition = p
        }
    }
}
