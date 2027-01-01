import Foundation

/// Da dove si ottiene l'URL temporaneo di un file.
public enum FileSource: Codable, Sendable, Hashable {
    case publicFile(handle: String)
    case folderNode(folder: String, node: String)
    public var handle: String {
        switch self { case .publicFile(let h), .folderNode(_, let h): h }
    }
}

public struct RemoteFile: Codable, Sendable, Hashable, Identifiable {
    public let source: FileSource
    public let key: FileKey
    public let name: String
    /// Cartelle che contengono il file, a partire dalla radice del link.
    public let folders: [String]
    public let size: Int64
    public var id: FileSource { source }
    public var path: String { (folders + [name]).joined(separator: "/") }
}

public struct RemoteListing: Sendable {
    public let title: String
    public let files: [RemoteFile]
}

public actor MegaClient {
    private let endpoint: URL
    private let session: URLSession
    private var sequence = Int.random(in: 0..<1_000_000_000)

    public static let defaultEndpoint = URL(string: "https://g.api.mega.co.nz/cs")!

    public init(endpoint: URL = defaultEndpoint,
                configuration: URLSessionConfiguration = .ephemeral) {
        self.endpoint = endpoint
        session = URLSession(configuration: configuration)
    }

    deinit { session.finishTasksAndInvalidate() }

    // MARK: Operazioni

    /// Vero se l'API di MEGA risponde, qualunque cosa risponda.
    public func isReachable() async -> Bool {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = Data("[]".utf8)
        return (try? await session.data(for: request)) != nil
    }

    public func resolve(_ link: MegaLink) async throws -> RemoteListing {
        switch link.kind {
        case .file:
            guard let key = FileKey(link.key) else { throw MegaError.badKey }
            let r = try await call(["a": "g", "p": link.handle, "ssl": 2])
            guard let size = Self.int(r["s"]), size >= 0, let at = r["at"] as? String
            else { throw MegaError.badResponse }
            guard let name = Self.name(at, key: key.aes) else { throw MegaError.badKey }
            let file = RemoteFile(source: .publicFile(handle: link.handle), key: key,
                                  name: Self.sanitize(name), folders: [], size: size)
            return RemoteListing(title: file.name, files: [file])
        case .folder(let subfolder, let file):
            let r = try await call(["a": "f", "c": 1, "r": 1, "ca": 1], folder: link.handle)
            guard let nodes = r["f"] as? [[String: Any]] else { throw MegaError.badResponse }
            return try Self.listing(nodes: nodes, link: link, subfolder: subfolder, onlyFile: file)
        }
    }

    public func downloadURL(for source: FileSource) async throws -> URL {
        let r = switch source {
        case .publicFile(let h): try await call(["a": "g", "g": 1, "p": h, "ssl": 2])
        case .folderNode(let f, let n): try await call(["a": "g", "g": 1, "n": n, "ssl": 2], folder: f)
        }
        if let e = Self.int(r["e"]), e < 0 { throw Self.apiError(Int(e), r) }
        guard let s = r["g"] as? String, let url = URL(string: s) else { throw MegaError.badResponse }
        return url
    }

    // MARK: Trasporto

    private func call(_ command: [String: Any], folder: String? = nil) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: [command])
        var attempt = 0
        while true {
            do { return try await send(body, folder: folder) } catch {
                let transient: Bool = switch error {
                case MegaError.api(let c): c == -3 || c == -4 || c == -18
                case MegaError.http(let c): c >= 500
                case let e as URLError: e.code != .cancelled && e.code != .notConnectedToInternet
                default: false
                }
                attempt += 1
                guard transient, attempt < 5 else { throw error }
                try await Task.sleep(for: .milliseconds(500 << attempt))
            }
        }
    }

    private func send(_ body: Data, folder: String?) async throws -> [String: Any] {
        sequence += 1
        var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "id", value: String(sequence))]
        if let folder { parts.queryItems!.append(URLQueryItem(name: "n", value: folder)) }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 402 { throw MegaError.verificationRequired }
        guard status == 200 else { throw MegaError.http(status) }
        let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        let first = (json as? [Any])?.first ?? json
        if let code = Self.int(first) { throw Self.apiError(Int(code), [:]) }
        guard let object = first as? [String: Any] else { throw MegaError.badResponse }
        if let code = Self.int(object["err"]), code < 0 { throw Self.apiError(Int(code), object) }
        return object
    }

    private static func apiError(_ code: Int, _ r: [String: Any]) -> MegaError {
        code == -17 ? .quota(seconds: int(r["tl"]).map(Int.init)) : .api(code)
    }

    private static func int(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value }

    // MARK: Attributi e cartelle

    private static func name(_ attributes: String, key: Data) -> String? {
        guard let enc = Data(megaBase64: attributes), !enc.isEmpty, enc.count % 16 == 0,
              let dec = try? AES128.cbcDecrypt(enc, key: key),
              dec.starts(with: Data("MEGA{".utf8)) else { return nil }
        let json = dec.dropFirst(4).prefix { $0 != 0 }
        let object = (try? JSONSerialization.jsonObject(with: Data(json))) as? [String: Any]
        return object?["n"] as? String
    }

    /// I nomi arrivano da sconosciuti: mai permettere di uscire dalla cartella di destinazione.
    static func sanitize(_ name: String) -> String {
        var s = String(String.UnicodeScalarView(name.unicodeScalars.map {
            $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control ? "_" : $0
        })).trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s.allSatisfy({ $0 == "." }) { s = "senza nome" }
        guard s.utf8.count > 200 else { return s }
        let ext = (s as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 20 ? "" : "." + ext
        var base = suffix.isEmpty ? s : String(s.dropLast(suffix.count))
        while base.utf8.count + suffix.utf8.count > 200 { base.removeLast() }
        return base + suffix
    }

    private static func listing(nodes: [[String: Any]], link: MegaLink,
                                subfolder: String?, onlyFile: String?) throws -> RemoteListing {
        struct Node { let handle, parent, name: String; let isFolder: Bool; let size: Int64; let key: Data }
        var table: [String: Node] = [:]
        for n in nodes {
            guard let h = n["h"] as? String, let type = int(n["t"]), type == 0 || type == 1,
                  let keys = n["k"] as? String, let at = n["a"] as? String else { continue }
            // "k" può contenere più coppie "handle:chiave": vale quella che decifra gli attributi.
            for pair in keys.split(separator: "/") {
                guard let b64 = pair.split(separator: ":").last, let enc = Data(megaBase64: String(b64)),
                      enc.count == (type == 0 ? 32 : 16),
                      let key = try? AES128.ecbDecrypt(enc, key: link.key),
                      let name = name(at, key: type == 0 ? FileKey(key)!.aes : key) else { continue }
                table[h] = Node(handle: h, parent: n["p"] as? String ?? "", name: sanitize(name),
                                isFolder: type == 1, size: max(0, int(n["s"]) ?? 0), key: key)
                break
            }
        }
        guard !table.isEmpty else { throw nodes.isEmpty ? MegaError.api(-9) : MegaError.badKey }
        let rootHandle = subfolder ?? nodes.first?["h"] as? String ?? ""
        guard let root = table[rootHandle], root.isFolder else { throw MegaError.api(-9) }

        var files: [RemoteFile] = []
        for node in table.values where !node.isFolder && (onlyFile == nil || onlyFile == node.handle) {
            var folders: [String] = [], current = node.parent, visited = Set<String>()
            while current != rootHandle, let p = table[current], visited.insert(current).inserted {
                folders.insert(p.name, at: 0)
                current = p.parent
            }
            guard current == rootHandle, let key = FileKey(node.key) else { continue }
            files.append(RemoteFile(source: .folderNode(folder: link.handle, node: node.handle), key: key,
                                    name: node.name, folders: onlyFile == nil ? [root.name] + folders : [],
                                    size: node.size))
        }
        if onlyFile != nil, files.isEmpty { throw MegaError.api(-9) }
        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return RemoteListing(title: root.name, files: files)
    }
}
