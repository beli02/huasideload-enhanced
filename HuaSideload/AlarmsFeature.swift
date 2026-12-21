import SwiftUI

// Alarms (service 0x08). iOS has no public API for the stock Clock app, so the app owns its
// alarm list (up to 5 slots, stored locally) and keeps the watch in sync with it: pushed on
// connect and on every change (0x08/0x01), read back to seed a fresh install (0x08/0x03),
// and answered when the watch's alarm app asks for the list.

@MainActor
final class AlarmsFeature: WatchFeature, ObservableObject {
    @Published var alarms: [AlarmService.EventAlarm] = []
    @Published private(set) var isBusy = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastIssue: String?

    private weak var host: WatchFeatureHost?
    private let store = UserDefaults.standard
    private let alarmsKey = "HuaSideload.phone.alarms"
    private let seededKey = "HuaSideload.phone.alarms.seeded"

    var watchPackages: [String] { [] }

    init() {
        load()
    }

    private func load() {
        if let data = store.data(forKey: alarmsKey),
           let decoded = try? JSONDecoder().decode([AlarmService.EventAlarm].self, from: data) {
            alarms = decoded.sorted { $0.index < $1.index }
        } else {
            alarms = []
        }
    }

    private func persist() {
        alarms.sort { $0.index < $1.index }
        if let data = try? JSONEncoder().encode(alarms) {
            store.set(data, forKey: alarmsKey)
        }
    }

    func attach(to host: WatchFeatureHost) {
        self.host = host
    }

    func connectionLost() {
        isBusy = false
    }

    func watchPaired() {
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            // Seed a fresh install from whatever is on the watch.
            if !store.bool(forKey: seededKey), await self.readFromWatch(adoptOnlyIfEmpty: true) {
                store.set(true, forKey: seededKey)
            }
            await self.pushToWatch()
        }
    }

    func watchRequestedAlarms() {
        // The watch opened its alarm app: answer with the current list.
        guard let host else { return }
        host.sendCommand(AlarmService.serviceId, AlarmService.eventListCommand, AlarmService.listResponseTLV(alarms: alarms))
        host.log(.info, L("Sent the alarm list to the watch", "Saatte alarm listesi gönderildi"))
    }

    // MARK: - Editing (called by the UI)

    func toggle(_ alarm: AlarmService.EventAlarm) {
        guard let i = alarms.firstIndex(where: { $0.index == alarm.index }) else { return }
        alarms[i].enabled.toggle()
        persist()
        pushSoon()
    }

    func update(_ alarm: AlarmService.EventAlarm) {
        guard let i = alarms.firstIndex(where: { $0.index == alarm.index }) else { return }
        alarms[i] = alarm
        persist()
        pushSoon()
    }

    func add() {
        guard alarms.count < AlarmService.maxEventAlarms else { return }
        var used = Set(alarms.map(\.index))
        var slot = 1
        while used.contains(slot) { slot += 1 }
        alarms.append(.empty(at: slot))
        persist()
        pushSoon()
    }

    func remove(at index: Int) {
        guard index >= 0, index < alarms.count else { return }
        alarms.remove(at: index)
        persist()
        pushSoon()
    }

    func remove(_ alarm: AlarmService.EventAlarm) {
        remove(at: alarms.firstIndex { $0.index == alarm.index } ?? -1)
    }

    // MARK: - Sync

    private var syncTask: Task<Void, Never>?

    private func pushSoon() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            await self?.pushToWatch()
        }
    }

    func pushToWatch() async {
        guard let host else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let reply = try await host.requestCommand(AlarmService.serviceId, AlarmService.eventCommand,
                                                      AlarmService.writeRequest(alarms: alarms),
                                                      label: L("Set alarms", "Alarmları ayarla"), timeout: 8)
            if reply.resultCode == HuaweiPacket.resultSuccess {
                lastSync = Date()
                lastIssue = nil
                host.log(.success, L("Alarms set on the watch (\(alarms.count))", "Saat alarmları ayarlandı (\(alarms.count))"))
            } else {
                lastIssue = String(format: "0x%X", reply.resultCode ?? 0)
                host.log(.error, String(format: L("Alarm write result 0x%X", "Alarm yazma sonucu 0x%X"), reply.resultCode ?? 0))
            }
        } catch {
            lastIssue = "\(error)"
            host.log(.error, L("Alarm write failed: \(error)", "Alarm yazılamadı: \(error)"))
        }
    }

    /// Reads the watch's current list (0x08/0x03 request). When adoptOnlyIfEmpty, stores it only if the app has none.
    func readFromWatch(adoptOnlyIfEmpty: Bool) async -> Bool {
        guard let host else { return false }
        do {
            let reply = try await host.requestCommand(AlarmService.serviceId, AlarmService.eventListCommand,
                                                      HuaweiTLV().with(0x01),
                                                      label: L("Read alarms", "Alarmları oku"), timeout: 8)
            let found = AlarmService.parseEventList(reply.tlv ?? HuaweiTLV())
            if found.isEmpty { return true }
            if adoptOnlyIfEmpty && !alarms.isEmpty { return true }
            alarms = found
            persist()
            host.log(.info, L("Read \(found.count) alarm(s) from the watch", "Saatten \(found.count) alarm okundu"))
            return true
        } catch {
            host.log(.info, L("Could not read alarms: \(error)", "Alarmlar okunamadı: \(error)"))
            return false
        }
    }

    func sections() -> AnyView {
        AnyView(AlarmsSection(feature: self))
    }
}

private struct AlarmsSection: View {
    @ObservedObject var feature: AlarmsFeature
    @State private var editing: AlarmService.EventAlarm?

    var body: some View {
        Section {
            Text(L("The app keeps the watch's alarms in sync. iOS gives no API for Apple's Clock app, so alarms live here.",
                   "Uygulama saatteki alarmları senkron tutar. iOS, Apple'ın Saat uygulaması için API vermez; alarmlar burada durur."))
                .font(.caption).foregroundStyle(.secondary)

            ForEach(feature.alarms) { alarm in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alarm.timeText).font(.title3).monospacedDigit()
                        if !alarm.name.isEmpty { Text(alarm.name).font(.caption).foregroundStyle(.secondary) }
                        if alarm.repeatBitmask != 0 { Text(days(alarm.repeatBitmask)).font(.caption2).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { alarm.enabled }, set: { _ in feature.toggle(alarm) }))
                        .labelsHidden()
                    Button { editing = alarm } label: { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.borderless)
                }
            }
            .onDelete { offsets in if let i = offsets.first { feature.remove(at: i) } }

            if feature.alarms.count < AlarmService.maxEventAlarms {
                Button(L("Add alarm", "Alarm ekle")) { feature.add() }
            }

            if feature.isBusy {
                HStack { Spacer(); ProgressView().controlSize(.small); Text(L("Syncing…", "Senkronlanıyor…")).font(.caption); Spacer() }
            } else if let last = feature.lastSync {
                Label(L("Synced \(last.formatted(date: .omitted, time: .shortened))", "\(last.formatted(date: .omitted, time: .shortened)) senkronlandı"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            }
            if let issue = feature.lastIssue {
                Text(issue).font(.caption).foregroundStyle(.red).lineLimit(2)
            }

            Button(L("Push alarms to watch", "Alarmları saate gönder")) {
                Task { await feature.pushToWatch() }
            }
            Button(L("Read alarms from watch", "Alarmları saatten oku")) {
                Task { _ = await feature.readFromWatch(adoptOnlyIfEmpty: false) }
            }
        } header: {
            Text(L("Alarms", "Alarmlar"))
        }
        .sheet(item: $editing) { alarm in
            AlarmEditorView(feature: feature, alarm: alarm)
        }
    }

    private func days(_ mask: UInt8) -> String {
        let names = [L("Mon", "Pzt"), L("Tue", "Sal"), L("Wed", "Çar"), L("Thu", "Per"), L("Fri", "Cum"), L("Sat", "Cmt"), L("Sun", "Paz")]
        let used = names.enumerated().compactMap { (mask & (1 << $0.offset)) != 0 ? $0.element : nil }
        return used.isEmpty ? "" : used.joined(separator: " ")
    }
}

private struct DayOption: Hashable {
    let bit: UInt8
    let name: String
    init(_ bit: UInt8, _ name: String) { self.bit = bit; self.name = name }
}

private struct AlarmEditorView: View {
    @ObservedObject var feature: AlarmsFeature
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AlarmService.EventAlarm

    init(feature: AlarmsFeature, alarm: AlarmService.EventAlarm) {
        self.feature = feature
        _draft = State(initialValue: alarm)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Picker("", selection: $draft.hour) { ForEach(0..<24) { Text("\($0)").tag($0) } }.pickerStyle(.wheel).frame(width: 70)
                        Text(":").font(.title).foregroundStyle(.secondary)
                        Picker("", selection: $draft.minute) { ForEach(0..<60) { Text(String(format: "%02d", $0)).tag($0) } }.pickerStyle(.wheel).frame(width: 70)
                    }
                    Toggle(L("Enabled", "Açık"), isOn: $draft.enabled)
                    TextField(L("Label (optional)", "Etiket (isteğe bağlı)"), text: $draft.name)
                }
                Section(L("Repeat", "Tekrarla")) {
                    let days: [DayOption] = [
                        DayOption(0x01, L("Monday", "Pazartesi")), DayOption(0x02, L("Tuesday", "Salı")),
                        DayOption(0x04, L("Wednesday", "Çarşamba")), DayOption(0x08, L("Thursday", "Perşembe")),
                        DayOption(0x10, L("Friday", "Cuma")), DayOption(0x20, L("Saturday", "Cumartesi")),
                        DayOption(0x40, L("Sunday", "Pazar")),
                    ]
                    ForEach(days, id: \.bit) { day in
                        Toggle(day.name, isOn: Binding(get: { draft.repeatBitmask & day.bit != 0 }, set: { on in
                            draft.repeatBitmask = on ? draft.repeatBitmask | day.bit : draft.repeatBitmask & ~day.bit
                        }))
                    }
                }
            }
            .navigationTitle(L("Edit alarm", "Alarmı düzenle"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Save", "Kaydet")) { feature.update(draft); dismiss() }
                }
            }
        }
    }
}
