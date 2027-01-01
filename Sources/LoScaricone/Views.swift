import MegaKit
import SwiftUI

private func size(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }

struct ContentView: View {
    @Bindable var manager: DownloadManager
    let updates: UpdateChecker
    @State private var text = ""
    @State private var targeted = false
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "generali"

    private static let noLink = "Nessun link MEGA valido. Il link deve contenere anche la chiave, cioè la parte dopo #."

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Incolla uno o più link MEGA", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                Button("Aggiungi", action: submit).disabled(text.isEmpty)
                Menu {
                    Button("Tutte le schede") { manager.addFromSafari(allTabs: true) }
                } label: {
                    Label("Da Safari", systemImage: "safari")
                } primaryAction: {
                    manager.addFromSafari(allTabs: false)
                }
                .labelStyle(.titleAndIcon)
                .fixedSize()
                .help("Cerca i link MEGA nella scheda aperta in Safari")
            }
            .disabled(manager.busy != nil)
            .padding(12)
            Divider()
            if manager.items.isEmpty {
                ContentUnavailableView {
                    Label("Nessun download", systemImage: "arrow.down.circle")
                } description: {
                    Text("Incolla un link, trascinalo qui da Safari oppure premi “Da Safari”.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(manager.items) { item in
                        ItemRow(item: item, manager: manager)
                            .contextMenu {
                                Button("Scarica per primo") { manager.moveToTop(item) }
                                Button("Scarica per ultimo") { manager.moveToBottom(item) }
                            }
                    }
                    .onMove { manager.move(from: $0, to: $1) }
                }
            }
            Divider()
            if manager.isHeld {
                HeldBanner(manager: manager).padding(10)
                Divider()
            }
            if let version = updates.available {
                UpdateBanner(version: version, updates: updates)
                Divider()
            }
            footer
        }
        .frame(minWidth: 540, minHeight: 320)
        .overlay {
            if targeted { RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 3).padding(3) }
        }
        .dropDestination(for: String.self) { strings, _ in
            manager.add(text: strings.joined(separator: "\n"), confirm: true, emptyMessage: Self.noLink)
            return true
        } isTargeted: { targeted = $0 }
        .sheet(item: $manager.proposal) { ProposalSheet(proposal: $0, manager: manager) }
        .alert("Lo Scaricone", isPresented: Binding(get: { manager.alert != nil }, set: { if !$0 { manager.alert = nil } })) {
            Button("OK") {}
        } message: { Text(manager.alert ?? "") }
    }

    private var footer: some View {
        HStack {
            Button { chooseFolder() } label: {
                Label(manager.destination.lastPathComponent, systemImage: "folder")
            }
            .help("Salva in \(manager.destination.path)")
            vpnMenu
            Toggle(isOn: $manager.keepAwake) {
                Label("Tieni sveglio il Mac", systemImage: manager.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .labelStyle(.iconOnly)
            }
            .toggleStyle(.button)
            .help("Tieni sveglio il Mac finché la coda non è finita, anche durante l’attesa del limite di MEGA. Con il coperchio chiuso va comunque in stop.")
            if let busy = manager.busy {
                ProgressView().controlSize(.small)
                Text(busy).foregroundStyle(.secondary)
            }
            Spacer()
            let speed = manager.items.reduce(0) { $0 + $1.speed }
            if speed > 0 {
                Text("\(size(Int64(speed)))/s").monospacedDigit().foregroundStyle(.secondary)
                    .help(manager.speedLimit > 0 ? "Limite: \(size(manager.speedLimit))/s" : "Nessun limite di velocità")
            }
            if manager.items.contains(where: { $0.status == .completed }) {
                Button("Togli completati") { manager.clearCompleted() }
            }
        }
        .padding(10)
    }

    /// Un clic accende o spegne la VPN, la freccia sceglie il server.
    private var vpnMenu: some View {
        let vpn = manager.vpn
        return Menu {
            Picker("Server", selection: Binding(get: { vpn.host }, set: { if !manager.connectVPN(to: $0) { openVPNSettings() } })) {
                if vpn.isNord {
                    ForEach(VPNSettings.nordHosts, id: \.host) { Text($0.name).tag($0.host) }
                } else {
                    Text(vpn.host.isEmpty ? "Nessun server" : vpn.host).tag(vpn.host)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Impostazioni VPN…", action: openVPNSettings)
        } label: {
            Label(vpn.enabled ? "VPN: \(vpn.serverName)" : "VPN spenta", systemImage: vpn.enabled ? "lock.shield.fill" : "lock.shield")
        } primaryAction: {
            if !manager.toggleVPN() { openVPNSettings() }
        }
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .help(vpn.enabled ? "Il traffico passa da \(vpn.host). Clic per spegnere la VPN." : "Clic per accendere la VPN, freccia per scegliere il server")
    }

    private func openVPNSettings() {
        settingsTab = "vpn"
        openSettings()
    }

    private func submit() {
        manager.add(text: text, confirm: false, emptyMessage: Self.noLink)
        if !MegaLink.findAll(in: text).isEmpty { text = "" }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = manager.destination
        panel.prompt = "Scegli"
        if panel.runModal() == .OK, let url = panel.url { manager.destination = url }
    }
}

struct ItemRow: View {
    let item: DownloadItem
    let manager: DownloadManager

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: (item.file.name as NSString).pathExtension) ?? .data))
                .resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.file.name).lineLimit(1).truncationMode(.middle)
                if item.status != .completed { ProgressView(value: item.fraction) }
                Text(item.detail).font(.caption).monospacedDigit().foregroundStyle(isFailed ? .red : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch item.status {
            case .running, .queued: icon("pause.fill", "Pausa") { manager.pause(item) }
            case .waiting:
                icon("arrow.clockwise", "Riprova subito") { manager.resume(item) }
                icon("pause.fill", "Non riprendere da solo") { manager.pause(item) }
            case .paused, .failed: icon("arrow.clockwise", "Riprendi") { manager.resume(item) }
            case .completed:
                icon("magnifyingglass", "Mostra nel Finder") {
                    if let url = item.record.result { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
            icon("xmark", item.status == .completed ? "Togli dall’elenco" : "Annulla ed elimina il parziale") {
                manager.remove(item)
            }
        }
        .padding(.vertical, 4)
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).frame(width: 18, height: 18) }
            .buttonStyle(.borderless).help(help).accessibilityLabel(help)
    }

    private var isFailed: Bool { if case .failed = item.status { true } else { false } }
}

extension DownloadItem {
    /// Stato e avanzamento in una riga.
    var detail: String {
        let amount = "\(size(record.received)) di \(size(file.size))"
        switch status {
        case .queued: return "In coda · \(size(file.size))"
        case .paused: return "In pausa · \(amount)"
        case .failed(let message): return message
        case .waiting(let until): return "Limite di traffico MEGA: riprende da solo alle \(DownloadReport.time(until)) · \(amount)"
        case .completed: return "Completato e verificato · \(size(file.size))"
        case .running:
            guard speed > 1 else { return amount }
            let left = Duration.seconds(Double(file.size - record.received) / speed)
            return "\(amount) · \(size(Int64(speed)))/s · \(left.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)))"
        }
    }
}

struct ProposalSheet: View {
    let proposal: Proposal
    let manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<FileSource>
    @State private var filter = ""

    init(proposal: Proposal, manager: DownloadManager) {
        self.proposal = proposal
        self.manager = manager
        _selected = State(initialValue: Set(proposal.files.map(\.source)))
    }

    private var visible: [RemoteFile] {
        filter.isEmpty ? proposal.files : proposal.files.filter { $0.path.localizedCaseInsensitiveContains(filter) }
    }
    private var chosen: [RemoteFile] { proposal.files.filter { selected.contains($0.source) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cosa vuoi scaricare?").font(.headline)
            HStack {
                TextField("Filtra", text: $filter).textFieldStyle(.roundedBorder)
                Button("Seleziona") { selected.formUnion(visible.map(\.source)) }
                Button("Deseleziona") { selected.subtract(visible.map(\.source)) }
            }
            List(visible) { file in
                Toggle(isOn: Binding(get: { selected.contains(file.source) },
                                     set: { if $0 { selected.insert(file.source) } else { selected.remove(file.source) } })) {
                    HStack {
                        Text(file.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(size(file.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            if !proposal.errors.isEmpty {
                ScrollView {
                    Text("Link non leggibili:\n" + proposal.errors.joined(separator: "\n"))
                        .font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 60)
            }
            HStack {
                Text("\(chosen.count) file · \(size(chosen.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary)
                Spacer()
                Button("Annulla", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Scarica") { manager.enqueue(chosen); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 560, height: 420)
    }
}
