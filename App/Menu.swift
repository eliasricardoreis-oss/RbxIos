import SwiftUI
import UniformTypeIdentifiers

@main struct QuestTestApp: App {
    var body: some Scene { WindowGroup { Menu0() } }
}

struct Menu0: View {
    @AppStorage("lens") private var lens = true
    @State private var testing = false
    @State private var playing = false
    @State private var picking = false
    @State private var report = ""
    @State private var settings = false

    // logs da ultima partida, para mandar quando um jogo nao abre
    private var logs: [URL] {
        let docs = URL(fileURLWithPath: NSHomeDirectory() + "/Documents")
        return ["klepton-boot.log", "klepton-crash.log"]
            .map { docs.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        if playing {
            Root(game: true).ignoresSafeArea().statusBarHidden()
        } else if testing {
            Root().ignoresSafeArea().statusBarHidden()
        } else {
            ScrollView {
                VStack(spacing: 16) {
                    Button("Teste (mãos + 6DoF)") { testing = true }
                    if FileManager.default.fileExists(atPath: (Bundle.main.resourcePath ?? "") + "/jogo.apk") {
                        Button("Jogar") { playing = true }
                    }
                    Button("Ligar o Klepton") {
                        let res = Bundle.main.resourcePath ?? ""
                        let docs = NSHomeDirectory() + "/Documents"
                        let code = kl_app_configure(res, docs)
                        let msg = kl_app_status().map { String(cString: $0) } ?? "sem mensagem"
                        report = "Klepton: codigo \(code)\n\(msg)"
                    }
                    Button("Analisar um APK") { picking = true }
                    ForEach(logs, id: \.self) { log in
                        ShareLink("Enviar \(log.lastPathComponent)", item: log)
                    }
                    Toggle("Lentes do Cardboard", isOn: $lens).frame(width: 280)
                    Button(settings ? "Fechar ajustes" : "Ajustes e gestos") { settings.toggle() }
                    if settings { SettingsView() }
                    Text(report).font(.system(size: 12, design: .monospaced))
                }
                .buttonStyle(.borderedProminent)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [UTType(filenameExtension: "apk") ?? .data]) { result in
                if case .success(let url) = result { report = analyze(url) }
            }
        }
    }
}

// le so o indice do zip (o APK e um zip)
func entryNames(_ d: Data) -> [String] {
    func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    guard d.count > 22 else { return [] }
    var end = d.count - 22
    while end >= 0 && u32(end) != 0x06054b50 { end -= 1 }
    guard end >= 0 else { return [] }
    var o = u32(end + 16)
    var names: [String] = []
    for _ in 0..<u16(end + 10) {
        guard o + 46 <= d.count, u32(o) == 0x02014b50 else { break }
        let n = u16(o + 28)
        guard o + 46 + n <= d.count else { break }
        names.append(String(decoding: d.subdata(in: o + 46 ..< o + 46 + n), as: UTF8.self))
        o += 46 + n + u16(o + 30) + u16(o + 32)
    }
    return names
}

func analyze(_ url: URL) -> String {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
        return "Não consegui ler o arquivo."
    }
    let libs = entryNames(data).filter { $0.hasPrefix("lib/arm64-v8a/") }
        .map { String($0.dropFirst(14)) }
    if libs.isEmpty { return "Sem bibliotecas arm64 (ou não é um APK válido)." }
    func has(_ x: String) -> String { libs.contains { $0.contains(x) } ? "sim" : "não" }
    return """
    \(url.lastPathComponent)
    Unity IL2CPP: \(has("libil2cpp"))
    Unreal: \(has("libUE"))
    Loader OpenXR: \(has("openxr_loader"))
    VrApi antigo: \(has("libvrapi"))
    Para jogar: o APK precisa entrar no build (APK_URL ou jogo.apk)

    \(libs.sorted().joined(separator: "\n"))
    """
}
