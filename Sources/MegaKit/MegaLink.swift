import Foundation

public struct MegaLink: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case file
        case folder(subfolder: String?, file: String?)
    }
    public let kind: Kind
    public let handle: String
    public let key: Data

    /// Trova tutti i link MEGA in un testo qualsiasi (formato nuovo e vecchio), senza duplicati.
    public static func findAll(in original: String) -> [MegaLink] {
        // Molti siti passano da un redirect con l'indirizzo codificato (https%3A%2F%2Fmega.nz…).
        var text = original
        for (code, char) in [("%3A", ":"), ("%2F", "/"), ("%23", "#"), ("%21", "!")] {
            text = text.replacingOccurrences(of: code, with: char, options: .caseInsensitive)
        }
        let host = #"https?://(?:www\.)?mega(?:\.co)?\.(?:nz|io|app)/"#
        let modern = host + #"(file|folder)/([\w-]{8})#([\w-]{43}|[\w-]{22})(?![\w-])(?:/(file|folder)/([\w-]{8}))?"#
        let legacy = host + #"#(F?)!([\w-]{8})!([\w-]{43}|[\w-]{22})(?![\w-])(?:([!?])([\w-]{8}))?"#
        var found: [(Int, MegaLink)] = []
        for (pattern, folderTag, fileTag) in [(modern, "folder", "file"), (legacy, "F", "?")] {
            let re = try! NSRegularExpression(pattern: pattern)
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                func g(_ i: Int) -> String? {
                    m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
                }
                let isFolder = g(1) == folderTag
                guard let h = g(2), let key = Data(megaBase64: g(3)!), key.count == (isFolder ? 16 : 32)
                else { continue }
                let sub = g(5), subIsFile = g(4) == fileTag
                let kind: Kind = isFolder
                    ? .folder(subfolder: subIsFile ? nil : sub, file: subIsFile ? sub : nil) : .file
                found.append((m.range.location, MegaLink(kind: kind, handle: h, key: key)))
            }
        }
        var seen = Set<MegaLink>()
        return found.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }
}
