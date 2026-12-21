import SwiftUI
import EventKit

// Calendar (P2P module "hw.unitedevice.calendarapp"). The watch's calendar app talks to a phone-side
// module over the Wear-Engine P2P channel: the phone pings it, offers a sync (command 1/1), and when
// the watch answers with its state (operate mode + minor version, command 1) the phone uploads a
// JSON file of upcoming events (file type 7, addressed to the calendar package). Events come from
// EventKit (iOS calendars permission).

@MainActor
final class CalendarFeature: WatchFeature, ObservableObject {
    @Published private(set) var accessGranted = false
    @Published private(set) var isBusy = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastIssue: String?

    private weak var host: WatchFeatureHost?
    private let eventStore = EKEventStore()
    private let enabledKey = "HuaSideload.phone.calendar.enabled"
    private let majorKey = "HuaSideload.phone.calendar.major"
    // How far ahead to sync, and an upper bound so a huge calendar never reaches the watch.
    private let horizonDays = 14
    private let maxEvents = 80

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    var watchPackages: [String] { [] }

    func attach(to host: WatchFeatureHost) {
        self.host = host
    }

    func connectionLost() {
        isBusy = false
    }

    func refreshAccessState() {
        accessGranted = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    func watchPaired() {
        refreshAccessState()
        guard enabled, accessGranted else { return }
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.kickSync()
        }
    }

    private var syncTask: Task<Void, Never>?

    func requestAccessThenSync() {
        Task {
            do {
                if #available(iOS 17.0, *) {
                    try await eventStore.requestFullAccessToEvents()
                } else {
                    _ = try await eventStore.requestAccess(to: .event)
                }
                accessGranted = true
                await kickSync()
            } catch {
                accessGranted = false
                lastIssue = "\(error)"
            }
        }
    }

    /// Offer a sync to the watch: ping the calendar app, then send "upload request". The watch answers
    /// with its state and the reply (handleP2PData) triggers the actual file upload.
    func kickSync() async {
        guard let host else { return }
        refreshAccessState()
        guard accessGranted else {
            lastIssue = L("Calendar access not granted — allow it below, then Sync again", "Takvim erişimi verilmemiş — aşağıdan izin ver, sonra tekrar senkronla")
            host.log(.info, L("Calendar sync needs EventKit access; asking first", "Takvim senkronu EventKit erişimi ister; önce soruluyor"))
            requestAccessThenSync()
            return
        }
        isBusy = true
        defer { isBusy = false }
        let ok = await host.sendP2PCommand(CalendarP2P.commandFrame(1, 1), to: CalendarP2P.package)
        if ok {
            host.log(.info, L("Calendar sync requested", "Takvim senkronu istendi"))
        } else {
            lastIssue = L("Calendar app did not answer", "Takvim uygulaması yanıt vermedi")
            host.log(.info, L("The calendar app on the watch did not answer the sync request",
                              "Saatteki takvim uygulaması senkron isteğine yanıt vermedi"))
        }
    }

    /// Incoming P2P data addressed to the calendar module.
    func handleP2PData(_ data: [UInt8], from source: String) async -> Bool {
        guard let host else { return false }
        let parsed = CalendarP2P.parseCommand(data)
        switch parsed.command {
        case 1:
            guard let sync = parsed.sync, sync.operateMode == 2 || sync.operateMode == 3 else {
                host.log(.info, L("Calendar sync offer from the watch (mode \(parsed.sync?.operateMode ?? -1))", "Saatten takvim senkron teklifi (mod \(parsed.sync?.operateMode ?? -1))"))
                return true
            }
            host.log(.info, L("Calendar: watch answered (mode \(sync.operateMode), minor \(sync.minorVersion), max \(sync.scheduleCount) events, horizon \(sync.days) d)",
                              "Takvim: saat yanıt verdi (mod \(sync.operateMode), minor \(sync.minorVersion), en çok \(sync.scheduleCount) etkinlik, \(sync.days) gün)"))
            if sync.operateMode == 3 {
                _ = await host.sendP2PCommand(CalendarP2P.commandFrame(1, 3), to: CalendarP2P.package)
            }
            await sendCalendarFile(major: sync.majorVersion, watchMinor: sync.minorVersion,
                                   maxEvents: sync.scheduleCount, days: sync.days)
            return true
        case 3:
            host.log(.info, L("Calendar event status changed on the watch (snooze/dismiss)", "Saatte takvim etkinliği durumu değişti (ertelemek/kapatmak)"))
            return true
        default:
            return false
        }
    }

    /// Uploads upcoming events as a full sync (sync flag 0), following Gadgetbridge's proven
    /// decision tree: the watch's major/minor say whether a file is needed at all; an empty result
    /// with a known up-to-date base answers "no sync required" (1/4) instead of an empty file.
    /// The file itself is the chunked sync-flag format (see CalendarP2P.calendarFileData).
    private func sendCalendarFile(major: String?, watchMinor: Int, maxEvents: Int, days: Int) async {
        guard let host else { return }
        refreshAccessState()
        guard accessGranted else {
            lastIssue = L("Calendar access not granted", "Takvim erişimi verilmemiş")
            return
        }
        isBusy = true
        defer { isBusy = false }
        let identity = self.identity()
        let majorValue = (major?.isEmpty == false ? major! : identity).trimmingCharacters(in: .whitespaces)

        // The watch's own days horizon (tag 5; Gadgetbridge defaults to 7), never above our cap.
        let horizon = days > 0 ? min(days, horizonDays) : horizonDays
        var events = fetchEvents(days: horizon)
        // scheduleCount is the maximum number of events the watch accepts.
        if maxEvents >= 0 { events = Array(events.prefix(maxEvents)) }

        let payloads = events.map { CalendarP2P.eventJSON($0, operation: CalendarP2P.operationAdd) }
        let data: [UInt8]
        var resetFirst = false
        if payloads.isEmpty {
            if watchMinor == 0, let major, !major.isEmpty {
                // The watch holds an up-to-date base and there is nothing to add.
                _ = await host.sendP2PCommand(CalendarP2P.commandFrame(1, 4), to: CalendarP2P.package)
                host.log(.info, L("No upcoming calendar events to sync", "Senkronlanacak takvim etkinliği yok"))
                return
            }
            // First sync with nothing to send: an empty full-sync file clears the watch's schedule.
            data = CalendarP2P.emptyCalendarFileData(major: majorValue)
        } else {
            data = CalendarP2P.calendarFileData(major: majorValue, events: payloads, fullSync: true)
            // Gadgetbridge's reset dance: a watch that already holds a schedule (reports a minor)
            // can ignore a full sync whose version it does not see as newer. Clear it first with an
            // empty full-sync file, then send the data.
            resetFirst = watchMinor > 0
        }

        let addressee = FileUpload.Addressee(source: CalendarP2P.module, destination: CalendarP2P.package,
                                             sourceFingerprint: "UniteDeviceManagement",
                                             destinationFingerprint: CalendarP2P.watchFingerprint)
        // The watch rejects concurrent uploads: pairing-time traffic (notification icons, faces)
        // may still be streaming, so wait for the session's upload slot, then use a retry ladder —
        // a field log showed the calendar file losing that race twice in a row at 1.5 s.
        await host.waitForUploadIdle(timeout: 30)
        if resetFirst {
            do {
                try await host.uploadFile(CalendarP2P.emptyCalendarFileData(major: majorValue),
                                          name: CalendarP2P.fileName(), type: CalendarP2P.fileType,
                                          to: addressee) { _ in }
                host.log(.info, L("Calendar: cleared the watch's previous schedule (it held minor \(watchMinor)), sending the new one",
                                  "Takvim: saatin önceki programı temizlendi (minor \(watchMinor) tutuyordu), yenisi gönderiliyor"))
                try? await Task.sleep(for: .milliseconds(500))
            } catch {
                host.log(.info, L("Calendar: the schedule reset did not upload (\(error.localizedDescription)); sending the full file anyway",
                                  "Takvim: program sıfırlama yüklenemedi (\(error.localizedDescription)); yine de tam dosya gönderiliyor"))
            }
        }
        var uploadError: Error?
        for attempt in 1...3 {
            if attempt > 1 { try? await Task.sleep(for: .seconds(attempt == 2 ? 2 : 5)) }
            do {
                try await host.uploadFile(data, name: CalendarP2P.fileName(), type: CalendarP2P.fileType,
                                          to: addressee) { _ in }
                uploadError = nil
                break
            } catch {
                uploadError = error
                if attempt < 3 {
                    host.log(.info, L("Calendar upload attempt \(attempt) failed (\(error.localizedDescription)), retrying…",
                                      "Takvim yükleme denemesi \(attempt) başarısız (\(error.localizedDescription)), yeniden deneniyor…"))
                }
            }
        }
        if let uploadError {
            lastIssue = "\(uploadError)"
            host.log(.error, L("Calendar upload failed: \(uploadError)", "Takvim yüklemesi başarısız: \(uploadError)"))
            return
        }
        lastSync = Date()
        lastIssue = nil
        let chunks = (events.count + CalendarP2P.chunkSize - 1) / CalendarP2P.chunkSize
        host.log(.success, L("📅 \(events.count) calendar events pushed to the watch (\(chunks) chunks, \(data.count) bytes)",
                             "📅 \(events.count) takvim etkinliği saate gönderildi (\(chunks) parça, \(data.count) bayt)"))
    }

    private func identity() -> String {
        let store = UserDefaults.standard
        if let existing = store.string(forKey: majorKey), !existing.isEmpty { return existing }
        let id = "HuaSideload-" + UUID().uuidString
        store.set(id, forKey: majorKey)
        return id
    }

    private func fetchEvents(days horizonDays: Int) -> [CalendarP2P.Event] {
        let start = Date()
        guard let cal = Calendar.current.date(byAdding: .day, value: horizonDays, to: start) else { return [] }
        let end = cal
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        var result: [CalendarP2P.Event] = []
        var seen = Set<String>()
        for event in eventStore.events(matching: predicate) {
            let begin = Int(event.startDate.timeIntervalSince1970 * 1000)
            let key = "\(event.eventIdentifier)_\(begin)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let reminders = event.alarms?.compactMap { alarm -> Int? in
                let offset = alarm.relativeOffset
                guard offset < 0 else { return nil }
                return Int((-offset / 60).rounded())
            } ?? []
            result.append(CalendarP2P.Event(
                eventID: event.eventIdentifier,
                begin: begin,
                end: Int((event.endDate ?? event.startDate).timeIntervalSince1970 * 1000),
                title: event.title ?? "",
                location: event.location ?? "",
                notes: event.notes ?? "",
                allDay: event.isAllDay,
                rrule: event.hasRecurrenceRules ? weeklyRule(event.recurrenceRules ?? []) : "",
                calendarID: event.calendar.calendarIdentifier,
                calendarName: event.calendar.title,
                calendarColor: colorInt(event.calendar.cgColor),
                accountName: event.calendar.source.title,
                accountType: accountTypeName(event.calendar.source.sourceType),
                reminderMinutes: reminders))
            if result.count >= maxEvents { break }
        }
        return result
    }

    // EventKit source type → the string the watch's calendar app shows as the account type
    // (Gadgetbridge fills CalendarContract.ACCOUNT_TYPE here; empty strings made the account
    // column blank on the watch).
    private func accountTypeName(_ type: EKSourceType) -> String {
        switch type {
        case .local: return "local"
        case .exchange: return "exchange"
        case .calDAV: return "caldav"
        case .mobileMe: return "mobileme"
        case .subscribed: return "subscribed"
        case .birthdays: return "birthdays"
        @unknown default: return "other"
        }
    }

    private func weeklyRule(_ rules: [EKRecurrenceRule]) -> String {
        guard let rule = rules.first else { return "" }
        let frequency: String
        switch rule.frequency {
        case .daily: frequency = "DAILY"
        case .weekly: frequency = "WEEKLY"
        case .monthly: frequency = "MONTHLY"
        case .yearly: frequency = "YEARLY"
        @unknown default: frequency = ""
        }
        guard !frequency.isEmpty else { return "" }
        var out = "FREQ=\(frequency)"
        if rule.interval > 1 { out += ";INTERVAL=\(rule.interval)" }
        let weekdayNames = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        let days = rule.daysOfTheWeek ?? []
        if !days.isEmpty {
            let codes = days.compactMap { $0.dayOfTheWeek.rawValue }
                .map { weekdayNames[max(0, min(6, Int($0) - 1))] }.joined(separator: ",")
            out += ";BYDAY=\(codes)"
        }
        return out
    }

    private func colorInt(_ color: CGColor?) -> Int {
        guard let color, let components = color.components else { return 0 }
        let r = components.count > 0 ? Int(components[0] * 255) : 0
        let g = components.count > 1 ? Int(components[1] * 255) : 0
        let b = components.count > 2 ? Int(components[2] * 255) : 0
        return r << 16 | g << 8 | b
    }

    func sections() -> AnyView {
        AnyView(CalendarSection(feature: self))
    }
}

private struct CalendarSection: View {
    @ObservedObject var feature: CalendarFeature

    var body: some View {
        Section {
            Toggle(L("Sync calendar to the watch", "Takvimi saate senkronla"), isOn: Binding(get: { feature.enabled }, set: { new in
                feature.enabled = new
                if new { Task { await feature.kickSync() } }
            }))
            Text(L("Reads your upcoming events (Calendar permission) and shows them on the watch's calendar app.",
                   "Takviminizdeki yaklaşan etkinlikleri (Takvim izniyle) okur ve saatin takvim uygulamasında gösterir."))
                .font(.caption).foregroundStyle(.secondary)
            if !feature.accessGranted {
                Button(L("Allow calendar access", "Takvim erişimine izin ver")) { feature.requestAccessThenSync() }
            } else if feature.isBusy {
                HStack { Spacer(); ProgressView().controlSize(.small); Text(L("Syncing…", "Senkronlanıyor…")).font(.caption); Spacer() }
            } else if let last = feature.lastSync {
                Label(L("Synced \(last.formatted(date: .omitted, time: .shortened))", "\(last.formatted(date: .omitted, time: .shortened)) senkronlandı"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            }
            if let issue = feature.lastIssue {
                Text(issue).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            if feature.accessGranted {
                Button(L("Sync now", "Şimdi senkronla")) { Task { await feature.kickSync() } }
            }
        } header: {
            Text(L("Calendar", "Takvim"))
        }
        .onAppear { feature.refreshAccessState() }
    }
}
