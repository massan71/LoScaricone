import Foundation
import Testing
@testable import LoScaricone
@testable import MegaKit

/// Dentro Transfers perché usa lo stesso finto server, una prova alla volta.
extension Transfers {
    @MainActor final class Queue {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "scaricone-test-\(UUID().uuidString)"
        var reports: [DownloadReport] = []
        var clock = Date()
        private(set) var manager: DownloadManager!

        init() { open() }
        /// Come chiudere e riaprire l'app: resta solo ciò che è salvato su disco.
        func open() {
            manager = DownloadManager(store: dir.appendingPathComponent("coda.json"), vpn: VPNSettings(),
                                      defaults: UserDefaults(suiteName: suite)!, endpoint: URL(string: "https://fake.test/cs")!,
                                      configuration: { _ in FakeMega.configuration })
            manager.now = { [unowned self] in clock }
            manager.notify = { [unowned self] in reports.append($0) }
            manager.destination = dir
            manager.parallel = 1
        }
        func close() {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            #expect(condition())
        }
        var idle: Bool { manager.items.allSatisfy { $0.task == nil } }
    }

    static func files(_ count: Int, _ plain: Data) throws -> [RemoteFile] {
        _ = try FakeMega.load(name: "x", plain: plain)
        return (1...count).map {
            RemoteFile(source: .publicFile(handle: "FILE000\($0)"), key: FakeMega.state.key, name: "\($0).bin", folders: [], size: Int64(plain.count))
        }
    }

    @Test @MainActor func quotaResumesByItself() async throws {
        let plain = random(12_000_000), q = Queue()
        defer { q.close() }
        let files = try Self.files(2, plain)
        FakeMega.state.failAfter = 2
        q.manager.enqueue(files)
        try await q.wait { q.idle }

        // Aspettano entrambi, anche il secondo che non era partito, e c'è un solo avviso.
        let until = q.clock.addingTimeInterval(630)
        #expect(q.manager.items.map(\.waitingUntil) == [until, until])
        #expect(q.reports.map(\.title) == ["Download in attesa"])

        // Prima dell'ora indicata non riparte; "Riprendi tutto" non forza l'attesa.
        let served = FakeMega.state.served, urls = FakeMega.state.urls
        q.clock += 600
        q.manager.wakeWaiting()
        q.manager.resumeAll()
        #expect(q.idle && FakeMega.state.served == served && FakeMega.state.urls == urls)

        // Limite ancora attivo: nuova attesa, senza un altro avviso.
        q.clock += 31
        q.manager.wakeWaiting()
        try await q.wait { q.idle }
        #expect(q.manager.items.allSatisfy { $0.waitingUntil == q.clock.addingTimeInterval(630) })
        #expect(q.reports.count == 1)

        // L'app viene riaperta quando il limite è finito.
        FakeMega.state.failAfter = .max
        q.open()
        #expect(q.manager.items.count == 2)
        q.clock += 631
        q.manager.isOnline = { false }
        q.manager.wakeWaiting()
        #expect(q.idle && q.manager.items.allSatisfy { $0.waitingUntil != nil })
        q.manager.isOnline = { true }
        q.manager.wakeWaiting()
        try await q.wait { q.manager.items.allSatisfy { $0.status == .completed } && q.idle }
        for name in ["1.bin", "2.bin"] { #expect(try Data(contentsOf: q.dir.appendingPathComponent(name)) == plain) }
        #expect(q.reports.last?.title == "2 download completati")
        #expect(q.reports.count == 2)
    }

    @Test @MainActor func pauseStopsTheAutomaticResume() async throws {
        let q = Queue()
        defer { q.close() }
        let files = try Self.files(1, random(1000))
        FakeMega.state.failAfter = 0
        q.manager.enqueue(files)
        try await q.wait { q.idle }
        q.manager.pauseAll()
        q.clock += 9999
        q.manager.wakeWaiting()
        #expect(q.manager.items[0].status == .paused)
        // "Riprova subito" invece parte senza aspettare.
        FakeMega.state.failAfter = .max
        q.manager.resume(q.manager.items[0])
        try await q.wait { q.manager.items[0].status == .completed }
    }

    @Test @MainActor func keepAwakeWhileWaiting() async throws {
        let q = Queue()
        defer { q.close() }
        let files = try Self.files(1, random(1000))
        FakeMega.state.failAfter = 0
        q.manager.enqueue(files)
        #expect(q.manager.isPreventingSleep)
        try await q.wait { q.idle }
        #expect(!q.manager.isPreventingSleep)
        q.manager.keepAwake = true
        #expect(q.manager.isPreventingSleep)
        // La scelta resta dopo il riavvio, ma a coda ferma il Mac può dormire.
        q.open()
        #expect(q.manager.keepAwake && q.manager.isPreventingSleep)
        q.manager.pauseAll()
        q.manager.keepAwake = true
        #expect(!q.manager.isPreventingSleep)
    }

    @Test @MainActor func vpnFromTheMainWindow() {
        let q = Queue()
        defer { q.close() }
        var saved: [(vpn: VPNSettings, password: Bool)] = []
        q.manager.saveVPN = { saved.append(($0, $1)); return true }
        let other = VPNSettings.nordHosts[2].host

        // Senza credenziali non si accende, ma il server scelto resta.
        #expect(!q.manager.toggleVPN() && saved.isEmpty)
        #expect(!q.manager.connectVPN(to: other))
        #expect(!q.manager.vpn.enabled && q.manager.vpn.host == other)

        var full = q.manager.vpn
        full.user = "u"
        full.password = "p"
        #expect(q.manager.applyVPN(full) && saved.last?.password == true)
        #expect(q.manager.toggleVPN() && q.manager.vpn.enabled)
        #expect(q.manager.toggleVPN() && !q.manager.vpn.enabled)
        #expect(q.manager.connectVPN(to: VPNSettings.nordHosts[1].host) && q.manager.vpn.enabled)
        // Accendere, spegnere e cambiare server non riscrivono la password.
        #expect(saved.suffix(3).allSatisfy { !$0.password && $0.vpn.password == "p" })
    }

    @Test @MainActor func speedLimitIsRemembered() {
        let q = Queue()
        defer { q.close() }
        #expect(q.manager.speedLimit == 0)
        q.manager.speedLimit = 2_000_000
        q.open()
        #expect(q.manager.speedLimit == 2_000_000)
    }

    @Test @MainActor func menuBarSummary() {
        func item(_ status: DownloadItem.Status, _ received: Int64, speed: Double = 0) -> DownloadItem {
            let file = RemoteFile(source: .publicFile(handle: "AAAAAAAA"), key: FileKey(Data(count: 32))!, name: "a", folders: [], size: 1000)
            let i = DownloadItem(.init(id: UUID(), file: file, directory: URL(fileURLWithPath: "/tmp"), status: status, result: nil, received: received))
            i.speed = speed
            return i
        }
        // I completati e quelli in pausa non contano.
        let busy = QueueSummary([item(.completed, 1000), item(.paused, 0), item(.running, 500, speed: 2_000_000), item(.queued, 0)])
        #expect(busy.fraction == 0.25 && busy.running == 1)
        #expect(busy.title.contains("25") && busy.title.contains("2 MB/s"))
        let until = Date()
        let waiting = QueueSummary([item(.waiting(until: until), 500)])
        #expect(waiting.title.isEmpty && waiting.isWaiting && !busy.isWaiting)
        #expect(QueueSummary([]).title.isEmpty && !QueueSummary([]).isWaiting)
    }

    private static func today(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now)!
    }

    @Test @MainActor func timeWindowHoldsTheQueue() async throws {
        let plain = random(1_500_000), q = Queue()
        defer { q.close() }
        let files = try Self.files(2, plain)
        q.clock = Self.today(22)
        q.manager.window = TimeWindow(enabled: true, start: 60, end: 420)
        q.manager.enqueue(files)
        #expect(q.manager.isHeld && q.idle && FakeMega.state.served == 0)
        #expect(!q.manager.isPreventingSleep)
        q.manager.keepAwake = true
        #expect(q.manager.isPreventingSleep)

        // La fascia si apre, poi si chiude a metà download: si ferma e resta in coda.
        q.manager.speedLimit = 500_000
        q.clock = Self.today(1)
        q.manager.enforceWindow()
        #expect(!q.manager.isHeld && q.manager.items[0].status == .running)
        try await q.wait { FakeMega.state.served > 0 }
        q.clock = Self.today(7)
        q.manager.enforceWindow()
        try await q.wait { q.idle }
        #expect(q.manager.isHeld && q.manager.items.allSatisfy { $0.status == .queued })
        #expect(q.reports.isEmpty)

        // "Scarica adesso" vale per questa coda, non per quella dopo.
        q.manager.speedLimit = 0
        q.manager.downloadNow()
        try await q.wait { q.manager.items.allSatisfy { $0.status == .completed } && q.idle }
        #expect(try Data(contentsOf: q.dir.appendingPathComponent("1.bin")) == plain)
        q.manager.clearCompleted()
        q.manager.enqueue([files[0]])
        #expect(q.manager.isHeld && q.idle)

        // La scelta resta dopo il riavvio; spegnerla fa partire la coda.
        q.open()
        #expect(q.manager.window == TimeWindow(enabled: true, start: 60, end: 420))
        q.manager.window.enabled = false
        try await q.wait { q.manager.items.allSatisfy { $0.status == .completed } && q.idle }
    }

    @Test @MainActor func movingToTheTopTakesPrecedence() async throws {
        let q = Queue()
        defer { q.close() }
        q.manager.speedLimit = 500_000
        q.manager.enqueue(try Self.files(3, random(400_000)))
        func names() -> [String] { q.manager.items.map(\.file.name) }
        #expect(q.manager.items.map(\.status) == [.running, .queued, .queued])
        q.manager.moveToTop(q.manager.items[2])
        #expect(names() == ["3.bin", "1.bin", "2.bin"])
        try await q.wait { q.manager.items[0].status == .running }
        #expect(q.manager.items[1].status == .queued)
        q.manager.moveToBottom(q.manager.items[1])
        #expect(names() == ["3.bin", "2.bin", "1.bin"] && q.manager.items[0].status == .running)
        q.manager.speedLimit = 0
        try await q.wait { q.manager.items.allSatisfy { $0.status == .completed } && q.idle }
        #expect(q.reports.last?.completed == ["3.bin", "2.bin", "1.bin"])
    }

    @Test @MainActor func failuresAreReported() async throws {
        let q = Queue()
        defer { q.close() }
        let files = try Self.files(1, random(500_000))
        FakeMega.state.cipher[1000] ^= 1
        q.manager.enqueue(files)
        try await q.wait { q.idle }
        #expect(q.reports.map(\.title) == ["Download non riuscito"])
        #expect(q.reports.first?.body == "1.bin")
    }
}

/// Una coda salvata dalla 1.0.0 deve restare leggibile.
@Test func oldQueueStillLoads() throws {
    let key = Data(count: 32).base64EncodedString()
    let json = """
    [{"id":"CCFC1163-8A2B-4106-8392-64881F2976AF","received":5,"directory":"file:///tmp/","status":{"failed":{"_0":"x"}},
      "file":{"name":"a","size":9,"folders":[],"key":{"raw":"\(key)"},"source":{"publicFile":{"handle":"AAAAAAAA"}}}}]
    """
    let records = try JSONDecoder().decode([DownloadItem.Record].self, from: Data(json.utf8))
    #expect(records[0].status == .failed("x"))
}

@Test func updateVersions() {
    #expect(UpdateChecker.version(inCask: "cask \"loscaricone\" do\n  version \"1.10.0\"\n  sha256 \"x\"") == "1.10.0")
    #expect(UpdateChecker.version(inCask: "<html>404</html>") == nil)
    #expect(UpdateChecker.isNewer("1.10.0", than: "1.9.2"))
    #expect(!UpdateChecker.isNewer("1.1.0", than: "1.1.0"))
    #expect(!UpdateChecker.isNewer("1.0.0", than: "1.1.0"))
}

@Test func reportTexts() {
    let r = DownloadReport(completed: ["a", "b", "c", "d", "e"])
    #expect(r.title == "5 download completati" && r.body == "a, b, c e altri 2")
    #expect(DownloadReport().isEmpty)
    #expect(DownloadReport(waitingUntil: .now, announcedWait: true).isEmpty)
}

@Test func timeWindows() {
    func at(_ h: Int, _ m: Int = 0) -> Date { Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now)! }
    let night = TimeWindow(enabled: true, start: 23 * 60, end: 7 * 60 + 30)
    #expect(night.allows(at(23)) && night.allows(at(0)) && night.allows(at(7, 29)))
    #expect(!night.allows(at(7, 30)) && !night.allows(at(12)) && !night.allows(at(22, 59)))
    let day = TimeWindow(enabled: true, start: 60, end: 120)
    #expect(day.allows(at(1)) && !day.allows(at(2)) && !day.allows(at(0, 59)))
    #expect(TimeWindow(enabled: false, start: 60, end: 120).allows(at(12)))
    #expect(TimeWindow(enabled: true, start: 60, end: 60).allows(at(12)))
}
