import AppKit
import UserNotifications

/// Cosa è successo da quando la coda ha iniziato a lavorare: diventa una sola notifica.
struct DownloadReport: Equatable {
    var completed: [String] = []
    var failed: [String] = []
    /// L'ultimo file completato, da mostrare nel Finder.
    var result: URL?
    var waitingUntil: Date?
    /// L'attesa in corso è già stata annunciata: non ripeterla a ogni tentativo.
    var announcedWait = false

    private var newWait: Date? { announcedWait ? nil : waitingUntil }
    var isEmpty: Bool { completed.isEmpty && failed.isEmpty && newWait == nil }

    var title: String {
        switch (completed.count, failed.count) {
        case (0, 0): "Download in attesa"
        case (1, 0): "Download completato"
        case (let n, 0): "\(n) download completati"
        case (0, 1): "Download non riuscito"
        case (0, let n): "\(n) download non riusciti"
        case (let ok, let ko): "Download: \(ok) completati, \(ko) non riusciti"
        }
    }
    var body: String {
        let names = failed.isEmpty ? completed : failed
        var lines: [String] = []
        if !names.isEmpty {
            lines.append(names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " e altri \(names.count - 3)" : ""))
        }
        if let newWait { lines.append("Limite di traffico MEGA raggiunto: riprendo da solo alle \(Self.time(newWait)).") }
        return lines.joined(separator: "\n")
    }

    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(.dateTime.hour().minute())
            : date.formatted(.dateTime.hour().minute().weekday(.wide))
    }
}

@MainActor
enum Notifier {
    nonisolated static let key = "notifications"
    private static let delegate = NotificationDelegate()
    private static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func start() { UNUserNotificationCenter.current().delegate = delegate }

    /// Il consenso si chiede al primo download, quando si capisce a cosa serve.
    static func requestPermission() {
        guard isEnabled else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    static func send(_ report: DownloadReport) {
        guard isEnabled, !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = report.title
        content.body = report.body
        content.sound = .default
        if let path = report.result?.path { content.userInfo = ["path": path] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// Un clic sulla notifica mostra il file nel Finder.
private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let path = response.notification.request.content.userInfo["path"] as? String else { return }
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }
}
