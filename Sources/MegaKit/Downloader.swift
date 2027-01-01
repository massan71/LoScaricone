import CryptoKit
import Foundation

/// Avanzamento leggibile da qualsiasi thread; l'interfaccia lo interroga periodicamente.
public final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var completed: Int64 = 0
    private var active: [Int: URLSessionTask] = [:]
    public init() {}

    public var bytes: Int64 {
        lock.withLock { completed + active.values.reduce(0) { $0 + $1.countOfBytesReceived } }
    }
    func reset(_ done: Int64) { lock.withLock { completed = done; active = [:] } }
    func begin(_ segment: Int, _ task: URLSessionTask) { lock.withLock { active[segment] = task } }
    func end(_ segment: Int, adding n: Int) {
        lock.withLock { active[segment] = nil; completed += Int64(n) }
    }
}

private final class TaskObserver: NSObject, URLSessionTaskDelegate {
    let onCreate: @Sendable (URLSessionTask) -> Void
    init(_ f: @escaping @Sendable (URLSessionTask) -> Void) { onCreate = f }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { onCreate(task) }
}

/// File parziale + registro dei blocchi completati (con il loro MAC), per riprendere dopo un'interruzione.
private final class PartialFile: @unchecked Sendable {
    private let data: Int32, journal: Int32
    private static let header = 32, entry = 17
    private(set) var macs: [Data?]

    init(_ paths: Downloader.PartialPaths, file: RemoteFile, chunkCount: Int) throws {
        data = open(paths.data.path, O_RDWR | O_CREAT, 0o644)
        journal = open(paths.journal.path, O_RDWR | O_CREAT, 0o600)
        macs = Array(repeating: nil, count: chunkCount)
        guard data >= 0, journal >= 0 else { throw Self.error() }

        let id = Data(SHA256.hash(data: file.key.raw + Data("\(file.source.handle)|\(file.size)".utf8)))
        let length = Self.header + chunkCount * Self.entry
        var old = [UInt8](repeating: 0, count: length)
        let n = pread(journal, &old, length, 0)
        var info = stat()
        fstat(data, &info)
        if n == length, Data(old[0..<Self.header]) == id, info.st_size == file.size {
            for i in 0..<chunkCount {
                let p = Self.header + i * Self.entry
                if old[p] == 1 { macs[i] = Data(old[(p + 1)..<(p + Self.entry)]) }
            }
        } else {
            guard ftruncate(journal, 0) == 0, ftruncate(journal, off_t(length)) == 0,
                  ftruncate(data, 0) == 0, ftruncate(data, off_t(file.size)) == 0 else { throw Self.error() }
            try Self.write(journal, id, at: 0)
        }
    }

    deinit {
        if data >= 0 { close(data) }
        if journal >= 0 { close(journal) }
    }

    func store(_ plain: Data, at offset: Int64, firstChunk: Int, macs new: [Data]) throws {
        try Self.write(data, plain, at: offset)
        let entries = new.reduce(into: Data()) { $0.append(1); $0.append($1) }
        try Self.write(journal, entries, at: Int64(Self.header + firstChunk * Self.entry))
    }

    private static func error() -> MegaError { .disk(String(cString: strerror(errno))) }

    private static func write(_ fd: Int32, _ d: Data, at offset: Int64) throws {
        try d.withUnsafeBytes { buf in
            var done = 0
            while done < buf.count {
                let n = pwrite(fd, buf.baseAddress! + done, buf.count - done, offset + Int64(done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw error() }
                done += n
            }
        }
    }
}

private actor URLProvider {
    let client: MegaClient, source: FileSource
    private var fetching: Task<URL, Error>?
    private var current: URL?
    init(_ c: MegaClient, _ s: FileSource) { client = c; source = s }

    /// Gli URL temporanei scadono: `expired` ne chiede uno nuovo, una volta sola per tutte le connessioni.
    func url(expired: URL? = nil) async throws -> URL {
        if let current, current != expired { return current }
        if let fetching { return try await fetching.value }
        let t = Task { try await client.downloadURL(for: source) }
        fetching = t
        defer { fetching = nil }
        let url = try await t.value
        current = url
        return url
    }
}

public final class Downloader: Sendable {
    public struct PartialPaths: Sendable {
        public let data, journal: URL
        public init(directory: URL, file: RemoteFile) {
            let base = ".\(file.source.handle).scaricone"
            data = directory.appendingPathComponent(base)
            journal = directory.appendingPathComponent(base + "-stato")
        }
        public func delete() {
            try? FileManager.default.removeItem(at: data)
            try? FileManager.default.removeItem(at: journal)
        }
    }

    private let client: MegaClient
    private let session: URLSession
    private let connections: Int
    private let limiter: RateLimiter

    public init(client: MegaClient, connections: Int = 4, limiter: RateLimiter = RateLimiter(),
                configuration: URLSessionConfiguration = .ephemeral) {
        self.client = client
        self.limiter = limiter
        self.connections = connections
        configuration.httpMaximumConnectionsPerHost = 24
        configuration.timeoutIntervalForRequest = 45
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// Scarica, decifra e verifica `file` dentro `directory`. Riprende da solo un parziale esistente.
    public func download(_ file: RemoteFile, into directory: URL, progress: TransferProgress) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let paths = PartialPaths(directory: directory, file: file)
        let map = ChunkMap(size: file.size)
        let partial = try PartialFile(paths, file: file, chunkCount: map.chunks.count)

        let saved = partial.macs
        let pending = map.segments.filter { s in s.chunks.contains { saved[$0] == nil } }
        let missing = pending.reduce(Int64(0)) { $0 + Int64($1.length) }
        progress.reset(file.size - missing)
        let space = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        // Alcuni volumi di rete riportano 0: in quel caso il controllo non è affidabile.
        if let space, space > 0, space < missing { throw MegaError.diskFull(needed: missing - space) }

        let urls = URLProvider(client, file.source)
        var macs = saved
        try await withThrowingTaskGroup(of: (Int, [Data]).self) { group in
            var queue = pending.makeIterator()
            func addNext() {
                guard let s = queue.next() else { return }
                group.addTask {
                    let result = try await self.fetch(s, map: map, file: file, urls: urls, progress: progress)
                    try partial.store(result.plain, at: s.offset, firstChunk: s.chunks.lowerBound, macs: result.macs)
                    return (s.chunks.lowerBound, result.macs)
                }
            }
            for _ in 0..<connections { addNext() }
            while let (first, new) = try await group.next() {
                for (i, m) in new.enumerated() { macs[first + i] = m }
                addNext()
            }
        }
        try Task.checkCancellation()

        guard try FileKey.combine(chunkMacs: macs.compactMap { $0 }, aes: file.key.aes) == file.key.metaMac else {
            paths.delete()
            throw MegaError.corrupted
        }
        let final = try Self.moveToFreeName(paths.data, directory: directory, name: file.name)
        try? FileManager.default.removeItem(at: paths.journal)
        return final
    }

    private func fetch(_ s: ChunkMap.Segment, map: ChunkMap, file: RemoteFile, urls: URLProvider,
                       progress: TransferProgress) async throws -> (plain: Data, macs: [Data]) {
        var attempt = 0
        var url = try await urls.url()
        // Senza limite di velocità arriva in un pezzo solo. I pezzi già ricevuti restano validi se uno fallisce.
        var received = Data()
        while true {
            do {
                let length = s.length == 0 ? 0 : try await limiter.next(s.length - received.count)
                let start = s.offset + Int64(received.count)
                let range = url.appendingPathComponent("\(start)-\(start + Int64(length) - 1)")
                let observer = TaskObserver { progress.begin(s.index, $0) }
                let (body, response) = try await session.data(for: URLRequest(url: range), delegate: observer)
                let http = response as? HTTPURLResponse
                switch http?.statusCode ?? 0 {
                case 200, 206: break
                case 509: throw MegaError.quota(seconds: http?.value(forHTTPHeaderField: "X-MEGA-Time-Left").flatMap(Int.init))
                case let c: throw MegaError.http(c)
                }
                guard body.count == length else { throw URLError(.networkConnectionLost) }
                received += body
                attempt = 0
                progress.end(s.index, adding: length)
                guard received.count == s.length else { continue }
                let plain = try AES128.ctr(received, key: file.key.aes, nonce: file.key.nonce, offset: s.offset)
                let macs = try map.chunks[s.chunks].map { c in
                    try file.key.chunkMac(Data(plain[Int(c.lowerBound - s.offset)..<Int(c.upperBound - s.offset)]))
                }
                return (plain, macs)
            } catch {
                progress.end(s.index, adding: 0)
                try Task.checkCancellation()
                attempt += 1
                guard attempt < 7 else { throw error }
                switch error {
                case MegaError.http(403), MegaError.http(404), MegaError.http(410):
                    url = try await urls.url(expired: url)
                case MegaError.http(let c) where c >= 500 || c == 429: break
                case is URLError: break
                default: throw error
                }
                try await Task.sleep(for: .milliseconds(min(500 << attempt, 15_000)))
            }
        }
    }

    /// Non sovrascrive mai: se il nome esiste già aggiunge " (1)", " (2)", …
    private static func moveToFreeName(_ from: URL, directory: URL, name: String) throws -> URL {
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        for i in 0... {
            let candidate = i == 0 ? name : "\(stem) (\(i))" + (ext.isEmpty ? "" : ".\(ext)")
            let target = directory.appendingPathComponent(candidate)
            if renamex_np(from.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            if errno == EEXIST { continue }
            if errno == ENOTSUP, !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.moveItem(at: from, to: target)
                return target
            }
            if errno != ENOTSUP { throw MegaError.disk(String(cString: strerror(errno))) }
        }
        fatalError("irraggiungibile")
    }
}
