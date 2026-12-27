import SwiftUI

// ajustes salvos; lidos pelo tracking e pelos controles
enum Cfg {
    static func f(_ key: String, _ def: Float) -> Float {
        (UserDefaults.standard.object(forKey: key) as? NSNumber)?.floatValue ?? def
    }
    static func b(_ key: String, _ def: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? def
    }
    static var gpu: Bool { b("gpu", false) }
    static var clickHaptic: Bool { b("clickHaptic", true) }
    static var boost: Float { f("boost", 0.8) }
    static var coast: Float { f("coast", 1.2) }
    static var height: Float { f("height", 1.6) }
    static var reach: Float { f("reach", 1) }
    static var stickRange: Float { f("stickRange", 0.08) }
    static var handSize: Float { f("handSize", 1) }
    static var smoothing: Float { f("smoothing", 0.5) }
    static var predict: Bool { b("predict", true) }
    static var haptics: Bool { b("haptics", true) }
    static var hud: Bool { b("hud", true) }
}

struct SettingsView: View {
    @AppStorage("engine") private var engine = 0.0
    @AppStorage("gpu") private var gpu = false
    @AppStorage("clickHaptic") private var clickHaptic = true
    @AppStorage("eyeScale") private var eyeScale = 1.0
    @AppStorage("msaa") private var msaa = 4.0
    @AppStorage("boost") private var boost = 0.8
    @AppStorage("coast") private var coast = 1.2
    @AppStorage("height") private var height = 1.6
    @AppStorage("reach") private var reach = 1.0
    @AppStorage("stickRange") private var stickRange = 0.08
    @AppStorage("handSize") private var handSize = 1.0
    @AppStorage("smoothing") private var smoothing = 0.5
    @AppStorage("predict") private var predict = true
    @AppStorage("haptics") private var haptics = true
    @AppStorage("hud") private var hud = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Rastreamento", selection: $engine) {
                Text("Auto").tag(0.0)
                Text("MediaPipe").tag(1.0)
                Text("Vision").tag(2.0)
                Text("Fusão").tag(3.0)
            }
            .pickerStyle(.segmented)
            Toggle("MediaPipe na GPU (vale ao reabrir o teste)", isOn: $gpu)
            Toggle("Vibrar ao apertar botão", isOn: $clickHaptic)
            row("Resolução do jogo (reabra o app)", $eyeScale, 0.5...1.3)
            Picker("Anti-serrilhado", selection: $msaa) {
                Text("Sem").tag(1.0)
                Text("2x").tag(2.0)
                Text("4x").tag(4.0)
            }
            .pickerStyle(.segmented)
            row("Alcance extra ao esticar", $boost, 0...3)
            row("Manter mão fora da câmera (s)", $coast, 0.3...3)
            row("Altura dos olhos (m)", $height, 0.8...2.1)
            row("Alcance do braço", $reach, 1.0...1.8)
            row("Curso do analógico (m)", $stickRange, 0.04...0.15)
            row("Tamanho da mão", $handSize, 0.8...1.2)
            row("Suavização", $smoothing, 0...1)
            Toggle("Previsão de movimento", isOn: $predict)
            Toggle("Vibração", isOn: $haptics)
            Toggle("Status na tela", isOn: $hud)
            Text("""
            Polegar+indicador: gatilho | punho: grip
            Punho com polegar levantado: dobre o indicador para atirar
            Polegar+médio: X/A | polegar+mindinho: Y/B
            Polegar+anelar e arrastar: analógico | toque rápido: clique
            Palma esquerda para você + pinça (0,5 s): Menu
            Palma direita para você + pinça (1 s): recentralizar
            """).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 460)
    }

    private func row(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(title): \(value.wrappedValue, specifier: "%.2f")").font(.footnote)
            Slider(value: value, in: range)
        }
    }
}
