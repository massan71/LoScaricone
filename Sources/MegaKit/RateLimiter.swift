import Foundation

/// Limite di velocità comune a tutti i download. Non rallenta una richiesta già partita (il sistema
/// continuerebbe a riceverla): chiede pezzi piccoli e li distanzia, così il limite vale davvero sulla linea.
public final class RateLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private var limit: Int64 = 0
    /// Quando la linea avrà smaltito ciò che è già stato chiesto.
    private var free = ContinuousClock.now

    public init() {}

    /// Byte al secondo; 0 = nessun limite. Vale dalla prossima richiesta, anche per i download in corso.
    public var bytesPerSecond: Int64 {
        get { lock.withLock { limit } }
        set { lock.withLock { limit = max(0, newValue); free = .now } }
    }

    /// Aspetta il proprio turno e restituisce quanti byte chiedere, al massimo `wanted`.
    func next(_ wanted: Int) async throws -> Int {
        while true {
            let (grant, wait): (Int, Duration) = lock.withLock {
                guard limit > 0 else { return (wanted, .zero) }
                let now = ContinuousClock.now
                guard free <= now else { return (0, free - now) }
                // Circa otto pezzi al secondo: abbastanza piccoli da non occupare la linea a raffiche.
                let n = min(wanted, max(32 << 10, Int(limit / 8)))
                free = max(free, now - .milliseconds(100)) + .seconds(Double(n) / Double(limit))
                return (n, .zero)
            }
            if grant > 0 { return grant }
            // Attese brevi, per accorgersi subito se il limite cambia.
            try await Task.sleep(for: min(wait, .milliseconds(200)))
        }
    }
}
