import Network
import QuartzCore
import simd

// Recebe do homebrew MoveHub (PS4) os botoes do PS Move / Navigation / DualShock.
// Formato do pacote: ps4/MoveHub/src/main.c. Tudo roda na fila principal.
enum PSLink {
    private struct Move {
        var ok = false, trigger: Float = 0, buttons: UInt16 = 0
        var gyro = simd_float3(0, 0, 0)     // eixos do aparelho
        var acc = simd_float3(0, 0, 0)
        var bias = simd_float3(0, 0, 0)     // desvio do giroscopio, medido parado
        var spin = simd_float3(0, 0, 0)     // rad/s, eixos do app
    }
    private struct Pad {
        var ok = false, l2: Float = 0, r2: Float = 0, buttons: UInt32 = 0
        var left = SIMD2<Float>(0, 0), right = SIMD2<Float>(0, 0)
    }
    typealias Input = (buttons: UInt32, trigger: Float, grip: Float, stick: SIMD2<Float>?)

    private static var moves = [Move(), Move()]
    private static var ds4 = Pad(), nav = Pad()
    private static var turn = [simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)]
    private static var connection: NWConnection?
    private static var host = ""
    private static var received = 0.0, sent = 0.0
    static var wantsRecenter = false
    static var balls: [simd_float3?] = [nil, nil]   // ciano, magenta: em relacao a cabeca

    // calibracao: 0 = nao esta calibrando, 1 = Move reto para a frente, 2 = apontando para cima
    static var step = 0
    static var captured = false             // para vibrar quando aceitar uma pose
    private static var upPose = simd_float3(0, 0, 0)
    // linhas: direita, cima e tras do app, escritos nos eixos do aparelho; e o valor de 1 g
    private static var axes: (r: simd_float3, u: simd_float3, b: simd_float3, g: Float)? = load()

    static var calibrated: Bool { axes != nil }

    private static func load() -> (r: simd_float3, u: simd_float3, b: simd_float3, g: Float)? {
        guard let v = UserDefaults.standard.array(forKey: "moveAxes") as? [Double], v.count == 10 else { return nil }
        let f = v.map { Float($0) }
        return (simd_float3(f[0], f[1], f[2]), simd_float3(f[3], f[4], f[5]), simd_float3(f[6], f[7], f[8]), f[9])
    }

    private static func capture(_ acc: simd_float3) {
        let g = simd_length(acc)
        guard g > 0.01 else { return }
        if step == 1 {
            upPose = acc
            step = 2
        } else {
            let up = simd_normalize(upPose)
            let a = simd_normalize(acc)
            guard abs(simd_dot(a, up)) < 0.5 else { return }    // nao apontou para cima: tente de novo
            let forward = simd_normalize(a - up * simd_dot(a, up))
            let right = simd_cross(forward, up)
            let back = -forward
            let value = (simd_length(upPose) + g) / 2
            axes = (right, up, back, value)
            let all = [right.x, right.y, right.z, up.x, up.y, up.z, back.x, back.y, back.z, value]
            UserDefaults.standard.set(all.map { Double($0) }, forKey: "moveAxes")
            step = 0
            turn = turn.map { _ in simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        }
        captured = true
    }

    // giro integrado, com a inclinacao corrigida pela gravidade
    private static func fuse(_ i: Int, dt: Float) {
        guard let m = axes, moves[i].ok else { return }
        func app(_ v: simd_float3) -> simd_float3 { simd_float3(simd_dot(v, m.r), simd_dot(v, m.u), simd_dot(v, m.b)) }
        let g = simd_length(moves[i].acc) / m.g
        let still = simd_length(moves[i].gyro - moves[i].bias) < 0.08 && abs(g - 1) < 0.04
        if still { moves[i].bias += (moves[i].gyro - moves[i].bias) * 0.02 }
        let w = app(moves[i].gyro - moves[i].bias)
        moves[i].spin = w
        let speed = simd_length(w)
        if speed > 0.01 && speed < 60 { turn[i] = turn[i] * simd_quatf(angle: speed * dt, axis: w / speed) }
        // parado ou quase (so a gravidade): puxa devagar o "para cima" para o lugar certo
        if abs(g - 1) < 0.15 {
            let measured = turn[i].act(simd_normalize(app(moves[i].acc)))
            let axis = simd_cross(measured, simd_float3(0, 1, 0))
            let n = simd_length(axis)
            if n > 0.001 {
                let angle = atan2(n, measured.y) * (speed < 0.5 ? 0.04 : 0.01)
                turn[i] = simd_quatf(angle: angle, axis: axis / n) * turn[i]
            }
        }
        turn[i] = simd_normalize(turn[i])
    }

    static var active: Bool { CACurrentMediaTime() - received < 0.5 }
    private static var cyanHand: Int { Cfg.b("moveLeft", false) ? 0 : 1 }
    private static func index(_ h: Int) -> Int { h == cyanHand ? 0 : 1 }

    // chamar a cada quadro: conecta, e avisa o PS4 que estamos aqui (com a vibracao)
    static func tick() {
        let ip = (UserDefaults.standard.string(forKey: "ps4ip") ?? "").trimmingCharacters(in: .whitespaces)
        if ip != host || connection?.state == .cancelled {
            connection?.cancel()
            connection = nil
            host = ip
            if !ip.isEmpty { open(ip) }
        }
        let now = CACurrentMediaTime()
        guard let c = connection, now - sent > 0.05 else { return }
        sent = now
        var hello = Data("QMH1".utf8)
        for i in 0..<2 {
            let hand = i == 0 ? cyanHand : 1 - cyanHand
            hello.append(UInt8(max(0, min(1, Haptics.levels[hand])) * 255))
        }
        for p in balls {       // para a TV mostrar onde o Move esta
            hello.append(p == nil ? 0 : 1)
            var v = [p?.x ?? 0, p?.y ?? 0, p?.z ?? 0]
            v.withUnsafeMutableBytes { hello.append(contentsOf: $0) }
        }
        c.send(content: hello, completion: .idempotent)
    }

    private static func open(_ ip: String) {
        let c = NWConnection(host: NWEndpoint.Host(ip), port: 9123, using: .udp)
        c.stateUpdateHandler = { state in
            if case .failed = state { c.cancel() }
        }
        c.start(queue: .main)
        connection = c
        receive(c)
    }

    private static func receive(_ c: NWConnection) {
        c.receiveMessage { data, _, _, error in
            if let data, data.count >= 88 { parse(data) }
            if connection === c {
                // PS4 ainda fechado gera erro: tenta de novo daqui a pouco
                if error == nil { receive(c) }
                else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if connection === c { receive(c) } } }
            }
        }
    }

    private static func parse(_ d: Data) {
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard raw.loadUnaligned(as: UInt32.self) == 0x3156_4D51 else { return }   // "QMV1"
            let now = CACurrentMediaTime()
            let dt = Float(min(now - received, 0.05))
            received = now
            for i in 0..<2 {
                let o = 8 + i * 28
                let old = moves[i].buttons
                moves[i].ok = raw[o] != 0
                moves[i].trigger = Float(raw[o + 1]) / 255
                moves[i].buttons = raw.loadUnaligned(fromByteOffset: o + 2, as: UInt16.self)
                let f = { (n: Int) in raw.loadUnaligned(fromByteOffset: o + 16 + n * 4, as: Float.self) }
                moves[i].gyro = simd_float3(f(0), f(1), f(2))
                moves[i].acc = simd_float3(f(-3), f(-2), f(-1))
                // Select: confirma a pose da calibracao; fora dela, recentraliza
                if moves[i].ok && moves[i].buttons & 0x01 != 0 && old & 0x01 == 0 {
                    if step > 0 {
                        capture(moves[i].acc)
                    } else {
                        wantsRecenter = true
                        turn = turn.map { _ in simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
                    }
                }
                fuse(i, dt: dt)
            }
            for i in 0..<2 {
                let o = 64 + i * 12
                func axis(_ n: Int) -> Float {
                    let v = (Float(raw[o + n]) - 128) / 127
                    return abs(v) < 0.18 ? 0 : max(-1, min(1, v))
                }
                var p = Pad()
                p.ok = raw[o] != 0
                p.l2 = Float(raw[o + 2]) / 255
                p.r2 = Float(raw[o + 3]) / 255
                p.buttons = raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self)
                p.left = SIMD2(axis(8), -axis(9))
                p.right = SIMD2(axis(10), -axis(11))
                if i == 0 { ds4 = p } else { nav = p }
            }
        }
    }

    // giro pelo sensor do Move (so depois de calibrado)
    static func rotation(_ h: Int) -> simd_quatf? {
        let i = index(h)
        return active && calibrated && step == 0 && Cfg.b("ps4gyro", true) && moves[i].ok ? turn[i] : nil
    }

    static func spin(_ h: Int) -> simd_float3 { turn[index(h)].act(moves[index(h)].spin) }

    static var menu: Bool {
        active && ((moves[0].ok && moves[0].buttons & 0x08 != 0) || (moves[1].ok && moves[1].buttons & 0x08 != 0)
            || (ds4.ok && ds4.buttons & 0x8 != 0))
    }

    static func input(_ h: Int) -> Input? {
        guard active else { return nil }
        let primary: UInt32 = h == 0 ? 0x100 : 0x1       // X / A
        let secondary: UInt32 = h == 0 ? 0x200 : 0x2     // Y / B
        let click: UInt32 = h == 0 ? 0x400 : 0x4
        var out: Input = (0, 0, 0, nil)
        var found = false

        let m = moves[index(h)]
        if m.ok {
            found = true
            out.trigger = m.trigger                      // T
            if m.buttons & 0x04 != 0 { out.grip = 1 }    // Move
            if m.buttons & 0x40 != 0 { out.buttons |= primary }     // Xis
            if m.buttons & 0x20 != 0 { out.buttons |= secondary }   // Circulo
            if m.buttons & 0x10 != 0 { out.buttons |= click }       // Triangulo
        }
        // Navigation: a mao que NAO e a do ciano
        if nav.ok && h != cyanHand {
            found = true
            out.stick = nav.left
            out.trigger = max(out.trigger, nav.l2)
            if nav.buttons & 0x400 != 0 { out.grip = 1 }             // L1
            if nav.buttons & 0x4000 != 0 { out.buttons |= primary }
            if nav.buttons & 0x2000 != 0 { out.buttons |= secondary }
            if nav.buttons & 0x2 != 0 { out.buttons |= click }       // L3
        }
        if ds4.ok {
            if out.stick == nil { out.stick = h == 0 ? ds4.left : ds4.right }
            if !found {
                out.trigger = h == 0 ? ds4.l2 : ds4.r2
                if ds4.buttons & (h == 0 ? 0x400 : 0x800) != 0 { out.grip = 1 }
                if ds4.buttons & (h == 0 ? 0x40 : 0x4000) != 0 { out.buttons |= primary }     // baixo / Xis
                if ds4.buttons & (h == 0 ? 0x20 : 0x2000) != 0 { out.buttons |= secondary }   // direita / Circulo
                if ds4.buttons & (h == 0 ? 0x2 : 0x4) != 0 { out.buttons |= click }
                found = true
            }
        }
        return found ? out : nil
    }

    static var status: String {
        guard !host.isEmpty else { return "" }
        if !active { return " | PS4 desconectado" }
        if step == 1 { return " | CAL 1/2: Move reto p/ frente, botoes p/ cima, Select" }
        if step == 2 { return " | CAL 2/2: bolinha p/ o teto, Select" }
        return " | PS4 conectado M\(moves.filter { $0.ok }.count)\(nav.ok ? "+nav" : "")\(ds4.ok ? "+ds4" : "")"
    }
}
