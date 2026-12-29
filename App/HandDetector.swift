import UIKit
import simd
import Vision
import QuartzCore
import CoreImage
#if canImport(MediaPipeTasksVision)
import MediaPipeTasksVision
#endif

// ordem dos 21 pontos (a mesma no Vision e no MediaPipe)
private let visionOrder: [VNHumanHandPoseObservation.JointName] = [
    .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
    .indexMCP, .indexPIP, .indexDIP, .indexTip,
    .middleMCP, .middlePIP, .middleDIP, .middleTip,
    .ringMCP, .ringPIP, .ringDIP, .ringTip,
    .littleMCP, .littlePIP, .littleDIP, .littleTip]

struct HandSample {
    var pts: [simd_float2?]          // pixels da imagem da camera, origem no topo
    var world: [simd_float3]? = nil  // metros, forma 3D da mao (so MediaPipe)
    var right: Bool
    var tracked = false              // so seguimento visual, sem deteccao nova

    var middle: simd_float2? { pts[9] }
    var palm: Float {
        guard let w = pts[0], let m = pts[9] else { return 0 }
        return simd_distance(w, m)
    }
    var valid: Bool { palm > 5 }
    func same(as o: HandSample) -> Bool {
        guard let a = middle, let b = o.middle else { return false }
        return simd_distance(a, b) < max(palm, o.palm) * 0.8
    }
}

// Varios metodos juntos:
//   1. MediaPipe Hand Landmarker (21 pontos + forma 3D)
//   2. Vision (Apple) na imagem inteira
//   3. Vision com zoom no lugar onde a mao estava (mao longe ou dificil)
//   4. seguimento visual (VNTrackObjectRequest) quando todos falham
// Usar somente na fila "hands".
final class HandDetector {
    // 0 = automatico, 1 = so MediaPipe, 2 = so Vision, 3 = fusao
    private var previous: CVPixelBuffer?
    // Fusao: o Vision roda em paralelo e so corrige o MediaPipe, sem segurar o fps
    private struct Correction { var anchor: simd_float2; var delta: [simd_float2?]; var time: Double }
    private let side = DispatchQueue(label: "vision", qos: .userInitiated)
    private let lock = NSLock()
    private var sideBusy = false
    private var corrections: [Correction] = []
    private var extras: (hands: [HandSample], time: Double) = ([], 0)
    private var searchCount = 0
    private(set) var milliseconds = 0.0
    #if canImport(MediaPipeTasksVision)
    private var landmarker: HandLandmarker?
    private var pool: CVPixelBufferPool?
    private let ci = CIContext()
    private var lastStamp = 0
    private var poolWidth = 0
    #endif

    private(set) var name = "Vision"

    init() {
        #if canImport(MediaPipeTasksVision)
        guard let path = Bundle.main.path(forResource: "hand_landmarker", ofType: "task") else { return }
        var options = HandLandmarkerOptions()
        options.baseOptions.modelAssetPath = path
        if Cfg.gpu { options.baseOptions.delegate = .GPU }
        options.runningMode = .video
        options.numHands = 2
        options.minHandDetectionConfidence = 0.4
        options.minHandPresenceConfidence = 0.4
        options.minTrackingConfidence = 0.4
        landmarker = try? HandLandmarker(options: options)
        if landmarker == nil {   // GPU recusou: volta para a CPU
            options.baseOptions.delegate = .CPU
            landmarker = try? HandLandmarker(options: options)
        }
        #endif
    }

    // hints: ultima posicao de cada mao vista ha pouco
    func detect(_ image: CVPixelBuffer, time: Double, hints: [HandSample]) -> [HandSample] {
        let start = CACurrentMediaTime()
        defer {
            previous = image
            milliseconds += ((CACurrentMediaTime() - start) * 1000 - milliseconds) * 0.2
        }
        let engine = Int(Cfg.f("engine", 0))
        let size = simd_float2(Float(CVPixelBufferGetWidth(image)), Float(CVPixelBufferGetHeight(image)))
        var found = engine == 2 ? [] : mediaPipe(image, time: time, size: size)
        let hasMP = available
        name = !hasMP || engine == 2 ? "Vision" : engine == 3 ? "Fusao" : engine == 1 ? "MediaPipe" : "Auto"
        if engine == 1 && hasMP { return found }

        if engine == 3 && hasMP { fuse(&found, image: image, size: size, time: time) }
        if engine == 2 || !hasMP {
            merge(&found, vision(image, size: size, roi: nil))
        } else if found.isEmpty {
            // procurando as maos: o Vision ajuda so a cada 3 quadros
            searchCount += 1
            if searchCount % 3 == 0 { merge(&found, vision(image, size: size, roi: nil)) }
        }
        // zoom onde faltou uma mao
        for hint in hints where found.count < 2 && !found.contains(where: { $0.same(as: hint) }) {
            if let roi = region(hint, size) { merge(&found, vision(image, size: size, roi: roi)) }
        }
        // ultimo recurso: segue a imagem da mao do quadro anterior
        for hint in hints where found.count < 2 && !found.contains(where: { $0.same(as: hint) }) {
            if let t = follow(hint, to: image, size: size) { found.append(t) }
        }
        return found
    }

    private var available: Bool {
        #if canImport(MediaPipeTasksVision)
        return landmarker != nil
        #else
        return false
        #endif
    }

    private func fuse(_ found: inout [HandSample], image: CVPixelBuffer, size: simd_float2, time: Double) {
        let raw = found
        lock.lock()
        let fixes = corrections, extra = extras
        let start = !sideBusy && ProcessInfo.processInfo.thermalState.rawValue < 2   // quente: pausa
        if start { sideBusy = true }
        lock.unlock()

        for i in found.indices {
            guard let m = found[i].middle,
                  let fix = fixes.first(where: { time - $0.time < 0.2 && simd_distance($0.anchor, m) < found[i].palm * 1.5 })
            else { continue }
            for j in 0..<21 {
                if let p = found[i].pts[j], let d = fix.delta[j] { found[i].pts[j] = p + d * 0.35 }
            }
        }
        // mao que so o Vision viu
        if time - extra.time < 0.1 { for e in extra.hands { merge(&found, [e]) } }

        guard start else { return }
        side.async { [weak self] in
            guard let self else { return }
            let seen = self.vision(image, size: size, roi: nil)
            var fresh: [Correction] = []
            var only: [HandSample] = []
            for v in seen {
                guard let mp = raw.first(where: { $0.same(as: v) }), let anchor = mp.middle else {
                    only.append(v)
                    continue
                }
                let delta: [simd_float2?] = (0..<21).map { j -> simd_float2? in
                    guard let a = mp.pts[j], let b = v.pts[j], simd_distance(a, b) < mp.palm * 0.5 else { return nil }
                    return b - a
                }
                fresh.append(Correction(anchor: anchor, delta: delta, time: time))
            }
            self.lock.lock()
            self.corrections = fresh
            self.extras = (only, time)
            self.sideBusy = false
            self.lock.unlock()
        }
    }

    private func merge(_ found: inout [HandSample], _ extra: [HandSample]) {
        for e in extra {
            if let i = found.firstIndex(where: { $0.same(as: e) }) {
                for j in 0..<21 {
                    if let a = found[i].pts[j], let b = e.pts[j] { found[i].pts[j] = a * 0.65 + b * 0.35 }
                }
            } else if found.count < 2 {
                found.append(e)
            }
        }
    }

    private func vision(_ image: CVPixelBuffer, size: simd_float2, roi: CGRect?) -> [HandSample] {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = roi == nil ? 2 : 1
        if let roi { request.regionOfInterest = roi }
        try? VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform([request])
        let area = roi ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return (request.results ?? []).compactMap { obs -> HandSample? in
            guard let all = try? obs.recognizedPoints(.all) else { return nil }
            let pts: [simd_float2?] = visionOrder.map { j -> simd_float2? in
                guard let p = all[j], p.confidence > 0.3 else { return nil }
                let x = area.minX + p.location.x * area.width
                let y = area.minY + p.location.y * area.height
                return simd_float2(Float(x) * size.x, Float(1 - y) * size.y)
            }
            let s = HandSample(pts: pts, right: obs.chirality == .right)
            return s.valid ? s : nil
        }
    }

    private func mediaPipe(_ image: CVPixelBuffer, time: Double, size: simd_float2) -> [HandSample] {
        #if canImport(MediaPipeTasksVision)
        guard let landmarker, let bgra = convert(image) else { return [] }
        lastStamp = max(lastStamp + 1, Int(time * 1000))
        guard let mp = try? MPImage(pixelBuffer: bgra),
              let result = try? landmarker.detect(videoFrame: mp, timestampInMilliseconds: lastStamp)
        else { return [] }
        return result.landmarks.enumerated().compactMap { item -> HandSample? in
            let i = item.offset, marks = item.element
            guard marks.count == 21 else { return nil }
            // na API Tasks o rotulo ja e o da mao da pessoa (imagem sem espelho)
            let right = result.handedness.indices.contains(i)
                && result.handedness[i].first?.categoryName == "Right"
            var s = HandSample(pts: marks.map { simd_float2($0.x, $0.y) * size }, right: right)
            if result.worldLandmarks.indices.contains(i), result.worldLandmarks[i].count == 21 {
                s.world = result.worldLandmarks[i].map { simd_float3($0.x, $0.y, $0.z) }
            }
            return s.valid ? s : nil
        }
        #else
        return []
        #endif
    }

    #if canImport(MediaPipeTasksVision)
    // o MediaPipe quer BGRA; o ARKit entrega YUV (reduzido; maior = dedos mais precisos)
    private func convert(_ image: CVPixelBuffer) -> CVPixelBuffer? {
        let w = Int(Cfg.f("trackWidth", 960))
        let scale = CGFloat(w) / CGFloat(CVPixelBufferGetWidth(image))
        let h = Int(CGFloat(CVPixelBufferGetHeight(image)) * scale)
        if pool == nil || poolWidth != w {
            poolWidth = w
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        }
        var out: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) }
        guard let out else { return nil }
        ci.render(CIImage(cvPixelBuffer: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale)), to: out)
        return out
    }
    #endif

    // caixa normalizada (origem embaixo) em volta da mao, com folga
    private func box(_ s: HandSample, _ size: simd_float2, pad: Float) -> CGRect? {
        let p = s.pts.compactMap { $0 }
        guard let first = p.first else { return nil }
        var lo = first, hi = first
        for q in p { lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let half = (hi - lo) * 0.5 * pad, c = (hi + lo) * 0.5
        let r = CGRect(x: CGFloat((c.x - half.x) / size.x), y: CGFloat(1 - (c.y + half.y) / size.y),
                       width: CGFloat(2 * half.x / size.x), height: CGFloat(2 * half.y / size.y))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return r.width > 0.02 && r.height > 0.02 ? r : nil
    }

    private func region(_ s: HandSample, _ size: simd_float2) -> CGRect? { box(s, size, pad: 2.2) }

    private func follow(_ hint: HandSample, to image: CVPixelBuffer, size: simd_float2) -> HandSample? {
        guard let previous, let start = box(hint, size, pad: 1.1) else { return nil }
        let request = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: start))
        request.trackingLevel = .fast
        let sequence = VNSequenceRequestHandler()
        try? sequence.perform([request], on: previous)
        try? sequence.perform([request], on: image)
        guard let now = request.results?.first as? VNDetectedObjectObservation, now.confidence > 0.5 else { return nil }
        let move = simd_float2(Float(now.boundingBox.midX - start.midX) * size.x,
                               -Float(now.boundingBox.midY - start.midY) * size.y)
        var s = hint
        s.pts = hint.pts.map { p in p.map { $0 + move } }
        s.tracked = true
        return s
    }
}
