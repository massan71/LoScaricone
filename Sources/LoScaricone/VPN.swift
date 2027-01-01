import Foundation
import MegaKit
import Security
import SwiftUI

/// Impostazioni VPN: la password sta nel Portachiavi, il resto nelle preferenze.
struct VPNSettings: Equatable {
    var enabled = false
    var host = VPNSettings.nordHosts[0].host
    var port = 1080
    var user = ""
    var password = ""

    static let nordHosts: [(name: String, host: String)] = [
        ("Svezia", "se.socks.nordhold.net"),
        ("Svezia – Stoccolma", "stockholm.se.socks.nordhold.net"),
        ("Stati Uniti", "us.socks.nordhold.net"),
        ("Stati Uniti – New York", "new-york.us.socks.nordhold.net"),
        ("Stati Uniti – Chicago", "chicago.us.socks.nordhold.net"),
        ("Stati Uniti – Atlanta", "atlanta.us.socks.nordhold.net"),
        ("Stati Uniti – Dallas", "dallas.us.socks.nordhold.net"),
        ("Stati Uniti – Phoenix", "phoenix.us.socks.nordhold.net"),
        ("Stati Uniti – Los Angeles", "los-angeles.us.socks.nordhold.net"),
    ]

    var isComplete: Bool { !host.isEmpty && !user.isEmpty && !password.isEmpty && (1...65535).contains(port) }
    var account: ProxyAccount {
        ProxyAccount(host: host, port: UInt16(clamping: port), user: user, password: password)
    }
    var sessionConfiguration: URLSessionConfiguration { enabled ? account.sessionConfiguration : .ephemeral }

    static func load() -> VPNSettings {
        let d = UserDefaults.standard
        var s = VPNSettings()
        s.enabled = d.bool(forKey: "vpnEnabled")
        s.host = d.string(forKey: "vpnHost") ?? s.host
        s.port = d.object(forKey: "vpnPort") as? Int ?? s.port
        s.user = d.string(forKey: "vpnUser") ?? ""
        // Se il Portachiavi nega l'accesso la password resta vuota: la VPN fallisce, non viene aggirata.
        if !s.user.isEmpty { s.password = Keychain.read() ?? "" }
        return s
    }

    var isNord: Bool { Self.nordHosts.contains { $0.host == host } }
    var serverName: String { Self.nordHosts.first { $0.host == host }?.name ?? host }

    /// Restituisce false se la password non è stata salvata nel Portachiavi. Se non è cambiata non va riscritta:
    /// potrebbe essere vuota solo perché il Portachiavi ne ha negato la lettura.
    func save(password changed: Bool) -> Bool {
        let d = UserDefaults.standard
        d.set(enabled, forKey: "vpnEnabled")
        d.set(host, forKey: "vpnHost")
        d.set(port, forKey: "vpnPort")
        d.set(user, forKey: "vpnUser")
        return !changed || Keychain.write(password)
    }
}

private enum Keychain {
    static var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Lo Scaricone VPN", kSecAttrAccount: "proxy"]
    }
    static func read() -> String? {
        var result: CFTypeRef?
        let query = item.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    static func write(_ password: String) -> Bool {
        if password.isEmpty {
            let s = SecItemDelete(item as CFDictionary)
            return s == errSecSuccess || s == errSecItemNotFound
        }
        let value: [CFString: Any] = [kSecValueData: Data(password.utf8)]
        let s = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if s == errSecItemNotFound {
            return SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) == errSecSuccess
        }
        return s == errSecSuccess
    }
}

struct VPNView: View {
    let manager: DownloadManager
    @State private var draft: VPNSettings
    @State private var custom: Bool
    @State private var testing = false
    @State private var message: (text: String, ok: Bool)?

    init(manager: DownloadManager) {
        self.manager = manager
        _draft = State(initialValue: manager.vpn)
        _custom = State(initialValue: !manager.vpn.isNord)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Usa la VPN per Lo Scaricone", isOn: $draft.enabled)
                Picker("Servizio", selection: $custom) {
                    Text("NordVPN").tag(false)
                    Text("Altro (SOCKS5)").tag(true)
                }
                .onChange(of: custom) { draft.host = custom ? "" : VPNSettings.nordHosts[0].host; draft.port = 1080 }
                if custom {
                    TextField("Server", text: $draft.host)
                    TextField("Porta", value: $draft.port, format: .number.grouping(.never))
                } else {
                    Picker("Posizione", selection: $draft.host) {
                        ForEach(VPNSettings.nordHosts, id: \.host) { Text($0.name).tag($0.host) }
                    }
                }
                TextField("Nome utente", text: $draft.user)
                SecureField("Password", text: $draft.password)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !custom {
                        Text("Servono le **credenziali di servizio**, non email e password di NordVPN. Le trovi nel tuo Nord Account: NordVPN → Configura NordVPN manualmente.")
                        Link("Apri Nord Account", destination: URL(string: "https://my.nordaccount.com/dashboard/nordvpn/")!)
                    }
                    Text("Solo il traffico di Lo Scaricone passa da qui. Se la VPN non risponde i download si fermano: l’app non torna mai alla connessione diretta.")
                }
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if testing { ProgressView().controlSize(.small) }
                if let message {
                    Text(message.text).font(.caption).foregroundStyle(message.ok ? .green : .red)
                }
                Spacer()
                Button("Prova", action: test).disabled(!draft.isComplete || testing)
                Button("Salva") {
                    message = manager.applyVPN(draft) ? ("Salvato.", true)
                        : ("Attiva per ora, ma la password non è stata salvata nel Portachiavi.", false)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft == manager.vpn || (draft.enabled && !draft.isComplete))
            }
        }
        .formStyle(.grouped)
        .onChange(of: draft) { message = nil }
        // Cambiata dalla finestra principale: qui non deve restare la versione vecchia.
        .onChange(of: manager.vpn) { draft = manager.vpn }
    }

    private func test() {
        testing = true
        message = nil
        let account = draft.account
        Task {
            let ok = await MegaClient(configuration: account.sessionConfiguration).isReachable()
            testing = false
            message = ok ? ("Funziona: MEGA risponde attraverso la VPN.", true)
                : ("Connessione non riuscita. Controlla credenziali e server.", false)
        }
    }
}
