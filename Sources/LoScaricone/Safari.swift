import AppKit

/// Legge indirizzo e contenuto delle schede di Safari tramite AppleScript
/// (macOS chiede il consenso la prima volta).
enum SafariReader {
    struct Failure: LocalizedError { let errorDescription: String? }

    private static let currentTab = """
    with timeout of 30 seconds
      tell application "Safari"
        if (count of documents) is 0 then return ""
        set out to ""
        try
          set out to (URL of front document) & linefeed
        end try
        try
          set out to out & (source of front document)
        end try
        return out
      end tell
    end timeout
    """

    private static let everyTab = """
    with timeout of 60 seconds
      tell application "Safari"
        set out to ""
        repeat with w in windows
          try
            repeat with t in tabs of w
              try
                set out to out & (URL of t) & linefeed
              end try
              try
                set out to out & (source of t) & linefeed
              end try
            end repeat
          end try
        end repeat
        return out
      end tell
    end timeout
    """

    @MainActor static func read(allTabs: Bool) async throws -> String {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty else {
            throw Failure(errorDescription: "Safari non è aperto.")
        }
        let script = "tell application \"Safari\" to count windows\n" + (allTabs ? everyTab : currentTab)
        return try await Task.detached { try run(script) }.value
    }

    private static func run(_ script: String) throws -> String {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(errorDescription: message.contains("-1743")
                ? "Lo Scaricone non ha il permesso di leggere Safari. Attivalo in Impostazioni di Sistema → Privacy e sicurezza → Automazione."
                : "Non riesco a leggere Safari: \(message)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Voce "Scarica con Lo Scaricone" nel menu Servizi: funziona sul testo selezionato in qualsiasi app.
final class ServiceProvider: NSObject {
    @MainActor @objc func grabLinks(_ board: NSPasteboard, userData: String,
                                    error: AutoreleasingUnsafeMutablePointer<NSString>) {
        // L'HTML conserva i link nascosti dietro il testo ("clicca qui").
        let types: [NSPasteboard.PasteboardType] = [.html, .string, .URL]
        let text = types.compactMap { board.string(forType: $0) }.joined(separator: "\n")
        NSApp.activate(ignoringOtherApps: true)
        DownloadManager.shared.add(text: text, confirm: true,
                                   emptyMessage: "Nessun link MEGA completo di chiave nella selezione.")
    }
}
