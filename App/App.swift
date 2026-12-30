import SwiftUI
import ARKit
import AVFoundation
import SceneKit

struct Root: UIViewControllerRepresentable {
    var game = false
    func makeUIViewController(context: Context) -> VRController {
        let vc = VRController()
        vc.game = game
        return vc
    }
    func updateUIViewController(_ vc: VRController, context: Context) {}
}

final class VRController: UIViewController, ARSessionDelegate {
    var game = false
    private var filters = [[OneEuro]](repeating: [OneEuro](repeating: OneEuro(), count: 21), count: 2)
    private var seenAt: [Double] = [0, 0]
    private var realAt: [Double] = [0, 0]             // ultima deteccao de verdade
    private var recent: [HandSample?] = [nil, nil]
    private var roots = [OneEuro(), OneEuro()]
    private let detector = HandDetector()             // so usado na fila "hands"
    private var engineName = ""
    private var milliseconds = 0
    private var clicks = 0
    private let session = ARSession()
    private var controllers = HandControllers()
    private let scene = SCNScene()
    private let head = SCNNode()
    private var eyes: [SCNView] = []
    private let paint = SCNNode()
    private var joints: [[SCNNode]] = []
    private var depth: [Float] = [0.4, 0.4]
    private var last: [simd_float3?] = [nil, nil]
    private let colors: [UIColor] = [.cyan, .magenta]
    private let queue = DispatchQueue(label: "hands")
    private var busy = false
    private var labels = [UILabel(), UILabel()]
    private let haptics = Haptics()
    private var toys: Toys?
    private var move = MoveBall()
    private var psWasActive = false
    private var walkUntil: Double = 0
    private var breakFrom: Double = 0
    private var pauseUntil: Double = 0
    private var moveNodes: [SCNNode] = []
    private var handScale: [Float] = [1, 1]           // o LiDAR calibra
    private var skeletons = [Skeleton(), Skeleton()]
    private var centers: [simd_float3?] = [nil, nil]  // palma no quadro anterior
    private var speeds = [simd_float2(0, 0), simd_float2(0, 0)]   // pixels por segundo
    private var jumps = [0, 0]                        // saltos impossiveis seguidos
    private var wrongSide = [0, 0]
    private var palmsSince: Double?
    private var palmsDone = false
    private typealias Held = (p: simd_float3, t: Double)
    private var held = [[Held?]](repeating: [Held?](repeating: nil, count: 21), count: 2)
    private var lastFrame: Double = 0
    private var batteryAt: Double = 0
    private var tracking = ""
    private var frames = 0, detections = 0
    private var since = CACurrentMediaTime()

    override func viewDidLoad() {
        super.viewDidLoad()
        UIApplication.shared.isIdleTimerDisabled = true
        scene.background.contents = UIColor(white: 0.06, alpha: 1)

        // chao em grade para sentir o 6DoF
        for i in -10...10 {
            for alongX in [true, false] {
                let box = SCNBox(width: alongX ? 10 : 0.01, height: 0.005,
                                 length: alongX ? 0.01 : 10, chamferRadius: 0)
                box.firstMaterial = material(.darkGray)
                let n = SCNNode(geometry: box)
                n.position = SCNVector3(alongX ? 0 : Float(i) * 0.5, -1.4, alongX ? Float(i) * 0.5 : 0)
                scene.rootNode.addChildNode(n)
            }
        }
        scene.rootNode.addChildNode(head)
        scene.rootNode.addChildNode(paint)

        for h in 0..<2 {
            joints.append((0..<21).map { _ in
                let s = SCNSphere(radius: 0.007)
                s.firstMaterial = material(colors[h])
                let n = SCNNode(geometry: s)
                n.isHidden = true
                scene.rootNode.addChildNode(n)
                return n
            })
        }

        // com passthrough no teste: camera atras, SceneKit transparente por cima
        let showRoom = !game && (Passthrough.setting > 0 || Surfaces.show)
        if showRoom {
            let c = CameraView(area: view.bounds)
            c.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(c)
            scene.background.contents = UIColor.clear
        }
        for offset: Float in game ? [] : [-0.032, 0.032] {
            let cam = SCNNode()
            cam.camera = SCNCamera()
            cam.camera?.fieldOfView = 80
            cam.camera?.zNear = 0.02
            cam.simdPosition = simd_float3(offset, 0, 0)
            head.addChildNode(cam)
            let v = SCNView()
            v.scene = scene
            v.pointOfView = cam
            v.rendersContinuously = true
            v.isPlaying = true
            if showRoom {
                v.backgroundColor = .clear
                v.isOpaque = false
            } else if UserDefaults.standard.bool(forKey: "lens") {
                v.technique = lensTechnique([
                    "passes": ["lens": ["draw": "DRAW_QUAD",
                        "metalVertexShader": "lensVertex", "metalFragmentShader": "lensFragment",
                        "inputs": ["colorSampler": "COLOR"], "outputs": ["color": "COLOR"]]],
                    "sequence": ["lens"]])
            }
            view.addSubview(v)
            eyes.append(v)
        }

        if game {
            let g = GameView(area: view.bounds)
            g.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(g)
        } else {
            toys = Toys(parent: scene.rootNode)
        }
        // um status por olho, por cima do jogo
        for l in labels {
            l.textColor = .green
            l.textAlignment = .center
            l.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
            l.isHidden = !Cfg.hud
            view.addSubview(l)
        }
        for h in 0..<2 {
            let ball = SCNSphere(radius: 0.023)
            ball.firstMaterial?.diffuse.contents = h == 0 ? UIColor.magenta : UIColor.cyan
            ball.firstMaterial?.lightingModel = .constant
            let n = SCNNode(geometry: ball)
            n.isHidden = true
            scene.rootNode.addChildNode(n)
            moveNodes.append(n)
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(clear)))
        let twice = UITapGestureRecognizer(target: self, action: #selector(recenter))
        twice.numberOfTapsRequired = 2
        view.addGestureRecognizer(twice)
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(holdMenu)))

        let peek = UITapGestureRecognizer(target: self, action: #selector(togglePassthrough))
        peek.numberOfTouchesRequired = 2
        view.addGestureRecognizer(peek)

        session.delegate = self
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
        }
        Surfaces.reset()
        if Surfaces.needed { config.planeDetection = [.horizontal, .vertical] }
        // o formato 4:3 ve mais em cima e embaixo: as maos saem menos do quadro
        func tall(_ f: ARConfiguration.VideoFormat) -> CGFloat { f.imageResolution.height / f.imageResolution.width }
        if let best = ARWorldTrackingConfiguration.supportedVideoFormats
            .filter({ $0.framesPerSecond >= 60 })
            .max(by: { (tall($0), -$0.imageResolution.width) < (tall($1), -$1.imageResolution.width) }) {
            config.videoFormat = best
        }
        session.run(config)
        // lanterna: no escuro o Vision perde as maos; liga depois que a camera comeca
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.torch(Cfg.b("torch", false)) }
    }

    private static func torch(_ on: Bool) {
        guard let camera = AVCaptureDevice.default(for: .video), camera.hasTorch,
              (try? camera.lockForConfiguration()) != nil else { return }
        if on { try? camera.setTorchModeOn(level: 0.4) } else { camera.torchMode = .off }
        camera.unlockForConfiguration()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width / 2, h = view.bounds.height
        if eyes.count == 2 {
        // sem lentes = tela normal: uma vista so, na tela inteira
        let flat = !Cfg.b("lens", true)
        eyes[0].frame = CGRect(x: 0, y: 0, width: flat ? view.bounds.width : w - 1, height: h)
        eyes[1].frame = CGRect(x: w + 1, y: 0, width: w - 1, height: h)
        eyes[1].isHidden = flat
        eyes[0].pointOfView?.simdPosition.x = flat ? 0 : -0.032
        }
        for (i, l) in labels.enumerated() {
            l.frame = CGRect(x: CGFloat(i) * w, y: h * 0.82, width: w, height: 16)
            if !Cfg.b("lens", true) { l.frame.size.width = view.bounds.width; l.isHidden = i == 1 }
        }
    }

    private func material(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        return m
    }

    @objc private func togglePassthrough() {
        Passthrough.toggled.toggle()
    }

    @objc private func clear() {
        paint.childNodes.forEach { $0.removeFromParentNode() }
        toys?.reset()
    }

    // toque duplo: a posicao e direcao atuais viram o centro
    @objc private func recenter() {
        guard let cam = session.currentFrame?.camera else { return }
        var t = simd_float4x4(simd_quatf(angle: cam.eulerAngles.y, axis: simd_float3(0, 1, 0)))
        t.columns.3 = cam.transform.columns.3
        session.setWorldOrigin(relativeTransform: t)
        Surfaces.reset()
        // o mundo mudou: esquece o historico antigo
        filters = [[OneEuro]](repeating: [OneEuro](repeating: OneEuro(), count: 21), count: 2)
        held = held.map { $0.map { _ in nil } }
        roots = [OneEuro(), OneEuro()]
        recent = [nil, nil]
        seenAt = [0, 0]
        last = [nil, nil]
        for h in 0..<2 { forget(h) }
    }

    // segurar o dedo: botao Menu do controle esquerdo
    @objc private func holdMenu(_ g: UILongPressGestureRecognizer) {
        controllers.menu = g.state == .began || g.state == .changed
        controllers.sendMenu()
    }

    private func forget(_ h: Int) {
        centers[h] = nil
        speeds[h] = .zero
        jumps[h] = 0
        wrongSide[h] = 0
        controllers.lost(h)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        Surfaces.update(frame)
        Passthrough.store(frame)
        head.simdTransform = frame.camera.transform
        controllers.head(frame.camera.transform)
        frames += 1
        let now = CACurrentMediaTime()
        if game { haptics.poll() }
        controllers.tick()
        swingWalk(now: now)
        for h in 0..<2 {
            let slot = h == (Cfg.b("moveLeft", false) ? 0 : 1) ? 0 : 1     // 0 = ciano
            var rel: simd_float3?
            if move.seen(h, now: now), let hit = move.hits[h] {
                let l = frame.camera.transform.inverse * simd_float4(hit.position.x, hit.position.y, hit.position.z, 1)
                rel = simd_float3(l.x, l.y, l.z)
            }
            PSLink.balls[slot] = rel
        }
        PSLink.tick()
        if PSLink.captured {
            PSLink.captured = false
            haptics.tap()
        }
        if PSLink.wantsRecenter {
            PSLink.wantsRecenter = false
            recenter()
        }
        if PSLink.active || psWasActive { TouchInput.refresh() }
        psWasActive = PSLink.active
        let gyroOnly = Cfg.b("gyroOnly", false)
        if MoveBall.on && !gyroOnly { move.update(frame, now: now) } else { move.clear() }
        for h in 0..<2 {
            let aim = gyroOnly ? PSLink.rotation(h) : nil
            let held = aim != nil || move.seen(h, now: now)
            if controllers.holding[h] && !held {
                controllers.holding[h] = false
                controllers.lost(h)
            }
            controllers.holding[h] = held
            moveNodes[h].isHidden = !held
            if let aim {
                controllers.aim(hand: h, rotation: aim, pose: frame.camera.transform)
                if let p = controllers.position(h) { moveNodes[h].simdPosition = p }
            } else if held, let hit = move.hits[h] {
                controllers.move(hand: h, ball: hit.position, pose: frame.camera.transform)
                moveNodes[h].simdPosition = hit.position + controllers.offset(h)
            }
        }
        toys?.step(controllers, dt: Float(min(max(frame.timestamp - lastFrame, 0), 0.05)))
        lastFrame = frame.timestamp
        if now - since >= 1 {
            switch frame.camera.trackingState {
            case .normal: tracking = ""
            case .limited(.insufficientFeatures): tracking = " | POUCA LUZ/TEXTURA"
            case .limited(.excessiveMotion): tracking = " | DEVAGAR"
            default: tracking = " | SEM 6DoF"
            }
            if ProcessInfo.processInfo.thermalState.rawValue >= 2 { tracking += " | ESQUENTANDO" }
            let e = now - seenAt[0] < 0.3 ? controllers.buttonName(0) : "--"
            let d = now - seenAt[1] < 0.3 ? controllers.buttonName(1) : "--"
            var balls = ""
            for h in 0..<2 where move.seen(h, now: now) {
                let eye = frame.camera.transform.columns.3
                let cm = move.hits[h].map { Int(simd_distance($0.position, simd_float3(eye.x, eye.y, eye.z)) * 100) } ?? 0
                balls += " | MOVE \(h == 0 ? "E" : "D") \(cm)cm"
            }
            // relogio, bateria e aviso de pausa
            let clock = DateFormatter()
            clock.dateFormat = "HH:mm"
            var extra = " | " + clock.string(from: Date())
            let level = UIDevice.current.batteryLevel
            if level >= 0 { extra += " \(Int(level * 100))%" }
            let minutes = Double(Cfg.f("breakMin", 0))
            if breakFrom == 0 { breakFrom = now }
            if minutes > 0 && now - breakFrom > minutes * 60 {
                breakFrom = now
                pauseUntil = now + 15
            }
            if now < pauseUntil {
                extra = " | HORA DE UMA PAUSA" + extra
                haptics.tap()
            }
            let text = "E \(e) | D \(d)\(balls)\(PSLink.status) | \(engineName) \(detections) fps \(milliseconds)ms\(tracking)\(Surfaces.looking())\(extra)"
            labels.forEach { $0.text = text }
            frames = 0; detections = 0; since = now
        }
        if now - batteryAt > 10 {
            batteryAt = now
            let device = UIDevice.current
            if device.batteryLevel >= 0 { kl_ovrp_set_battery_level(Int32(device.batteryLevel * 100)) }
            kl_ovrp_set_battery_charging(device.batteryState == .charging ? 1 : 0)
        }
        if busy { return }
        busy = true
        let image = frame.capturedImage
        let k = frame.camera.intrinsics
        let pose = frame.camera.transform
        let depthMap = frame.sceneDepth?.depthMap
        let captured = frame.timestamp
        let hints: [HandSample] = (0..<2).compactMap { now - realAt[$0] < 0.35 ? recent[$0] : nil }
        queue.async(qos: .userInteractive) { [weak self] in
            guard let self else { return }
            let found = self.detector.detect(image, time: captured, hints: hints)
            let name = self.detector.name
            let cost = Int(self.detector.milliseconds)
            let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            DispatchQueue.main.async {
                self.engineName = name
                self.milliseconds = cost
                self.apply(found, size: size, k: k, pose: pose, depthMap: depthMap, captured: captured)
                self.busy = false
            }
        }
    }

    // qual deteccao e qual mao: posicao anterior vale mais que o palpite de lado
    private func assign(_ found: [HandSample], now: Double) -> [(Int, HandSample)] {
        func cost(_ s: HandSample, _ h: Int) -> Float {
            let wrong = s.right != (h == 1)
            var c: Float = 0
            if now - seenAt[h] < 0.5, let old = recent[h]?.middle, let m = s.middle {
                // compara com onde a mao deveria estar agora, nao onde estava
                let guess = old + speeds[h] * Float(min(now - seenAt[h], 0.1))
                c += min(simd_distance(guess, m) / max(s.palm, 1), 6)
                if wrong { c += 0.8 }    // com historico, o lado pesa menos
            } else {
                c += 2
                if wrong { c += 1.5 }
            }
            return c
        }
        if found.count >= 2 {
            let straight = cost(found[0], 0) + cost(found[1], 1)
            let crossed = cost(found[0], 1) + cost(found[1], 0)
            return straight <= crossed ? [(0, found[0]), (1, found[1])] : [(1, found[0]), (0, found[1])]
        }
        return found.map { (cost($0, 0) <= cost($0, 1) ? 0 : 1, $0) }
    }

    private func apply(_ found: [HandSample], size: CGSize, k: simd_float3x3, pose: simd_float4x4,
                       depthMap: CVPixelBuffer?, captured: Double) {
        detections += 1
        var seen = [false, false]
        let now = CACurrentMediaTime()
        for (h, sample) in assign(found, now: now) {
            let pts = sample.pts
            guard let wrist = pts[0], let middle = pts[9] else { continue }
            let palm = simd_distance(wrist, middle)
            if palm < 5 { continue }
            // uma mao sozinha no lado errado por muito tempo: troca de controle
            wrongSide[h] = found.count == 1 && !sample.tracked && sample.right != (h == 1) ? wrongSide[h] + 1 : 0
            if wrongSide[h] > 20 {
                forget(h)
                recent[h] = nil
                seenAt[h] = 0
                continue
            }
            seen[h] = true
            if let old = recent[h]?.middle, now - seenAt[h] < 0.2 {
                speeds[h] = (middle - old) / Float(max(now - seenAt[h], 0.01))
            } else {
                speeds[h] = .zero
            }
            recent[h] = sample
            let dt = Float(now - seenAt[h])
            seenAt[h] = now
            if !sample.tracked { realAt[h] = now }

            // distancia da mao: forma 3D do MediaPipe, ou tamanho aparente; LiDAR manda quando existe
            let scale = handScale[h] * Cfg.handSize
            var estimates: [Float] = []
            for (a, b) in [(0, 9), (5, 17), (0, 5), (0, 17)] {
                guard let p = pts[a], let q = pts[b], simd_distance(p, q) > 5 else { continue }
                var metres: Float = a == 0 && b == 9 ? 0.09 : a == 5 ? 0.065 : 0.085
                if let w = sample.world { metres = simd_length(simd_float2(w[a].x - w[b].x, w[a].y - w[b].y)) }
                if metres > 0.02 { estimates.append(k[0][0] * metres / simd_distance(p, q)) }
            }
            estimates.sort()
            // sem forma 3D, a mao virada encurta as medidas: a menor distancia e a melhor
            let raw: Float? = estimates.isEmpty ? nil
                : sample.world == nil ? estimates[0] : estimates[estimates.count / 2]
            let measured = depthMap.flatMap { lidarDepth($0, (wrist + middle) / 2, size) }
            if let target0 = measured ?? raw.map({ $0 * scale }) {
                let target = min(max(target0, 0.12), 1.1)
                if dt > 0.3 {
                    depth[h] = target
                } else {
                    let jump = abs(target - depth[h])
                    let base: Float = measured == nil ? 0.15 : 0.35
                    depth[h] += (target - depth[h]) * min(base + jump * 4, 0.85)
                }
            }
            if let m = measured, let r = raw, !sample.tracked {
                let ratio = m / r
                if ratio > 0.7 && ratio < 1.4 { handScale[h] += (ratio - handScale[h]) * 0.03 }
            }

            func unproject(_ p: simd_float2, _ z: Float) -> simd_float3 {
                let c = simd_float4((p.x - k[2][0]) * z / k[0][0],
                                    -(p.y - k[2][1]) * z / k[1][1], -z, 1)
                let w = pose * c
                return simd_float3(w.x, w.y, w.z)
            }
            // cada dedo na sua profundidade quando ha forma 3D
            var rawPoints = [simd_float3?](repeating: nil, count: 21)
            for i in 0..<21 {
                guard let p = pts[i] else { continue }
                var z = depth[h]
                if let w = sample.world { z += (w[i].z - (w[0].z + w[9].z) / 2) * scale }
                rawPoints[i] = unproject(p, max(z, 0.08))
            }
            // filtra a palma (responde rapido) separada dos dedos (mais estaveis)
            let knuckles = [0, 5, 9, 17].compactMap { rawPoints[$0] }
            let center = knuckles.reduce(simd_float3(0, 0, 0), +) / Float(max(knuckles.count, 1))
            // salto impossivel (mais de 30 cm num quadro): ignora ate 2 vezes
            if let old = centers[h], dt < 0.12, simd_distance(old, center) > 0.3, jumps[h] < 2 {
                jumps[h] += 1
                continue
            }
            jumps[h] = 0
            centers[h] = center
            if sample.world != nil { skeletons[h].fix(&rawPoints) }
            let step = max(dt, 0.001)
            let root = roots[h].step(center, dt: step)
            var points = [simd_float3?](repeating: nil, count: 21)
            for i in 0..<21 {
                if let p = rawPoints[i] {
                    let q = root + filters[h][i].step(p - center, dt: step)
                    points[i] = q
                    held[h][i] = (q, now)
                } else if let old = held[h][i], now - old.t < 0.15 {
                    points[i] = old.p   // dedo escondido por um instante
                }
            }
            // palma virada para o rosto (sinal muda entre as maos)
            var facing = false
            if let a = pts[5], let b = pts[17] {
                let u = a - wrist, v = b - wrist
                let cross = (u.x * v.y - u.y * v.x) / (palm * palm)
                facing = h == 0 ? cross > 0.25 : cross < -0.25
            }
            controllers.update(hand: h, joints: points, pose: pose, palmFacing: facing,
                               age: CACurrentMediaTime() - captured)

            // no teste, desenha a mao onde o controle esta (com o alcance extra)
            let offset = controllers.offset(h)
            for i in 0..<21 {
                if let p = points[i] {
                    joints[h][i].simdPosition = p + offset
                    joints[h][i].isHidden = false
                } else {
                    joints[h][i].isHidden = true
                }
            }

            if !controllers.gripping(h), let t = points[4], let i = points[8],
               let w = points[0], let m = points[9],
               simd_distance(t, i) < simd_distance(w, m) * 0.3 {
                stroke(h, to: (t + i) / 2 + offset)
            } else {
                last[h] = nil
            }
        }
        // as duas palmas abertas para o rosto por 1 s: liga/desliga o passthrough
        if controllers.openPalm(0) && controllers.openPalm(1) {
            if palmsSince == nil { palmsSince = now }
            if !palmsDone && now - (palmsSince ?? now) > 1 {
                palmsDone = true
                togglePassthrough()
                haptics.tap()
            }
        } else {
            palmsSince = nil
            palmsDone = false
        }
        if controllers.clicks != clicks {
            clicks = controllers.clicks
            haptics.tap()
        }
        if controllers.wantsRecenter {
            controllers.wantsRecenter = false
            recenter()
            haptics.tap()
            return
        }
        // mao fora do quadro: continua por um tempo em vez de sumir
        for h in 0..<2 where !seen[h] {
            let gone = now - seenAt[h]
            if gone > Double(Cfg.coast) {
                joints[h].forEach { $0.isHidden = true }
                last[h] = nil
                recent[h] = nil
                forget(h)
            } else if gone > 0.08 {
                controllers.coast(hand: h, pose: pose, gone: gone)
            }
        }
    }

    // andar: balancar os dois bracos alternados empurra o analogico esquerdo
    private func swingWalk(now: Double) {
        var speed: Float = 0
        if Cfg.b("armWalk", false) && now - seenAt[0] < 0.15 && now - seenAt[1] < 0.15 {
            let a = controllers.velocity(0).y, b = controllers.velocity(1).y
            if a * b < 0 && min(abs(a), abs(b)) > 0.25 {
                speed = min((abs(a) + abs(b)) / 2, 1)
                walkUntil = now + 0.35
            }
        }
        let value = speed > 0 ? speed : (now < walkUntil ? TouchInput.walk : 0)
        if value != TouchInput.walk {
            TouchInput.walk = value
            TouchInput.refresh()
        }
    }

    private func stroke(_ h: Int, to point: simd_float3) {
        guard let from = last[h] else { last[h] = point; return }
        let length = simd_distance(from, point)
        if length < 0.005 { return }
        if length < 0.2 {
            let tube = SCNCylinder(radius: 0.006, height: CGFloat(length))
            tube.radialSegmentCount = 6
            tube.firstMaterial = material(colors[h])
            let n = SCNNode(geometry: tube)
            n.simdPosition = (from + point) / 2
            n.simdOrientation = simd_quatf(from: simd_float3(0, 1, 0), to: simd_normalize(point - from))
            paint.addChildNode(n)
            if paint.childNodes.count > 1500 { paint.childNodes.first?.removeFromParentNode() }
        }
        last[h] = point
    }
}
