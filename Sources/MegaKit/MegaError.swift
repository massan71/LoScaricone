import Foundation

public enum MegaError: LocalizedError, Equatable {
    case api(Int)
    case http(Int)
    case quota(seconds: Int?)
    case badKey, badResponse, corrupted, verificationRequired
    case diskFull(needed: Int64)
    case disk(String)

    public var errorDescription: String? {
        switch self {
        case .api(-9), .api(-2): "File o cartella inesistente, oppure link non valido."
        case .api(-16): "Link bloccato: l'account che lo ha condiviso è sospeso o il contenuto è stato rimosso."
        case .api(-11): "Accesso negato da MEGA."
        case .api(-8): "Il link è scaduto."
        case .api(-18), .api(-3), .api(-4): "MEGA è temporaneamente non disponibile. Riprova tra poco."
        case .api(let c): "Errore MEGA (\(c))."
        case .http(let c): "Il server ha risposto con l'errore HTTP \(c)."
        case .quota(let s):
            if let s, s > 0 {
                "Limite di traffico MEGA raggiunto. Riprova tra circa \(max(1, (s + 59) / 60)) minuti."
            } else {
                "Limite di traffico MEGA raggiunto. Riprova più tardi."
            }
        case .badKey: "La chiave di decifratura nel link non è corretta."
        case .badResponse: "Risposta inattesa da MEGA."
        case .corrupted: "Verifica di integrità fallita: il file scaricato è danneggiato. Riprova da capo."
        case .verificationRequired: "MEGA richiede una verifica aggiuntiva per questa connessione. Riprova più tardi."
        case .diskFull(let n): "Spazio insufficiente: servono ancora \(n.formatted(.byteCount(style: .file)))."
        case .disk(let m): "Errore di scrittura su disco: \(m)"
        }
    }
}
