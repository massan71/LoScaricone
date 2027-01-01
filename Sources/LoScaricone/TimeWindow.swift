import SwiftUI

/// Fascia oraria in cui si può scaricare, in minuti dalla mezzanotte. Può passare la mezzanotte.
struct TimeWindow: Equatable {
    var enabled = false
    var start = 1 * 60
    var end = 7 * 60

    func allows(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, start != end else { return true }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minute = c.hour! * 60 + c.minute!
        return start < end ? (start..<end).contains(minute) : minute >= start || minute < end
    }

    static func date(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now) ?? .now
    }
    static func text(_ minute: Int) -> String { date(minute).formatted(.dateTime.hour().minute()) }

    static func load(_ d: UserDefaults) -> TimeWindow {
        var w = TimeWindow()
        w.enabled = d.bool(forKey: "windowEnabled")
        w.start = d.object(forKey: "windowStart") as? Int ?? w.start
        w.end = d.object(forKey: "windowEnd") as? Int ?? w.end
        return w
    }
    func save(_ d: UserDefaults) {
        d.set(enabled, forKey: "windowEnabled")
        d.set(start, forKey: "windowStart")
        d.set(end, forKey: "windowEnd")
    }
}

struct TimeWindowSettings: View {
    @Bindable var manager: DownloadManager

    var body: some View {
        Section {
            Toggle(isOn: $manager.window.enabled) {
                Text("Scarica solo in una fascia oraria")
                Text("Fuori orario i download si fermano e riprendono da soli. Perché partano di notte il Mac deve essere acceso: attiva anche “Tieni sveglio il Mac”.")
            }
            if manager.window.enabled {
                picker("Dalle", $manager.window.start)
                picker("Alle", $manager.window.end)
            }
        }
    }

    private func picker(_ title: String, _ minute: Binding<Int>) -> some View {
        DatePicker(title, selection: Binding(get: { TimeWindow.date(minute.wrappedValue) }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minute.wrappedValue = c.hour! * 60 + c.minute!
        }), displayedComponents: .hourAndMinute)
    }
}

/// Spiega perché la coda è ferma e permette di non aspettare.
struct HeldBanner: View {
    let manager: DownloadManager
    var body: some View {
        HStack {
            Label("Si scarica dalle \(TimeWindow.text(manager.window.start)) alle \(TimeWindow.text(manager.window.end))", systemImage: "moon.zzz")
            Spacer()
            Button("Scarica adesso") { manager.downloadNow() }
                .help("Ignora la fascia oraria finché la coda non è finita")
        }
    }
}
