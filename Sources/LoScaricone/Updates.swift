import AppKit
import Observation
import SwiftUI

/// Avvisa quando Homebrew offre una versione più recente. Legge il cask e non l'API di GitHub, che ha
/// un limite di richieste per indirizzo: così l'avviso compare solo quando `brew upgrade` funziona davvero.
@MainActor @Observable
final class UpdateChecker {
    static let shared = UpdateChecker()
    nonisolated static let key = "checkUpdates"
    static let command = "brew update && brew upgrade --cask massan71/tap/loscaricone"
    private static let cask = URL(string: "https://raw.githubusercontent.com/massan71/homebrew-tap/HEAD/Casks/loscaricone.rb")!

    private(set) var available: String?
    private var timer: Timer?
    private let defaults = UserDefaults.standard
    private var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    func start() {
        timer = .scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        checkIfDue()
    }

    private func checkIfDue() {
        guard defaults.object(forKey: Self.key) as? Bool ?? true,
              Date().timeIntervalSince(defaults.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast) > 86_400
        else { return }
        Task {
            guard let latest = await latest() else { return }
            defaults.set(Date(), forKey: "lastUpdateCheck")
            if latest != defaults.string(forKey: "skippedVersion"), Self.isNewer(latest, than: current) { available = latest }
        }
    }

    /// Controllo chiesto dall'utente: risponde sempre.
    func checkNow() async {
        let manager = DownloadManager.shared
        guard let latest = await latest() else {
            manager.alert = "Non riesco a controllare gli aggiornamenti. Verifica la connessione e riprova."
            return
        }
        if Self.isNewer(latest, than: current) { available = latest } else { manager.alert = "Hai già la versione più recente (\(current))." }
    }

    func skip() {
        defaults.set(available, forKey: "skippedVersion")
        available = nil
    }

    /// Passa dalla VPN se è attiva, come il resto del traffico dell'app.
    private func latest() async -> String? {
        let session = URLSession(configuration: DownloadManager.shared.vpn.sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: URLRequest(url: Self.cask, timeoutInterval: 20)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.version(inCask: String(decoding: data, as: UTF8.self))
    }

    nonisolated static func version(inCask text: String) -> String? {
        text.firstMatch(of: /(?m)^\s*version "([0-9]+(?:\.[0-9]+)*)"/).map { String($0.1) }
    }
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
}

struct UpdateBanner: View {
    let version: String
    let updates: UpdateChecker
    @State private var copied = false

    var body: some View {
        HStack {
            Label("È uscita la versione \(version)", systemImage: "arrow.down.app")
            Spacer()
            Link("Novità", destination: URL(string: "https://github.com/massan71/LoScaricone/releases/tag/v\(version)")!)
            Button(copied ? "Copiato: incollalo nel Terminale" : "Copia comando brew") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(UpdateChecker.command, forType: .string)
            }
            Button { updates.skip() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Ignora questa versione").accessibilityLabel("Ignora questa versione")
        }
        .padding(10)
        .background(.tint.opacity(0.12))
    }
}
