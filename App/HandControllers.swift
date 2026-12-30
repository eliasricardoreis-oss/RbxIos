import simd
import QuartzCore

// Transforma as maos em dois controles de Quest (0 = esquerda, 1 = direita).
//   polegar+indicador = gatilho        punho fechado = grip
//   punho + polegar levantado = dobrar o indicador atira
//   polegar+medio = X / A              polegar+mindinho = Y / B
//   polegar+anelar e arrastar = analogico; toque rapido = clique do analogico
//   palma esquerda virada para o rosto + pinca por 0,5 s = Menu
struct HandControllers {
    private struct Hand {
        var rot = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var pos: simd_float3?
        var velocity = simd_float3(0, 0, 0)
        var spin = simd_float3(0, 0, 0)
        var history: [(p: simd_float3, t: Double)] = []
        var finger = 0          // dedo em pinca agora (8, 12, 16, 20) ou 0
        var candidate = 0       // pinca fraca esperando confirmar no proximo quadro
        var facing = false      // palma virada para o rosto
        var fist = false
        var anchor: simd_float3?
        var pinchStart: Double = 0
        var dragged = false
        var clickUntil: Double = 0
        var menuSince: Double?
        var out: simd_float3?               // posicao enviada ao jogo
        var offset = simd_float3(0, 0, 0)   // alcance extra aplicado
        var local = simd_float3(0, 0, 0)    // posicao em relacao a cabeca
        var trigger: Float = 0
        var buttons: UInt32 = 0
        var stamp: Double = 0
        var openSince: Double?          // punho abrindo (ainda nao confirmado)
        var releaseSince: Double?       // pinca soltando (ainda nao confirmada)
        var latched = false             // "pegar alternado" ligado
        var latchAt: Double = 0
        var lockPos: simd_float3?       // mira travada no comeco do gatilho
        var lockAt: Double = 0
        var grip: Bool { Cfg.b("gripToggle", false) ? latched : fist }
        // segurando o PS Move: botoes lidos da posicao dos dedos
        var indexRest: Float = 0, thumbRest: Float = 0
        var moveA = false, moveB = false, moveGrip = false
        var moveTrigger: Float = 0
        var fingersAt: Double = 0
    }

    var menu = false            // toque longo na tela
    var holding = [false, false]    // a camera esta vendo a bolinha deste controle
    private var gestureMenu = false
    private(set) var clicks = 0             // conta apertos, para a vibracao de clique
    var wantsRecenter = false
    private var recenterSince: Double?
    private var recenterDone = false
    private var hands = [Hand(), Hand()]

    func gripping(_ h: Int) -> Bool { hands[h].grip || (holding[h] && hands[h].fist) }
    // mao aberta, sem pinca, com a palma para o rosto
    func openPalm(_ h: Int) -> Bool {
        let s = hands[h]
        return s.facing && s.finger == 0 && !s.fist && CACurrentMediaTime() - s.stamp < 0.2
    }
    func position(_ h: Int) -> simd_float3? { hands[h].out }
    func offset(_ h: Int) -> simd_float3 { hands[h].offset }
    func velocity(_ h: Int) -> simd_float3 { hands[h].velocity }
    func rotation(_ h: Int) -> simd_quatf { hands[h].rot }
    func buttonName(_ h: Int) -> String {
        if hands[h].fist { return "grip" }
        switch hands[h].finger {
        case 8: return "gatilho"
        case 12: return h == 0 ? "X" : "A"
        case 16: return "analog"
        case 20: return h == 0 ? "Y" : "B"
        default: return "ok"
        }
    }

    private var menuBit: UInt32 { menu || gestureMenu ? 0x100000 : 0 }

    func sendMenu() {
        TouchInput.send(0, menuBit, menuBit, 0, 0, 0, 0)
    }

    func head(_ pose: simd_float4x4) {
        let q = simd_quatf(pose).vector
        let p = pose.columns.3
        Head.push(simd_quatf(pose))
        kl_ovrp_set_head_pose(p.x, p.y + Cfg.height, p.z, q.x, q.y, q.z, q.w)
    }

    // joints: 21 pontos no mundo, na ordem do VRController; nil = nao visto
    // age: idade do quadro da camera, em segundos
    mutating func update(hand h: Int, joints j: [simd_float3?], pose: simd_float4x4,
                         palmFacing: Bool, age: Double) {
        guard let wrist = j[0], let palmBase = j[9] else { return }   // o tempo limite cuida da perda
        let palm = max(simd_distance(wrist, palmBase), 0.04)
        let now = CACurrentMediaTime()
        var s = hands[h]

        func reach(_ i: Int) -> Float? { j[i].map { simd_distance(wrist, $0) / palm } }

        if holding[h] {
            readFingers(&s, j, palm: palm, now: now)
            if let index = j[5], let little = j[17] {
                let z = -simd_normalize(palmBase - wrist)
                var y = index - little
                y = simd_normalize(y - z * simd_dot(y, z))
                let m = simd_float3x3(simd_cross(y, z), y, z)
                if m.determinant.isFinite && abs(m.determinant - 1) < 0.1 {
                    s.rot = simd_slerp(s.rot, simd_quatf(m), 0.35)
                }
            }
            hands[h] = s
            return
        }

        // punho: medio, anelar e mindinho dobrados (com histerese)
        let curls = [12, 16, 20].compactMap(reach)
        if curls.count >= 2 {
            let sorted = curls.sorted()
            let closed = sorted[1] < (s.fist ? 1.55 : 1.3)
            if closed {
                if !s.fist && now - s.latchAt > 0.35 {   // cada fechada alterna o "pegar"
                    s.latched.toggle()
                    s.latchAt = now
                }
                s.fist = true
                s.openSince = nil
            } else if s.fist {
                // so solta se ficar aberto 150 ms: um quadro ruim nao derruba o objeto
                if s.openSince == nil { s.openSince = now }
                if now - (s.openSince ?? now) > 0.15 { s.fist = false }
            }
        }

        // so o dedo mais proximo do polegar conta; solta mais longe do que pega
        var trigger: Float = 0
        if let thumb = j[4] {
            let tips = [8, 12, 16, 20].compactMap { i in j[i].map { (i, simd_distance(thumb, $0) / palm) } }
            let current = tips.first { $0.0 == s.finger }
            var finger = 0
            if let c = current, c.1 < 0.5 {
                finger = c.0
                s.candidate = 0
            } else if !s.fist, let best = tips.min(by: { $0.1 < $1.1 }), best.1 < 0.33 {
                // pinca bem fechada vale na hora; no limite precisa de 2 quadros
                if best.1 < 0.22 || s.candidate == best.0 { finger = best.0 }
                s.candidate = best.0
            } else {
                s.candidate = 0
            }
            // pinca tambem precisa ficar aberta um instante para soltar
            if finger == 0 && s.finger != 0 {
                if s.releaseSince == nil { s.releaseSince = now }
                if now - (s.releaseSince ?? now) < 0.07 { finger = s.finger }
            } else {
                s.releaseSince = nil
            }
            if s.fist && finger != 8 { finger = 0 }

            if finger != s.finger {
                // soltou o anelar rapido e sem arrastar: clique do analogico
                if s.finger == 16 && !s.dragged && now - s.pinchStart < 0.3 { s.clickUntil = now + 0.15 }
                s.finger = finger
                if finger != 0 && finger != 16 { clicks += 1 }
                s.pinchStart = now
                s.dragged = false
            }

            if let tip = j[8] {
                if !s.fist {
                    trigger = simd_clamp((0.7 - simd_distance(thumb, tip) / palm) / 0.45, 0, 1)
                } else if let knuckle = j[5], simd_distance(thumb, knuckle) / palm > 0.75 {
                    trigger = simd_clamp((1.75 - simd_distance(wrist, tip) / palm) / 0.5, 0, 1)
                }
            }
        }

        // Menu pelo gesto, como no Quest
        if h == 0 {
            if palmFacing && s.finger == 8 {
                if s.menuSince == nil { s.menuSince = now }
                gestureMenu = now - (s.menuSince ?? now) > 0.5
                trigger = 0
            } else {
                s.menuSince = nil
                gestureMenu = false
            }
        }

        // recentralizar: palma direita virada para o rosto + pinca
        if h == 1 {
            if palmFacing && s.finger == 8 {
                trigger = 0
                if recenterSince == nil { recenterSince = now }
                if !recenterDone && now - (recenterSince ?? now) > 1 {
                    recenterDone = true
                    wantsRecenter = true
                }
            } else {
                recenterSince = nil
                recenterDone = false
            }
        }

        var buttons: UInt32 = 0
        if s.finger == 12 { buttons |= h == 0 ? 0x100 : 0x1 }
        if s.finger == 20 { buttons |= h == 0 ? 0x200 : 0x2 }
        if now < s.clickUntil { buttons |= h == 0 ? 0x400 : 0x4 }
        if h == 0 { buttons |= menuBit }

        var stick = simd_float2(0, 0)
        if s.finger == 16 {
            let start = s.anchor ?? palmBase
            s.anchor = start
            let delta = palmBase - start
            let right = simd_float3(pose.columns.0.x, pose.columns.0.y, pose.columns.0.z)
            let raw = simd_float2(simd_dot(delta, right), delta.y) / Cfg.stickRange
            let length = simd_length(raw)
            if length > 0.2 {   // zona morta
                stick = raw / length * min((length - 0.2) / 0.8, 1)
                s.dragged = true
            }
        } else {
            s.anchor = nil
        }

        // o controle gira junto com a mao
        var target = simd_quatf(pose)
        if let index = j[5], let little = j[17] {
            let z = -simd_normalize(palmBase - wrist)
            // media dos quatro nos dos dedos: treme menos que so dois
            var y = (index + (j[9] ?? index)) / 2 - (little + (j[13] ?? little)) / 2
            y = simd_normalize(y - z * simd_dot(y, z))
            let m = simd_float3x3(simd_cross(y, z), y, z)
            if m.determinant.isFinite && abs(m.determinant - 1) < 0.1 { target = simd_quatf(m) }
        }
        let previous = s.rot
        if let gyro = PSLink.rotation(h) { target = gyro }
        // parado suaviza mais, girando rapido responde mais
        let turn = 2 * acos(min(abs(simd_dot(previous.vector, target.vector)), 1))
        s.rot = simd_slerp(previous, target, simd_clamp(0.2 + turn * 1.2, 0.2, 0.9))

        if let gyro = PSLink.rotation(h) { s.rot = gyro }    // o sensor nao precisa suavizar

        // velocidade linear e angular medidas numa janela de ~100 ms
        let dt = now - (s.history.last?.t ?? 0)
        if dt > 0.2 { s.history = []; s.velocity = .zero; s.spin = .zero }
        s.history.append((palmBase, now))
        s.history.removeAll { now - $0.t > 0.12 }
        if let first = s.history.first, now - first.t > 0.02 {
            s.velocity += ((palmBase - first.p) / Float(now - first.t) - s.velocity) * 0.7
        }
        if dt > 0.005 && dt < 0.2 {
            var d = s.rot * previous.inverse
            if d.real < 0 { d = simd_quatf(vector: -d.vector) }
            let n = simd_length(d.imag)
            let w = n > 1e-5 ? d.imag / n * (2 * atan2(n, d.real)) / Float(dt) : .zero
            s.spin += (w - s.spin) * 0.5
        }
        s.pos = palmBase
        if PSLink.rotation(h) != nil { s.spin = PSLink.spin(h) }

        let local = pose.inverse * simd_float4(palmBase.x, palmBase.y, palmBase.z, 1)
        s.local = simd_float3(local.x, local.y, local.z)
        // alcance e compensacao do atraso da camera
        var out = Self.reached(palmBase, h, pose)
        s.offset = out - palmBase
        if Cfg.predict && simd_length(s.velocity) > 0.15 {
            out += s.velocity * Float(min(max(age, 0), 0.06))
        }

        let q = s.rot.vector
        // apertar o gatilho mexe a mao: segura a mira por 150 ms e solta suave
        if Cfg.b("aimLock", true) {
            if trigger > 0.2 && s.trigger <= 0.05 { s.lockPos = s.out; s.lockAt = now }
            if let locked = s.lockPos, now - s.lockAt < 0.15 {
                let k = Float((now - s.lockAt) / 0.15)
                out = locked + (out - locked) * k * k
            }
        }
        let v = s.velocity * Cfg.reach, a = s.spin
        s.out = out
        s.trigger = trigger
        s.buttons = buttons
        s.stamp = now
        s.facing = palmFacing
        kl_ovrp_set_hand_motion(Int32(h), out.x, out.y + Cfg.height, out.z,
                                q.x, q.y, q.z, q.w, v.x, v.y, v.z, a.x, a.y, a.z)
        TouchInput.send(Int32(h), buttons, buttons,
                                     trigger, s.grip ? 1 : 0, stick.x, stick.y)
        hands[h] = s
    }

    // Dedos em volta do Move. A posicao "em repouso" de cada dedo e aprendida sozinha.
    private mutating func readFingers(_ s: inout Hand, _ j: [simd_float3?], palm: Float, now: Double) {
        guard let wrist = j[0] else { return }
        let dt = Float(min(now - s.fingersAt, 0.2))
        s.fingersAt = now
        let wasA = s.moveA, wasB = s.moveB, wasTrigger = s.moveTrigger > 0.6

        // gatilho: indicador dobrando em relacao ao repouso
        if let tip = j[8] {
            let r = simd_distance(wrist, tip) / palm
            s.indexRest = max(r, s.indexRest - dt * 0.03)
            s.moveTrigger = simd_clamp((s.indexRest - r - 0.12) / 0.3, 0, 1)
        }
        // A/X: polegar descendo na direcao dos botoes
        if let thumb = j[4], let knuckle = j[5] {
            let r = simd_distance(thumb, knuckle) / palm
            s.thumbRest = max(r, s.thumbRest - dt * 0.03)
            s.moveA = s.thumbRest - r > (s.moveA ? 0.1 : 0.2)
        }
        // B/Y: esticar o mindinho. Grip: esticar o dedo do meio
        if let tip = j[20] { s.moveB = simd_distance(wrist, tip) / palm > (s.moveB ? 1.45 : 1.65) }
        if let tip = j[12] { s.moveGrip = simd_distance(wrist, tip) / palm > (s.moveGrip ? 1.55 : 1.75) }

        if (s.moveA && !wasA) || (s.moveB && !wasB) || (s.moveTrigger > 0.6 && !wasTrigger) { clicks += 1 }
    }

    // a bolinha manda na posicao; chamado a cada quadro da camera
    mutating func move(hand h: Int, ball: simd_float3, pose: simd_float4x4) {
        let now = CACurrentMediaTime()
        var s = hands[h]
        // sem a mao visivel ha um tempo: aponta para onde a cabeca aponta e solta tudo
        if now - s.fingersAt > 0.4 {
            s.rot = simd_slerp(s.rot, simd_quatf(pose), 0.15)
            s.moveA = false; s.moveB = false; s.moveTrigger = 0
        }
        if let gyro = PSLink.rotation(h) { s.rot = gyro }
        // a mao fica ~10 cm atras da bolinha
        let p = ball + s.rot.act(simd_float3(0, 0, 0.1))
        let dt = now - (s.history.last?.t ?? 0)
        if dt > 0.2 { s.history = []; s.velocity = .zero }
        s.history.append((p, now))
        s.history.removeAll { now - $0.t > 0.12 }
        if let first = s.history.first, now - first.t > 0.02 {
            s.velocity += ((p - first.p) / Float(now - first.t) - s.velocity) * 0.7
        }
        let out = Self.reached(p, h, pose)
        s.pos = p
        s.out = out
        s.offset = out - p
        let local = pose.inverse * simd_float4(p.x, p.y, p.z, 1)
        s.local = simd_float3(local.x, local.y, local.z)
        s.spin = PSLink.rotation(h) != nil ? PSLink.spin(h) : .zero
        s.stamp = now
        s.fist = s.moveGrip

        var buttons: UInt32 = 0
        if s.moveA { buttons |= h == 0 ? 0x100 : 0x1 }
        if s.moveB { buttons |= h == 0 ? 0x200 : 0x2 }
        if h == 0 { buttons |= menuBit }
        s.buttons = buttons
        s.trigger = s.moveTrigger

        let q = s.rot.vector, v = s.velocity * Cfg.reach
        kl_ovrp_set_hand_motion(Int32(h), out.x, out.y + Cfg.height, out.z,
                                q.x, q.y, q.z, q.w, v.x, v.y, v.z, s.spin.x, s.spin.y, s.spin.z)
        TouchInput.send(Int32(h), buttons, buttons, s.moveTrigger, s.moveGrip ? 1 : 0, 0, 0)
        hands[h] = s
    }

    // so o giroscopio: a direcao vem do Move e a posicao e estimada (ombro, cotovelo, antebraco)
    mutating func aim(hand h: Int, rotation: simd_quatf, pose: simd_float4x4) {
        let now = CACurrentMediaTime()
        var s = hands[h]
        let head = simd_float3(pose.columns.3.x, pose.columns.3.y, pose.columns.3.z)
        var right = simd_float3(pose.columns.0.x, 0, pose.columns.0.z)
        right = simd_length(right) > 0.1 ? simd_normalize(right) : simd_float3(1, 0, 0)
        let ahead = simd_cross(simd_float3(0, 1, 0), right)
        let elbow = head + right * (h == 0 ? -0.2 : 0.2) + simd_float3(0, -0.4, 0) + ahead * 0.08
        let p = elbow + rotation.act(simd_float3(0, 0, -0.32))

        let dt = now - (s.history.last?.t ?? 0)
        if dt > 0.2 { s.history = []; s.velocity = .zero }
        s.history.append((p, now))
        s.history.removeAll { now - $0.t > 0.12 }
        if let first = s.history.first, now - first.t > 0.02 {
            s.velocity += ((p - first.p) / Float(now - first.t) - s.velocity) * 0.7
        }
        s.rot = rotation
        s.pos = p
        s.out = p
        s.offset = .zero
        s.spin = PSLink.spin(h)
        s.stamp = now
        s.fist = (PSLink.input(h)?.grip ?? 0) > 0.5

        let q = rotation.vector, v = s.velocity, a = s.spin
        kl_ovrp_set_hand_motion(Int32(h), p.x, p.y + Cfg.height, p.z, q.x, q.y, q.z, q.w, v.x, v.y, v.z, a.x, a.y, a.z)
        // os botoes do PS4 entram no TouchInput
        TouchInput.send(Int32(h), h == 0 ? menuBit : 0, 0, 0, 0, 0, 0)
        hands[h] = s
    }

    // alcance: escala a partir da cabeca + ganho extra quando o braco estica (tecnica Go-Go)
    private static func reached(_ p: simd_float3, _ h: Int, _ pose: simd_float4x4) -> simd_float3 {
        let head = simd_float3(pose.columns.3.x, pose.columns.3.y, pose.columns.3.z)
        let right = simd_float3(pose.columns.0.x, pose.columns.0.y, pose.columns.0.z)
        let shoulder = head + right * (h == 0 ? -0.17 : 0.17) + simd_float3(0, -0.22, 0)
        let d = p - shoulder
        let r = simd_length(d)
        let extra = max(0, r - 0.32) * Cfg.boost
        let stretched = r > 0.001 ? shoulder + d * ((r + extra) / r) : p
        return head + (stretched - head) * Cfg.reach
    }

    // entre uma deteccao e outra: move o controle a 60 Hz com a velocidade atual
    func tick() {
        guard Cfg.predict else { return }
        let now = CACurrentMediaTime()
        for h in 0..<2 {
            let s = hands[h]
            let age = now - s.stamp
            guard let out = s.out, age > 0.008, age < 0.06, simd_length(s.velocity) > 0.15 else { continue }
            let v = s.velocity * Cfg.reach, a = s.spin, q = s.rot.vector
            let p = out + v * Float(age)
            kl_ovrp_set_hand_motion(Int32(h), p.x, p.y + Cfg.height, p.z,
                                    q.x, q.y, q.z, q.w, v.x, v.y, v.z, a.x, a.y, a.z)
        }
    }

    // camera perdeu a mao: desliza com a ultima velocidade e depois acompanha a cabeca
    mutating func coast(hand h: Int, pose: simd_float4x4, gone: Double) {
        if holding[h] { return }
        guard let pos = hands[h].pos else { return }
        var s = hands[h]
        var p: simd_float3
        if gone < 0.25 {
            let t = Float(gone)
            p = pos + s.velocity * (t - 2 * t * t)
            let l = pose.inverse * simd_float4(p.x, p.y, p.z, 1)
            s.local = simd_float3(l.x, l.y, l.z)
        } else {
            let w = pose * simd_float4(s.local.x, s.local.y, s.local.z, 1)
            p = simd_float3(w.x, w.y, w.z)
            s.velocity = .zero
            s.history = []
        }
        let out = Self.reached(p, h, pose)
        s.out = out
        let q = s.rot.vector, v = s.velocity
        kl_ovrp_set_hand_motion(Int32(h), out.x, out.y + Cfg.height, out.z,
                                q.x, q.y, q.z, q.w, v.x, v.y, v.z, 0, 0, 0)
        // o grip fica (nao larga o objeto); botoes e gatilho soltam logo
        let keep = gone < 0.25
        let bits = (keep ? s.buttons : 0) | (h == 0 ? menuBit : 0)
        TouchInput.send(Int32(h), bits, bits, keep ? s.trigger : 0, s.grip ? 1 : 0, 0, 0)
        hands[h] = s
    }

    mutating func lost(_ h: Int) {
        if holding[h] { return }
        let rot = hands[h].rot
        let latched = hands[h].latched
        hands[h] = Hand()
        hands[h].rot = rot
        hands[h].latched = latched      // no "pegar alternado", sumir da camera nao solta
        if h == 0 { gestureMenu = false }
        let bits = h == 0 ? menuBit : 0
        TouchInput.send(Int32(h), bits, bits, 0, hands[h].grip ? 1 : 0, 0, 0)
    }
}
