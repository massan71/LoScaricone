import AppKit
import MegaKit
import Network
import Observation
import SwiftUI

@MainActor @Observable
final class DownloadItem: Identifiable {
    enum Status: Codable, Equatable {
        case queued, running, paused, completed, failed(String)
        /// Limite di traffico MEGA: riparte da solo a quell'ora.
        case waiting(until: Date)
    }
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
    var waitingUntil: Date? { if case .waiting(let d) = status { d } else { nil } }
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
    static let shared: DownloadManager = {
        let manager = DownloadManager(
            store: URL.applicationSupportDirectory.appending(path: "Lo Scaricone/coda.json"), vpn: .load())
        manager.notify = Notifier.send
        manager.onEnqueue = Notifier.requestPermission
        manager.saveVPN = { $0.save(password: $1) }
        let network = NWPathMonitor()
        network.start(queue: .global(qos: .utility))
        manager.isOnline = { network.currentPath.status != .unsatisfied }
        return manager
    }()

    private(set) var items: [DownloadItem] = []
    private(set) var busy: String?
    var proposal: Proposal?
    var alert: String?
    var destination: URL { didSet { defaults.set(destination.path, forKey: "destination") } }
    var parallel: Int {
        didSet { defaults.set(parallel, forKey: "parallel"); schedule() }
    }

    static let speedLimits: [Int64] = [500_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 20_000_000, 50_000_000]
    /// Byte al secondo per tutti i download insieme, 0 = nessun limite.
    var speedLimit: Int64 { didSet { defaults.set(speedLimit, forKey: "speedLimit"); limiter.bytesPerSecond = speedLimit } }
    private let limiter = RateLimiter()

    var window: TimeWindow { didSet { window.save(defaults); ignoringWindow = false; enforceWindow(); schedule() } }
    /// "Scarica adesso": vale finché la coda non è finita.
    private var ignoringWindow = false
    /// Vero se ci sono download fermi solo perché si è fuori dalla fascia oraria.
    private(set) var isHeld = false

    /// Tiene sveglio il Mac anche mentre si aspetta il limite di MEGA, non solo durante i download.
    var keepAwake: Bool { didSet { defaults.set(keepAwake, forKey: "keepAwake"); schedule() } }
    /// Vero finché l'app impedisce lo stop automatico.
    private(set) var isPreventingSleep = false

    private(set) var vpn: VPNSettings
    private var client: MegaClient
    private var downloader: Downloader
    private let store: URL
    private let defaults: UserDefaults
    private let endpoint: URL
    private let configuration: (VPNSettings) -> URLSessionConfiguration
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    @ObservationIgnored private var report = DownloadReport()
    @ObservationIgnored var notify: @MainActor (DownloadReport) -> Void = { _ in }
    @ObservationIgnored var onEnqueue: @MainActor () -> Void = {}
    /// Riceve le impostazioni e se va riscritta anche la password; falso se il Portachiavi la rifiuta.
    @ObservationIgnored var saveVPN: @MainActor (VPNSettings, Bool) -> Bool = { _, _ in true }
    @ObservationIgnored var isOnline: () -> Bool = { true }
    @ObservationIgnored var now: () -> Date = { Date() }

    init(store: URL, vpn: VPNSettings, defaults: UserDefaults = .standard, endpoint: URL = MegaClient.defaultEndpoint,
         configuration: @escaping (VPNSettings) -> URLSessionConfiguration = { $0.sessionConfiguration }) {
        let client = MegaClient(endpoint: endpoint, configuration: configuration(vpn))
        self.vpn = vpn
        self.client = client
        self.store = store
        self.defaults = defaults
        self.endpoint = endpoint
        self.configuration = configuration
        downloader = Downloader(client: client, limiter: limiter, configuration: configuration(vpn))
        let fm = FileManager.default
        destination = defaults.string(forKey: "destination").map { URL(fileURLWithPath: $0) }
            ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        keepAwake = defaults.bool(forKey: "keepAwake")
        window = .load(defaults)
        let saved = Int64(defaults.integer(forKey: "speedLimit"))
        let speedLimit = Self.speedLimits.contains(saved) ? saved : 0
        self.speedLimit = speedLimit
        limiter.bytesPerSecond = speedLimit
        parallel = min(6, max(1, defaults.object(forKey: "parallel") as? Int ?? 2))
        try? fm.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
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
        onEnqueue()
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
        let passwordChanged = new.password != vpn.password
        vpn = new
        client = MegaClient(endpoint: endpoint, configuration: configuration(new))
        downloader = Downloader(client: client, limiter: limiter, configuration: configuration(new))
        items.filter { $0.status == .running }.forEach(requeue)
        return saveVPN(new, passwordChanged)
    }

    /// Accende o spegne la VPN. Falso se prima vanno inserite le credenziali.
    func toggleVPN() -> Bool {
        var new = vpn
        new.enabled.toggle()
        guard !new.enabled || new.isComplete else { return false }
        _ = applyVPN(new)
        return true
    }

    /// Passa a un altro server e accende la VPN. Falso se prima vanno inserite le credenziali.
    func connectVPN(to host: String) -> Bool {
        var new = vpn
        new.host = host
        new.enabled = new.isComplete
        if new != vpn { _ = applyVPN(new) }
        return new.enabled
    }

    // MARK: Coda

    private func schedule() {
        var running = items.count { $0.task != nil }
        let allowed = isAllowedNow
        for item in items where allowed && running < parallel && item.status == .queued && item.task == nil {
            start(item)
            running += 1
        }
        let waiting = items.contains { $0.waitingUntil != nil }
        isHeld = !allowed && items.contains { $0.status == .queued }
        if running == 0, !waiting, !isHeld { ignoringWindow = false }
        let idle = waiting || isHeld
        setTimer(every: running > 0 ? 0.5 : idle ? 15 : nil, awake: running > 0 || (idle && keepAwake))
        if running == 0 {
            report.waitingUntil = items.compactMap(\.waitingUntil).min()
            if !report.isEmpty { notify(report) }
            report = DownloadReport(announcedWait: waiting)
        }
    }

    private var isAllowedNow: Bool { ignoringWindow || window.allows(now()) }

    /// Torna in coda conservando ciò che è già su disco.
    private func requeue(_ item: DownloadItem) {
        item.record.status = .queued
        item.task?.cancel()
    }

    /// Ferma i download quando la fascia oraria finisce e li fa ripartire quando comincia.
    func enforceWindow() {
        if !isAllowedNow {
            items.filter { $0.status == .running }.forEach(requeue)
        } else if isHeld {
            schedule()
        }
    }

    func downloadNow() {
        ignoringWindow = true
        schedule()
    }

    /// Sposta i file nella coda. Chi finisce in cima parte subito: se serve, lascia il posto l'ultimo in corso.
    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        let first = Set(items.filter { $0.status == .running || $0.status == .queued }.prefix(parallel).map(\.id))
        items.filter { $0.status == .running && !first.contains($0.id) }.forEach(requeue)
        save()
        schedule()
    }

    func moveToTop(_ item: DownloadItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        move(from: [i], to: 0)
    }
    func moveToBottom(_ item: DownloadItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        move(from: [i], to: items.count)
    }

    /// Con dei download in corso il Mac resta sveglio. Durante un'attesa può dormire, se `keepAwake` è spento:
    /// al risveglio si riparte.
    private func setTimer(every interval: TimeInterval?, awake: Bool) {
        guard timer?.timeInterval != interval || isPreventingSleep != awake else { return }
        isPreventingSleep = awake
        timer?.invalidate()
        timer = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        guard let interval else { return }
        timer = .scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        activity = ProcessInfo.processInfo.beginActivity(
            options: awake ? .userInitiated : .userInitiatedAllowingIdleSystemSleep, reason: "Download")
    }

    /// Rimette in coda chi ha finito di aspettare il limite di traffico. Al risveglio del Mac la rete può
    /// non essere ancora pronta: in quel caso si riprova al giro dopo, invece di far fallire il download.
    func wakeWaiting() {
        let due = items.filter { item in item.waitingUntil.map { $0 <= now() } ?? false }
        guard !due.isEmpty, isOnline() else { return }
        due.forEach { $0.record.status = .queued }
        save()
        schedule()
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
                report.completed.append(item.file.name)
                report.result = item.record.result
            } catch {
                if Task.isCancelled {
                    outcome = .paused
                } else if case MegaError.quota(let seconds) = error {
                    outcome = .waiting(until: waitForQuota(seconds))
                } else {
                    outcome = .failed(describe(error))
                    report.failed.append(item.file.name)
                }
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

    /// Il limite vale per tutta la connessione: aspettano anche gli altri file in coda, senza insistere con MEGA.
    private func waitForQuota(_ seconds: Int?) -> Date {
        // Senza un'indicazione di MEGA si riprova dopo mezz'ora.
        let wait = seconds.flatMap { $0 > 0 ? $0 : nil } ?? 1800
        let until = now().addingTimeInterval(Double(wait) + 30)
        for other in items where other.status == .queued && other.task == nil {
            other.record.status = .waiting(until: until)
        }
        return until
    }

    private func tick() {
        wakeWaiting()
        enforceWindow()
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
        guard item.status == .running || item.status == .queued || item.waitingUntil != nil else { return }
        item.record.status = .paused
        item.task?.cancel()
        save()
    }

    func resume(_ item: DownloadItem) {
        switch item.status {
        case .paused, .failed, .waiting: item.record.status = .queued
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
    /// Chi aspetta il limite di MEGA riparte da solo: qui non lo si forza.
    func resumeAll() { items.filter { $0.waitingUntil == nil }.forEach(resume) }
    func clearCompleted() { items.removeAll { $0.status == .completed }; save() }

    private func save() {
        // Contiene le chiavi dei file: leggibile solo dall'utente.
        guard let data = try? JSONEncoder().encode(items.map(\.record)) else { return }
        try? data.write(to: store, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path)
    }
}
