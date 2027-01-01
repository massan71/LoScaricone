import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServiceProvider()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        Notifier.start()
        UpdateChecker.shared.start()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
}

@main
struct LoScariconeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var manager = DownloadManager.shared
    @AppStorage(Notifier.key) private var notifications = true
    @AppStorage(UpdateChecker.key) private var checkUpdates = true
    @AppStorage("menuBar") private var menuBar = true
    @AppStorage("settingsTab") private var settingsTab = "generali"

    var body: some Scene {
        Window("Lo Scaricone", id: "main") {
            ContentView(manager: manager, updates: .shared)
        }
        .defaultSize(width: 680, height: 480)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Controlla aggiornamenti…") { Task { await UpdateChecker.shared.checkNow() } }
            }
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
        MenuBarExtra(isInserted: $menuBar) {
            MenuBarPanel(manager: manager)
        } label: {
            MenuBarLabel(manager: manager)
        }
        .menuBarExtraStyle(.window)
        Settings {
            TabView(selection: $settingsTab) {
                Form {
                    Stepper("Download contemporanei: \(manager.parallel)", value: $manager.parallel, in: 1...6)
                    SpeedLimitPicker(manager: manager)
                    Toggle("Mostra nella barra dei menu", isOn: $menuBar)
                    TimeWindowSettings(manager: manager)
                    Toggle(isOn: $notifications) {
                        Text("Avvisami quando i download finiscono")
                        Text("Solo se Lo Scaricone non è in primo piano. Serve anche il consenso in Impostazioni di Sistema → Notifiche.")
                    }
                    .onChange(of: notifications) { if notifications { Notifier.requestPermission() } }
                    Toggle(isOn: $checkUpdates) {
                        Text("Controlla se c’è una nuova versione")
                        Text("Una volta al giorno, su GitHub. Non installa nulla da solo.")
                    }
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
