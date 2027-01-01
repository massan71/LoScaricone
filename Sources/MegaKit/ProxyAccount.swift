import Foundation
import Network

/// Accesso a una VPN tramite il suo proxy SOCKS5 autenticato.
public struct ProxyAccount: Sendable, Equatable {
    public var host: String, port: UInt16, user: String, password: String
    public init(host: String, port: UInt16, user: String, password: String) {
        self.host = host; self.port = port; self.user = user; self.password = password
    }

    /// Se il proxy non risponde o rifiuta l'accesso le richieste falliscono: mai connessioni dirette.
    public var sessionConfiguration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 1080))
        proxy.applyCredential(username: user, password: password)
        proxy.allowFailover = false
        c.proxyConfigurations = [proxy]
        return c
    }
}
