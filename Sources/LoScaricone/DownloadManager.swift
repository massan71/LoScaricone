import AppKit
import MegaKit
import Observation

@MainActor @Observable
final class DownloadItem: Identifiable {
    enum Status: Codable, Equatable { case queued, running, paused, completed, failed(String) }
    struct Record: Codable {
        var id: UUID, file: RemoteFile, directory: URL, status: Status, result: URL?, received: Int64
    }
    var record: Record
    var speed: Double = 0
    @ObservationIgnored var progress = TransferProgress()
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var samples: [(time: Date, bytes: Int64)] = []

    nonisolated let id: UUID
    init(_ r: Record) { record = r; id = r.id }
    var file: RemoteFile { record.file }
    var status: Status { record.status }
    var fraction: Double {
        if status == .completed { return 1 }
        return file.size > 0 ? min(1, Double(record.received) / Double(file.size)) : 0
    }
}

/// Una raccolta di link in attesa che l'utente scelga cosa scaricare.
struct Proposal: Identifiable {
    let id = UUID()
    var files: [RemoteFile]
    var errors: [String]
}

@MainActor @Observable
final class DownloadManager {
    static let shared = DownloadManager()

    private(set) var items: [DownloadItem] = []
    private(set) var busy: String?
    var proposal: Proposal?
    var alert: String?
    var destination: URL { didSet { UserDefaults.standard.set(destination.path, forKey: "destination") } }
    var parallel: Int {
        didSet { UserDefaults.standard.set(parallel, forKey: "parallel"); schedule() }
    }

    private(set) var vpn: VPNSettings
    private var client: MegaClient
    private var downloader: Downloader
    private let store: URL
    private var timer: Timer?
    private var activity: NSObjectProtocol?

    private init() {
        let vpn = VPNSettings.load()
        let client = MegaClient(configuration: vpn.sessionConfiguration)
        self.vpn = vpn
        self.client = client
        downloader = Downloader(client: client, configuration: vpn.sessionConfiguration)
        let fm = FileManager.default, defaults = UserDefaults.standard
        destination = defaults.string(forKey: "destination").map { URL(fileURLWithPath: $0) }
            ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        parallel = min(6, max(1, defaults.object(forKey: "parallel") as? Int ?? 2))
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lo Scaricone")
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        store = support.appendingPathComponent("coda.json")
        if let data = try? Data(contentsOf: store),
           let records = try? JSONDecoder().decode([DownloadItem.Record].self, from: data) {
            items = records.map { r in
                var r = r
                if r.status == .running { r.status = .queued }
                return DownloadItem(r)
            }
        }
        schedule()
    }

    // MARK: Aggiunta

    /// Legge i link da un testo e prepara l'elenco dei file. `confirm` forza la scelta anche per un file solo.
    func add(text: String, confirm: Bool, emptyMessage: String) {
        let links = MegaLink.findAll(in: text)
        guard !links.isEmpty else { alert = emptyMessage; return }
        guard busy == nil else { alert = "Sto ancora leggendo i link precedenti."; return }
        busy = links.count == 1 ? "Leggo il link…" : "Leggo \(links.count) link…"
        Task {
            var files: [RemoteFile] = [], errors: [String] = [], seen = Set<FileSource>()
            for link in links {
                do {
                    for f in try await client.resolve(link).files where seen.insert(f.source).inserted { files.append(f) }
                } catch {
                    errors.append("\(link.handle): \(describe(error))")
                }
            }
            busy = nil
            if files.isEmpty {
                alert = errors.isEmpty ? "La cartella è vuota." : errors.joined(separator: "\n")
            } else if files.count == 1, errors.isEmpty, !confirm {
                enqueue(files)
            } else {
                proposal = Proposal(files: files, errors: errors)
            }
        }
    }

    func addFromSafari(allTabs: Bool) {
        guard busy == nil else { return }
        busy = "Cerco link in Safari…"
        Task {
            do {
                let text = try await SafariReader.read(allTabs: allTabs)
                busy = nil
                add(text: text, confirm: true, emptyMessage: allTabs
                    ? "Nessun link MEGA completo di chiave nelle schede di Safari."
                    : "Nessun link MEGA completo di chiave nella scheda attuale di Safari.")
            } catch {
                busy = nil
                alert = error.localizedDescription
            }
        }
    }

    func enqueue(_ files: [RemoteFile]) {
        for f in files {
            let dir = f.folders.reduce(destination) { $0.appendingPathComponent($1) }
            // Stesso file nella stessa cartella: due copie in corso userebbero lo stesso parziale.
            if let old = items.first(where: { $0.file.source == f.source && $0.record.directory == dir && $0.status != .completed }) {
                resume(old)
                continue
            }
            items.append(DownloadItem(.init(id: UUID(), file: f, directory: dir, status: .queued, result: nil, received: 0)))
        }
        save()
        schedule()
    }

    // MARK: VPN

    private func describe(_ error: Error) -> String {
        let e = error as NSError
        if vpn.enabled, e.domain == NSPOSIXErrorDomain, e.code == Int(EAUTH) {
            return "La VPN ha rifiutato nome utente o password."
        }
        if vpn.enabled, error is URLError { return "Connessione tramite VPN non riuscita: \(error.localizedDescription)" }
        return error.localizedDescription
    }

    /// Applica subito le impostazioni: i download in corso ripartono sulla nuova connessione.
    func applyVPN(_ new: VPNSettings) -> Bool {
        vpn = new
        client = MegaClient(configuration: new.sessionConfiguration)
        downloader = Downloader(client: client, configuration: new.sessionConfiguration)
        for item in items where item.status == .running {
            item.record.status = .queued
            item.task?.cancel()
        }
        return new.save()
    }

    // MARK: Coda

    private func schedule() {
        var running = items.count { $0.task != nil }
        for item in items where running < parallel && item.status == .queued && item.task == nil {
            start(item)
            running += 1
        }
        if running > 0, timer == nil {
            timer = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated { DownloadManager.shared.tick() }
            }
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Download in corso")
        } else if running == 0, timer != nil {
            timer?.invalidate()
            timer = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
        }
    }

    private func start(_ item: DownloadItem) {
        item.record.status = .running
        item.samples = []
        item.speed = 0
        item.progress = TransferProgress()
        item.task = Task {
            var outcome: DownloadItem.Status
            do {
                item.record.result = try await downloader.download(item.file, into: item.record.directory, progress: item.progress)
                outcome = .completed
            } catch {
                outcome = Task.isCancelled ? .paused : .failed(describe(error))
            }
            item.record.received = item.progress.bytes
            // "Riprendi" premuto mentre la pausa si stava ancora completando: resta in coda.
            if item.status == .queued, outcome != .completed { outcome = .queued }
            item.record.status = outcome
            item.speed = 0
            item.task = nil
            save()
            schedule()
        }
        save()
    }

    private func tick() {
        let now = Date()
        for item in items where item.status == .running {
            let bytes = item.progress.bytes
            item.record.received = bytes
            // Il primo campione parte da quanto era già su disco, così non falsa la velocità.
            if bytes == 0 && item.samples.isEmpty { continue }
            item.samples.append((now, bytes))
            item.samples.removeAll { now.timeIntervalSince($0.time) > 5 }
            if let first = item.samples.first, now > first.time {
                item.speed = max(0, Double(bytes - first.bytes) / now.timeIntervalSince(first.time))
            }
        }
    }

    func pause(_ item: DownloadItem) {
        guard item.status == .running || item.status == .queued else { return }
        item.record.status = .paused
        item.task?.cancel()
        save()
    }

    func resume(_ item: DownloadItem) {
        switch item.status {
        case .paused, .failed: item.record.status = .queued
        default: return
        }
        save()
        schedule()
    }

    /// Toglie dall'elenco. I file completati restano sul disco, i parziali vengono eliminati.
    func remove(_ item: DownloadItem) {
        items.removeAll { $0.id == item.id }
        let partial = Downloader.PartialPaths(directory: item.record.directory, file: item.file)
        let completed = item.status == .completed, task = item.task
        task?.cancel()
        if !completed {
            Task { await task?.value; partial.delete() }
        }
        save()
        schedule()
    }

    func pauseAll() { items.forEach(pause) }
    func resumeAll() { items.forEach(resume) }
    func clearCompleted() { items.removeAll { $0.status == .completed }; save() }

    private func save() {
        // Contiene le chiavi dei file: leggibile solo dall'utente.
        guard let data = try? JSONEncoder().encode(items.map(\.record)) else { return }
        try? data.write(to: store, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path)
    }
}
