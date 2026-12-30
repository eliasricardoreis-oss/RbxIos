import UIKit

// Modo tela normal (lentes desligadas): toque junto com as maos.
// Arrastar na metade esquerda = analogico; tocar na direita = gatilho; dois dedos na direita = A.
enum TouchInput {
    static var stick = SIMD2<Float>(0, 0), trigger: Float = 0, a = false
    private typealias Input = (buttons: UInt32, index: Float, grip: Float, x: Float, y: Float)
    private static var hands: [Input] = [(0, 0, 0, 0, 0), (0, 0, 0, 0, 0)]
    private static var start: [ObjectIdentifier: CGPoint] = [:]
    private static var left: UITouch?, right: Set<UITouch> = []

    // tudo que vai para o jogo passa por aqui, para o toque nao ser apagado pelas maos
    static func send(_ h: Int32, _ buttons: UInt32, _ touches: UInt32, _ index: Float, _ grip: Float, _ x: Float, _ y: Float) {
        hands[Int(h)] = (buttons, index, grip, x, y)
        push(Int(h))
    }

    private static func push(_ h: Int) {
        var v = hands[h]
        if h == 0 && (stick.x != 0 || stick.y != 0) { v.x = stick.x; v.y = stick.y }
        if h == 1 { v.index = max(v.index, trigger); if a { v.buttons |= 0x1 } }
        // botoes de verdade vindos do PS4 valem mais que os gestos
        if let p = PSLink.input(h) {
            v.buttons = p.buttons | (v.buttons & 0x100000)
            v.index = p.trigger
            v.grip = p.grip
            if let s = p.stick { v.x = s.x; v.y = s.y }
        }
        if h == 0 && PSLink.menu { v.buttons |= 0x100000 }
        if h == 0 && walk > 0 { v.y = max(v.y, walk) }
        kl_ovrp_set_controller_input(Int32(h), v.buttons, v.buttons, v.index, v.grip, v.x, v.y)
    }

    static var walk: Float = 0     // andar balancando os bracos
    static func refresh() { push(0); push(1) }

    private static func update() {
        trigger = right.count == 1 ? 1 : 0
        a = right.count >= 2
        push(0); push(1)
    }

    static func began(_ touches: Set<UITouch>, in view: UIView) {
        for t in touches {
            let p = t.location(in: view)
            if p.x < view.bounds.midX && left == nil { left = t; start[ObjectIdentifier(t)] = p }
            else if p.x >= view.bounds.midX { right.insert(t) }
        }
        update()
    }

    static func moved(_ touches: Set<UITouch>, in view: UIView) {
        guard let l = left, touches.contains(l), let from = start[ObjectIdentifier(l)] else { return }
        let p = l.location(in: view)
        stick = SIMD2(Float(max(-1, min(1, (p.x - from.x) / 60))), Float(max(-1, min(1, (from.y - p.y) / 60))))
        update()
    }

    static func ended(_ touches: Set<UITouch>) {
        for t in touches {
            if t === left { left = nil; stick = .zero; start = [:] }
            right.remove(t)
        }
        update()
    }
}
