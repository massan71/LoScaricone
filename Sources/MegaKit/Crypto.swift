import CommonCrypto
import Foundation

extension Data {
    /// Base64 "URL safe" senza padding, come usato da MEGA.
    public init?(megaBase64 s: String) {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        self.init(base64Encoded: t)
    }

    static func ^ (a: Data, b: Data) -> Data { Data(zip(a, b).map { $0 ^ $1 }) }
}

enum AES128 {
    static func crypt(
        _ op: CCOperation, mode: CCMode, key: Data, iv: Data? = nil, _ input: Data
    ) throws -> Data {
        precondition(key.count == 16 && (iv == nil || iv!.count == 16))
        if input.isEmpty { return Data() }
        var ref: CCCryptorRef?
        let ivBytes = iv.map { [UInt8]($0) } ?? [UInt8](repeating: 0, count: 16)
        let options = mode == CCMode(kCCModeCTR) ? CCModeOptions(kCCModeOptionCTR_BE) : 0
        let created = CCCryptorCreateWithMode(
            op, mode, CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
            ivBytes, [UInt8](key), 16, nil, 0, 0, options, &ref)
        guard created == kCCSuccess, let ref else { throw MegaError.badKey }
        defer { CCCryptorRelease(ref) }

        var output = Data(count: input.count)
        var moved = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { inp in
                CCCryptorUpdate(ref, inp.baseAddress, inp.count, out.baseAddress, out.count, &moved)
            }
        }
        guard status == kCCSuccess, moved == input.count else { throw MegaError.corrupted }
        return output
    }

    static func ecbDecrypt(_ d: Data, key: Data) throws -> Data {
        try crypt(CCOperation(kCCDecrypt), mode: CCMode(kCCModeECB), key: key, d)
    }
    static func ecbEncrypt(_ d: Data, key: Data) throws -> Data {
        try crypt(CCOperation(kCCEncrypt), mode: CCMode(kCCModeECB), key: key, d)
    }
    static func cbcDecrypt(_ d: Data, key: Data) throws -> Data {
        try crypt(CCOperation(kCCDecrypt), mode: CCMode(kCCModeCBC), key: key, d)
    }
    static func cbcEncrypt(_ d: Data, key: Data, iv: Data) throws -> Data {
        try crypt(CCOperation(kCCEncrypt), mode: CCMode(kCCModeCBC), key: key, iv: iv, d)
    }
    /// CTR: cifrare e decifrare sono la stessa operazione. `offset` deve essere multiplo di 16.
    static func ctr(_ d: Data, key: Data, nonce: Data, offset: Int64) throws -> Data {
        precondition(offset % 16 == 0)
        let counter = withUnsafeBytes(of: UInt64(offset / 16).bigEndian) { Data($0) }
        return try crypt(CCOperation(kCCEncrypt), mode: CCMode(kCCModeCTR), key: key, iv: nonce + counter, d)
    }
}

/// Chiave di un file MEGA (32 byte): chiave AES, nonce e MAC atteso del contenuto.
public struct FileKey: Codable, Sendable, Hashable {
    public let raw: Data
    public init?(_ raw: Data) {
        guard raw.count == 32 else { return nil }
        self.raw = Data(raw)
    }
    var aes: Data { Data(raw.prefix(16)) ^ Data(raw.suffix(16)) }
    var nonce: Data { Data(raw[16..<24]) }
    var metaMac: Data { Data(raw[24..<32]) }

    func chunkMac(_ plain: Data) throws -> Data {
        var padded = plain
        let extra = padded.count % 16
        if extra != 0 { padded.append(Data(count: 16 - extra)) }
        return Data(try AES128.cbcEncrypt(padded, key: aes, iv: nonce + nonce).suffix(16))
    }

    static func combine(chunkMacs: [Data], aes: Data) throws -> Data {
        var mac = Data(count: 16)
        for m in chunkMacs { mac = try AES128.ecbEncrypt(mac ^ m, key: aes) }
        return (Data(mac[0..<4]) ^ Data(mac[4..<8])) + (Data(mac[8..<12]) ^ Data(mac[12..<16]))
    }
}

/// Suddivisione in blocchi definita dal protocollo: 128K, 256K, … 1M, poi sempre 1M.
struct ChunkMap {
    struct Segment: Sendable { let index: Int; let chunks: Range<Int>; let offset: Int64; let length: Int }
    private(set) var chunks: [Range<Int64>] = []
    private(set) var segments: [Segment] = []

    init(size: Int64, segmentSize: Int64 = 2 << 20) {
        var pos: Int64 = 0, step: Int64 = 128 << 10
        while pos < size {
            let end = min(pos + step, size)
            chunks.append(pos..<end)
            pos = end
            step = min(step + (128 << 10), 1 << 20)
        }
        var first = 0
        for i in chunks.indices {
            let start = chunks[first].lowerBound, end = chunks[i].upperBound
            if end - start >= segmentSize || i == chunks.count - 1 {
                segments.append(Segment(index: segments.count, chunks: first..<(i + 1),
                                        offset: start, length: Int(end - start)))
                first = i + 1
            }
        }
    }
}
