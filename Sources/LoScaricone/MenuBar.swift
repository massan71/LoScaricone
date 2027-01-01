import SwiftUI

/// Quello che mostra la barra dei menu, calcolato sulla coda non ancora finita.
struct QueueSummary: Equatable {
    var fraction = 0.0
    var speed = 0.0
    var running = 0
    /// C'è una coda, ma è ferma ad aspettare il limite di MEGA o la fascia oraria.
    var isWaiting = false

    @MainActor init(_ items: [DownloadItem]) {
        let open = items.filter { [.running, .queued].contains($0.status) || $0.waitingUntil != nil }
        let total = open.reduce(Int64(0)) { $0 + $1.file.size }
        if total > 0 { fraction = min(1, Double(open.reduce(Int64(0)) { $0 + $1.record.received }) / Double(total)) }
        speed = open.reduce(0) { $0 + $1.speed }
        running = open.count { $0.status == .running }
        isWaiting = running == 0 && !open.isEmpty
    }

    /// Vuoto quando non c'è nulla in corso: resta solo l'icona.
    var title: String {
        guard running > 0 else { return "" }
        let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
        return speed > 1 ? "\(percent) · \(Int64(speed).formatted(.byteCount(style: .file)))/s" : percent
    }
    var icon: String {
        running > 0 ? "arrow.down.circle.fill" : isWaiting ? "clock" : "arrow.down.circle"
    }
}

struct MenuBarLabel: View {
    let manager: DownloadManager
    var body: some View {
        let summary = QueueSummary(manager.items)
        HStack {
            Image(systemName: summary.icon)
            if !summary.title.isEmpty { Text(summary.title).monospacedDigit() }
        }
        .accessibilityLabel("Lo Scaricone \(summary.title)")
    }
}

struct MenuBarPanel: View {
    @Bindable var manager: DownloadManager
    @Environment(\.openWindow) private var openWindow
    private static let maxRows = 5

    var body: some View {
        let open = manager.items.filter { $0.status != .completed }
        VStack(alignment: .leading, spacing: 10) {
            if open.isEmpty {
                Text("Nessun download in corso").foregroundStyle(.secondary)
            }
            ForEach(open.prefix(Self.maxRows)) { MenuBarRow(item: $0) }
            if open.count > Self.maxRows {
                Text("e altri \(open.count - Self.maxRows)").font(.caption).foregroundStyle(.secondary)
            }
            if manager.isHeld { HeldBanner(manager: manager) }
            Divider()
            SpeedLimitPicker(manager: manager)
            Toggle("Tieni sveglio il Mac", isOn: $manager.keepAwake)
            Toggle("VPN\(manager.vpn.enabled ? ": \(manager.vpn.serverName)" : "")", isOn: Binding(
                get: { manager.vpn.enabled },
                set: { _ in if !manager.toggleVPN() { manager.alert = "Inserisci prima le credenziali: Impostazioni → VPN."; showWindow() } }))
            Divider()
            HStack {
                if open.contains(where: { $0.status == .running || $0.status == .queued }) {
                    Button("Pausa") { manager.pauseAll() }
                } else if open.contains(where: { $0.status == .paused }) {
                    Button("Riprendi") { manager.resumeAll() }
                }
                Spacer()
                Button("Apri") { showWindow() }
                Button("Esci") { NSApp.terminate(nil) }
            }
        }
        .toggleStyle(.checkbox)
        .padding(14)
        .frame(width: 320)
    }

    private func showWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

private struct MenuBarRow: View {
    let item: DownloadItem
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.file.name).lineLimit(1).truncationMode(.middle)
            ProgressView(value: item.fraction)
            Text(item.detail).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct SpeedLimitPicker: View {
    @Bindable var manager: DownloadManager
    var body: some View {
        Picker("Velocità massima", selection: $manager.speedLimit) {
            Text("Nessun limite").tag(Int64(0))
            ForEach(DownloadManager.speedLimits, id: \.self) { Text("\($0.formatted(.byteCount(style: .file)))/s").tag($0) }
        }
    }
}
