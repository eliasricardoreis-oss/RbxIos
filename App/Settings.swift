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
    static var height: Float { Surfaces.floorHeight ?? f("height", 1.6) }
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
    @AppStorage("torch") private var torch = false
    @AppStorage("clickHaptic") private var clickHaptic = true
    @AppStorage("eyeScale") private var eyeScale = 1.0
    @AppStorage("msaa") private var msaa = 4.0
    @AppStorage("move") private var move = false
    @AppStorage("ps4ip") private var ps4ip = ""
    @AppStorage("ps4gyro") private var ps4gyro = true
    @State private var calibrating = false
    @AppStorage("gyroOnly") private var gyroOnly = false
    @AppStorage("moveLeft") private var moveLeft = false
    @AppStorage("moveSense") private var moveSense = 40.0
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
    @AppStorage("pt") private var passthrough = 0.0
    @AppStorage("ptOpacity") private var opacity = 0.6
    @AppStorage("ptKey") private var key = 0.0
    @AppStorage("ptTolerance") private var tolerance = 0.12
    @AppStorage("guard") private var boundary = 0.0
    @AppStorage("depth3d") private var depth3d = true
    @AppStorage("ipd") private var ipd = 0.063
    @AppStorage("surfaces") private var surfaces = false
    @AppStorage("autoFloor") private var autoFloor = true
    @AppStorage("wallWarn") private var wallWarn = true
    @AppStorage("quest3") private var quest3 = false
    @AppStorage("permissive") private var permissive = false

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
            Toggle("PS Move pela câmera (bolinha ciano)", isOn: $move)
            if move {
                Toggle("Ciano é a mão esquerda", isOn: $moveLeft)
                row("Exigência de cor (maior = menos falso)", $moveSense, 20...80)
                Text("Gatilho: dobrar o indicador | A/X: baixar o polegar | B/Y: esticar o mindinho | Grip: esticar o dedo do meio. Magenta = a outra mão.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            TextField("IP do PS4 (app MoveHub)", text: $ps4ip)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
            if !ps4ip.isEmpty {
                Toggle("Giro pelo sensor do Move", isOn: $ps4gyro)
                Toggle("Só giroscópio (não usa a câmera no Move)", isOn: $gyroOnly)
                Button("Calibrar giro") {
                    PSLink.step = 1
                    calibrating = true
                }
                if calibrating {
                    Text("Entre no modo teste. 1) Move reto para a frente, botões para cima: Select. 2) Bolinha apontando para o teto: Select. Vibra quando aceita.")
                        .font(.footnote)
                } else if !PSLink.calibrated {
                    Text("Sem calibrar, o giro vem da mão.").font(.footnote).foregroundStyle(.secondary)
                }
                Text("Ligue também o PS Move pela câmera. Move: T gatilho, botão Move grip, Xis A/X, Círculo B/Y, Triângulo clique, Start menu, Select recentraliza. Navigation: analógico, L2, L1.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ExtrasView()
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
            Toggle("Lanterna (mãos no escuro)", isOn: $torch)
            extras
            Text("""
            Polegar+indicador: gatilho | punho: grip
            Punho com polegar levantado: dobre o indicador para atirar
            Polegar+médio: X/A | polegar+mindinho: Y/B
            Polegar+anelar e arrastar: analógico | toque rápido: clique
            Palma esquerda para você + pinça (0,5 s): Menu
            Palma direita para você + pinça (1 s): recentralizar
            As duas palmas abertas para você (1 s) ou toque com dois dedos: ver a sala
            """).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 460)
    }

    // passthrough e compatibilidade (separado: o compilador agradece)
    private var extras: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Passthrough (reabra o app ao mudar)").font(.headline)
            Picker("Passthrough", selection: $passthrough) {
                Text("Não").tag(0.0)
                Text("Do jogo").tag(1.0)
                Text("Alfa").tag(2.0)
                Text("Vidro").tag(3.0)
                Text("Cor").tag(4.0)
            }
            .pickerStyle(.segmented)
            if passthrough == 3 { row("Força da imagem do jogo", $opacity, 0.1...0.9) }
            if passthrough == 4 {
                Picker("Cor que vira câmera", selection: $key) {
                    Text("Preto").tag(0.0)
                    Text("Verde").tag(1.0)
                    Text("Magenta").tag(2.0)
                }
                .pickerStyle(.segmented)
                row("Tolerância da cor", $tolerance, 0.02...0.5)
            }
            row("Limite da área (m, 0 = desligado)", $boundary, 0...2)

            Toggle("Câmera com profundidade 3D", isOn: $depth3d)
            if depth3d { row("Distância entre os olhos (m)", $ipd, 0.054...0.074) }

            Text("Sala (reabra o app ao mudar)").font(.headline)
            Toggle("Mostrar parede, chão, mesa...", isOn: $surfaces)
            if surfaces {
                Text("azul parede · verde chão · roxo teto · amarelo mesa · rosa assento · ciano janela · laranja porta · cinza sem tipo")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Altura automática pelo chão", isOn: $autoFloor)
            Toggle("Mostrar a sala perto da parede", isOn: $wallWarn)

            Text("Compatibilidade (experimental, reabra o app)").font(.headline)
            Toggle("Fingir ser um Quest 3", isOn: $quest3)
            Toggle("Ignorar funções Android que faltam", isOn: $permissive)
        }
    }

    private func row(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(title): \(value.wrappedValue, specifier: "%.2f")").font(.footnote)
            Slider(value: value, in: range)
        }
    }
}

// extras da v30 (em uma view separada para o compilador nao engasgar)
struct ExtrasView: View {
    @AppStorage("aimLock") private var aimLock = true
    @AppStorage("gripToggle") private var gripToggle = false
    @AppStorage("armWalk") private var armWalk = false
    @AppStorage("breakMin") private var breakMin = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Travar a mira ao apertar o gatilho", isOn: $aimLock)
            Toggle("Pegar alternado (fecha pega, fecha solta)", isOn: $gripToggle)
            Toggle("Andar balançando os braços", isOn: $armWalk)
            Picker("Lembrete de pausa", selection: $breakMin) {
                Text("Sem pausa").tag(0.0)
                Text("15 min").tag(15.0)
                Text("30 min").tag(30.0)
                Text("60 min").tag(60.0)
            }
            .pickerStyle(.segmented)
        }
    }
}
