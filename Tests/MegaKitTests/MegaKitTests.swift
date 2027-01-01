import Foundation
import Testing
@testable import MegaKit

func b64(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
func random(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }
func attributes(_ name: String, key: Data) throws -> String {
    var d = Data("MEGA".utf8) + (try JSONSerialization.data(withJSONObject: ["n": name]))
    d.append(Data(count: (16 - d.count % 16) % 16))
    return b64(try AES128.cbcEncrypt(d, key: key, iv: Data(count: 16)))
}

/// Finto server MEGA: un file per handle, con guasti programmabili.
final class FakeMega: URLProtocol, @unchecked Sendable {
    struct State {
        var key = FileKey(Data(count: 32))!, cipher = Data(), name = ""
        var nodes: [[String: Any]] = []
        var failures: [Int] = []   // codici HTTP da restituire ai prossimi blocchi
        var failAfter = Int.max    // blocchi serviti prima del 509
        var urls = 0, served = 0
        var base = "https://fake.test"
    }
    nonisolated(unsafe) static var state = State()
    static let lock = NSLock()

    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeMega.self]
        return c
    }
    static func load(name: String, plain: Data) throws -> MegaLink {
        let aes = random(16), nonce = random(8)
        let probe = FileKey((aes ^ (nonce + Data(count: 8))) + nonce + Data(count: 8))!
        let macs = try ChunkMap(size: Int64(plain.count)).chunks.map {
            try probe.chunkMac(Data(plain[Int($0.lowerBound)..<Int($0.upperBound)]))
        }
        let tail = nonce + (try FileKey.combine(chunkMacs: macs, aes: aes))
        let key = FileKey((aes ^ tail) + tail)!
        state = State(key: key, cipher: try AES128.ctr(plain, key: aes, nonce: nonce, offset: 0), name: name)
        return MegaLink.findAll(in: "https://mega.nz/file/AAAAAAAA#\(b64(key.raw))")[0]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}
    override func startLoading() {
        let (status, data) = Self.lock.withLock { respond() }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["X-MEGA-Time-Left": "600"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    private func respond() -> (Int, Data) {
        let s = Self.state
        if request.url!.path == "/cs" {
            if !s.nodes.isEmpty { return (200, try! JSONSerialization.data(withJSONObject: [["f": s.nodes]])) }
            Self.state.urls += 1
            return (200, try! JSONSerialization.data(withJSONObject: [[
                "s": s.cipher.count, "at": attributes(s.name, key: s.key.aes), "g": "\(s.base)/dl/\(s.urls)",
            ]]))
        }
        if !s.failures.isEmpty { return (Self.state.failures.removeFirst(), Data()) }
        if s.served >= s.failAfter { return (509, Data()) }
        Self.state.served += 1
        let r = request.url!.lastPathComponent.split(separator: "-").map { Int($0)! }
        return (200, Data(s.cipher[r[0]...r[1]]))
    }
}

@Test func links() {
    let k32 = String(repeating: "A", count: 43), k16 = String(repeating: "B", count: 21) + "A"
    let l = MegaLink.findAll(in: """
    ciao https://mega.nz/file/abcd-_12#\(k32), https://mega.nz/#!abcd-_12!\(k32)
    https://mega.nz/folder/FFFFFFFF#\(k16)/folder/SSSSSSSS https://mega.nz/#F!FFFFFFFF!\(k16)
    https://mega.nz/folder/FFFFFFFF#\(k16)/file/TTTTTTTT https://mega.nz/file/abcd-_12 https://example.com/file/x
    """)
    #expect(l.map(\.kind) == [.file, .folder(subfolder: "SSSSSSSS", file: nil),
                              .folder(subfolder: nil, file: nil), .folder(subfolder: nil, file: "TTTTTTTT")])
}

@Test func linksInsideHTML() {
    let k = String(repeating: "A", count: 43)
    let html = "<a href=\"https://x.test/go?u=https%3A%2F%2Fmega.nz%2Ffile%2Fabcdefgh%23\(k)&amp;z=1\">qui</a><a href='https://mega.nz/file/abcdefgi#\(k)'>"
    #expect(MegaLink.findAll(in: html).map(\.handle) == ["abcdefgh", "abcdefgi"])
}

@Test func namesCannotEscape() {
    #expect(MegaClient.sanitize("../../etc/passwd") == ".._.._etc_passwd")
    #expect(MegaClient.sanitize("..") == "senza nome")
    #expect(MegaClient.sanitize("a\u{0}b") == "a_b")
    let long = MegaClient.sanitize(String(repeating: "è", count: 300) + ".mp4")
    #expect(long.utf8.count <= 200 && long.hasSuffix(".mp4"))
}

@Suite(.serialized) struct Transfers {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let client = MegaClient(endpoint: URL(string: "https://fake.test/cs")!, configuration: FakeMega.configuration)
    var downloader: Downloader { Downloader(client: client, configuration: FakeMega.configuration) }
    func contents() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()) ?? [] }

    @Test(arguments: [0, 1, 15, 131_072, 131_073, 9_000_001]) func roundTrip(size: Int) async throws {
        let plain = random(size)
        let file = try await client.resolve(try FakeMega.load(name: "prova.bin", plain: plain)).files[0]
        let p = TransferProgress()
        let out = try await downloader.download(file, into: dir, progress: p)
        #expect(try Data(contentsOf: out) == plain)
        #expect(p.bytes == Int64(size))
        let again = try await downloader.download(file, into: dir, progress: p)
        #expect(again.lastPathComponent == "prova (1).bin")
        #expect(contents() == ["prova (1).bin", "prova.bin"])
    }

    @Test func quotaThenResume() async throws {
        let plain = random(20_000_000)
        let file = try await client.resolve(try FakeMega.load(name: "x.bin", plain: plain)).files[0]
        FakeMega.state.failAfter = 5
        await #expect(throws: MegaError.quota(seconds: 600)) {
            try await downloader.download(file, into: dir, progress: TransferProgress())
        }
        let total = ChunkMap(size: 20_000_000).segments.count
        FakeMega.state.failAfter = .max
        FakeMega.state.served = 0
        let out = try await downloader.download(file, into: dir, progress: TransferProgress())
        #expect(try Data(contentsOf: out) == plain)
        #expect(FakeMega.state.served < total)
    }

    @Test func expiredURLAndServerErrors() async throws {
        let plain = random(3_000_000)
        let file = try await client.resolve(try FakeMega.load(name: "x.bin", plain: plain)).files[0]
        FakeMega.state.failures = [403, 503]
        let out = try await downloader.download(file, into: dir, progress: TransferProgress())
        #expect(try Data(contentsOf: out) == plain)
        #expect(FakeMega.state.urls == 3)
    }

    @Test func corruptionIsDetected() async throws {
        let file = try await client.resolve(try FakeMega.load(name: "x.bin", plain: random(500_000))).files[0]
        FakeMega.state.cipher[300_000] ^= 1
        await #expect(throws: MegaError.corrupted) {
            try await downloader.download(file, into: dir, progress: TransferProgress())
        }
        #expect(contents().isEmpty)
    }

    @Test func folderTree() async throws {
        let master = random(16)
        func node(_ h: String, _ p: String, _ t: Int, _ name: String) throws -> [String: Any] {
            let key = random(t == 0 ? 32 : 16)
            return ["h": h, "p": p, "t": t, "s": 10, "a": try attributes(name, key: t == 0 ? FileKey(key)!.aes : key),
                    "k": "ROOTROOT:" + b64(try AES128.ecbEncrypt(key, key: master))]
        }
        FakeMega.state = .init(nodes: [
            try node("ROOTROOT", "XXXXXXXX", 1, "Radice"), try node("SUBSUBSU", "ROOTROOT", 1, "Sotto"),
            try node("FILE0001", "ROOTROOT", 0, "a.txt"), try node("FILE0002", "SUBSUBSU", 0, "b.txt"),
        ])
        func paths(_ suffix: String, key: Data) async throws -> [String] {
            let l = MegaLink.findAll(in: "https://mega.nz/folder/PUBLICID#\(b64(key))\(suffix)")[0]
            return try await client.resolve(l).files.map(\.path)
        }
        #expect(try await paths("", key: master) == ["Radice/a.txt", "Radice/Sotto/b.txt"])
        #expect(try await paths("/folder/SUBSUBSU", key: master) == ["Sotto/b.txt"])
        #expect(try await paths("/file/FILE0002", key: master) == ["b.txt"])
        await #expect(throws: MegaError.badKey) { _ = try await paths("", key: random(16)) }
    }
}

/// Prova contro il vero MEGA: MEGA_LIVE_LINK='https://mega.nz/…' swift test --filter live
@Test(.enabled(if: ProcessInfo.processInfo.environment["MEGA_LIVE_LINK"] != nil)) func live() async throws {
    let proxy = ProcessInfo.processInfo.environment["MEGA_PROXY"]?.split(separator: ":").map(String.init)
    func configuration() -> URLSessionConfiguration {
        guard let p = proxy else { return .ephemeral }
        return ProxyAccount(host: p[0], port: UInt16(p[1])!, user: p[2], password: p[3]).sessionConfiguration
    }
    let client = MegaClient(configuration: configuration())
    print("LIVE raggiungibile:", await client.isReachable())
    for link in MegaLink.findAll(in: ProcessInfo.processInfo.environment["MEGA_LIVE_LINK"]!) {
        let listing = try await client.resolve(link)
        print("LIVE", listing.title, listing.files.map { "\($0.path) \($0.size)" })
        guard let file = listing.files.filter({ $0.size < 50_000_000 }).max(by: { $0.size < $1.size }) else { continue }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let p = TransferProgress()
        let out = try await Downloader(client: client, configuration: configuration()).download(file, into: dir, progress: p)
        print("LIVE OK", out.path, p.bytes)
    }
}
