import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServiceProvider()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
}

@main
struct LoScariconeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var manager = DownloadManager.shared
    @AppStorage("settingsTab") private var settingsTab = "generali"

    var body: some Scene {
        Window("Lo Scaricone", id: "main") {
            ContentView(manager: manager)
        }
        .defaultSize(width: 680, height: 480)
        .commands {
            CommandMenu("Download") {
                Button("Prendi dalla scheda di Safari") { manager.addFromSafari(allTabs: false) }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Prendi da tutte le schede di Safari") { manager.addFromSafari(allTabs: true) }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
                Button("Metti tutto in pausa") { manager.pauseAll() }
                Button("Riprendi tutto") { manager.resumeAll() }
                Button("Togli i completati") { manager.clearCompleted() }
            }
        }
        Settings {
            TabView(selection: $settingsTab) {
                Form {
                    Stepper("Download contemporanei: \(manager.parallel)", value: $manager.parallel, in: 1...6)
                }
                .formStyle(.grouped)
                .tabItem { Label("Generali", systemImage: "gearshape") }
                .tag("generali")
                VPNView(manager: manager)
                    .tabItem { Label("VPN", systemImage: "lock.shield") }
                    .tag("vpn")
            }
            .frame(width: 480, height: 520)
        }
    }
}
