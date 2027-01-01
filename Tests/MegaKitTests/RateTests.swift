import Foundation
import Network
import Testing
@testable import MegaKit

/// Server HTTP vero su una porta locale: conta i byte che la rete accetta, non quelli mostrati dall'app.
final class LocalServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "server")
    private let body: Data
    private let lock = NSLock()
    private var log: [(time: Date, bytes: Int)] = []

    init(_ body: Data) async throws {
        self.body = body
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: queue)
            receive(c)
        }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { k.resume() } }
            listener.start(queue: queue)
        }
    }
    var base: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
    func stop() { listener.cancel() }
    func sent(from a: Date, to b: Date) -> Int { lock.withLock { log.filter { $0.time >= a && $0.time < b }.reduce(0) { $0 + $1.bytes } } }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let line = String(decoding: data, as: UTF8.self).split(separator: "\r\n").first else { return c.cancel() }
            let r = line.split(separator: " ")[1].split(separator: "/").last!.split(separator: "-").map { Int($0)! }
            let part = body[r[0]...r[1]]
            c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: \(part.count)\r\n\r\n".utf8), completion: .idempotent)
            send(c, part)
        }
    }
    private func send(_ c: NWConnection, _ rest: Data) {
        guard !rest.isEmpty else { return receive(c) }
        let piece = rest.prefix(32_768)
        c.send(content: piece, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return }
            lock.withLock { self.log.append((Date(), piece.count)) }
            send(c, rest.dropFirst(piece.count))
        })
    }
}

extension Transfers {
    /// Dimensione del file, limite e file scaricato attraverso il server locale.
    private func setUp(_ size: Int) async throws -> (RemoteFile, LocalServer, Data) {
        let plain = random(size)
        let file = try await client.resolve(try FakeMega.load(name: "x.bin", plain: plain)).files[0]
        let server = try await LocalServer(FakeMega.state.cipher)
        FakeMega.state.base = server.base
        return (file, server, plain)
    }

    /// Byte mandati dal server in ogni secondo intero di trasferimento.
    private func perSecond(_ server: LocalServer, _ start: Date, _ seconds: Double) -> [Int] {
        (0..<Int(seconds)).map { server.sent(from: start + Double($0), to: start + Double($0 + 1)) }
    }

    @Test func speedLimit() async throws {
        let (file, server, plain) = try await setUp(12_000_000)
        defer { server.stop() }
        let limiter = RateLimiter()
        limiter.bytesPerSecond = 3_000_000
        let progress = TransferProgress(), start = Date()
        let out = try await Downloader(client: client, limiter: limiter).download(file, into: dir, progress: progress)
        let seconds = Date().timeIntervalSince(start), rates = perSecond(server, start, seconds)
        print("LIMITE 3 MB/s:", String(format: "%.1f s", seconds), rates)
        #expect(try Data(contentsOf: out) == plain)
        #expect(progress.bytes == 12_000_000)
        #expect(rates.allSatisfy { $0 < 3_900_000 })
        #expect((3.5...6).contains(seconds))
    }

    /// Due download insieme dividono lo stesso limite, e toglierlo a metà ha effetto subito.
    @Test func speedLimitIsSharedAndLive() async throws {
        let (file, server, plain) = try await setUp(12_000_000)
        defer { server.stop() }
        let limiter = RateLimiter()
        limiter.bytesPerSecond = 2_000_000
        let downloader = Downloader(client: client, limiter: limiter), start = Date()
        let other = RemoteFile(source: .publicFile(handle: "BBBBBBBB"), key: file.key, name: "y.bin", folders: [], size: file.size)
        async let a = downloader.download(file, into: dir, progress: TransferProgress())
        async let b = downloader.download(other, into: dir, progress: TransferProgress())
        try await Task.sleep(for: .seconds(2))
        let limited = server.sent(from: start, to: Date())
        limiter.bytesPerSecond = 0
        for out in try await [a, b] { #expect(try Data(contentsOf: out) == plain) }
        let seconds = Date().timeIntervalSince(start)
        print("LIMITE condiviso 2 MB/s:", limited, String(format: "totale %.1f s", seconds))
        #expect((2_500_000...5_000_000).contains(limited))
        #expect(seconds < 5)
    }

    /// Un errore a metà segmento riprova solo il pezzo mancante.
    @Test func speedLimitSurvivesErrors() async throws {
        let plain = random(600_000)
        let file = try await client.resolve(try FakeMega.load(name: "x.bin", plain: plain)).files[0]
        let limiter = RateLimiter()
        limiter.bytesPerSecond = 1_600_000
        FakeMega.state.failures = [503]
        let progress = TransferProgress()
        let out = try await Downloader(client: client, limiter: limiter, configuration: FakeMega.configuration)
            .download(file, into: dir, progress: progress)
        #expect(try Data(contentsOf: out) == plain)
        #expect(progress.bytes == 600_000 && FakeMega.state.served == 3)
    }
}
