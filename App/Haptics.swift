import Foundation
import CoreHaptics
import UIKit

// a vibracao que o jogo pede nos controles sai no motor do iPhone
final class Haptics {
    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var playing = false
    static var levels: [Float] = [0, 0]    // vai tambem para o Move, pelo PS4
    private let impact = UIImpactFeedbackGenerator(style: .light)

    func tap() {
        if Cfg.clickHaptic { impact.impactOccurred() }
    }

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        engine = try? CHHapticEngine()
        engine?.resetHandler = { [weak self] in
            DispatchQueue.main.async { self?.player = nil; self?.playing = false }
        }
        engine?.stoppedHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.player = nil; self?.playing = false }
        }
    }

    // chamar uma vez por quadro: o Klepton entrega um nivel, nao um evento
    func poll() {
        var level: Float = 0
        for h: Int32 in 0..<2 {
            var amp: Float = 0, seconds: Float = 0
            let on = kl_ovrp_haptics_pull(h, &amp, &seconds) != 0
            Haptics.levels[Int(h)] = on ? amp : 0
            if on { level = max(level, amp) }
        }
        set(Cfg.haptics ? level : 0)
    }

    private func set(_ level: Float) {
        guard let engine else { return }
        if level <= 0 {
            if playing { try? player?.stop(atTime: 0); playing = false }
            return
        }
        do {
            if player == nil {
                try engine.start()
                let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)],
                    relativeTime: 0, duration: 30)
                player = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
                player?.loopEnabled = true
            }
            if !playing { try player?.start(atTime: 0); playing = true }
            try player?.sendParameters([CHHapticDynamicParameter(
                parameterID: .hapticIntensityControl, value: min(level, 1), relativeTime: 0)], atTime: 0)
        } catch {
            player = nil
            playing = false
        }
    }
}
