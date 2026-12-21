import SwiftUI
import Contacts

// Contacts (service 0x03). Reads the user's contacts (Contacts framework, iOS permission) and pushes
// them to the watch's Contacts app: ask how many slots the watch keeps (0x03/0x02), then set them
// (0x03/0x01). Pushed automatically on connect once access is granted, and on demand.

@MainActor
final class ContactsFeature: WatchFeature, ObservableObject {
    @Published private(set) var accessGranted = false
    @Published private(set) var contactCount = 0
    @Published private(set) var isBusy = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastIssue: String?

    private weak var host: WatchFeatureHost?
    private let contactStore = CNContactStore()
    private let enabledKey = "HuaSideload.phone.contacts.enabled"
    let defaultSlotCount = 20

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
        accessGranted = CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    func watchPaired() {
        refreshAccessState()
        guard enabled, accessGranted else { return }
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.push()
        }
    }

    func requestAccessThenPush() {
        Task {
            do {
                let granted = (try? await contactStore.requestAccess(for: .contacts)) ?? false
                accessGranted = granted
                if granted { await push() }
                else { lastIssue = L("Contacts access denied", "Kişi erişimi reddedildi") }
            }
        }
    }

    private var syncTask: Task<Void, Never>?

    func push() async {
        guard let host else { return }
        refreshAccessState()
        guard accessGranted else {
            lastIssue = L("Contacts access not granted", "Kişi erişimi verilmemiş")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            // 1. how many slots the watch keeps
            var maxCount = defaultSlotCount
            if let reply = try? await host.requestCommand(ContactsService.serviceId, ContactsService.countCommand,
                                                          ContactsService.countRequest(),
                                                          label: L("Contacts slots", "Kişi yuvaları"), timeout: 6),
               let parsed = ContactsService.parseMaxCount(reply.tlv ?? HuaweiTLV()) {
                maxCount = parsed
            }
            // 2. fetch and trim
            let contacts = try fetchContacts()
            let trimmed = Array(contacts.prefix(max(1, maxCount)))
            contactCount = trimmed.count
            // 3. set them
            let reply = try await host.requestCommand(ContactsService.serviceId, ContactsService.setCommand,
                                                      ContactsService.setRequest(contacts: trimmed, maxCount: maxCount),
                                                      label: L("Set contacts", "Kişileri ayarla"), timeout: 10)
            if reply.resultCode == HuaweiPacket.resultSuccess {
                lastSync = Date()
                lastIssue = nil
                host.log(.success, L("👤 Contacts pushed to the watch (\(trimmed.count))", "👤 Kişiler saate gönderildi (\(trimmed.count))"))
            } else {
                lastIssue = String(format: "0x%X", reply.resultCode ?? 0)
                host.log(.error, L("Contacts result 0x%X", "Kişi sonucu 0x%X"))
            }
        } catch {
            lastIssue = "\(error)"
            host.log(.error, L("Contacts push failed: \(error)", "Kişiler gönderilemedi: \(error)"))
        }
    }

    private func fetchContacts() throws -> [ContactsService.Contact] {
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .givenName
        var result: [ContactsService.Contact] = []
        try contactStore.enumerateContacts(with: request) { contact, _ in
            guard let number = contact.phoneNumbers.first?.value.stringValue else { return }
            let name = [contact.givenName, contact.familyName]
                .filter { !$0.isEmpty }.joined(separator: " ")
            guard !name.isEmpty else { return }
            result.append(ContactsService.Contact(name: name, number: number))
        }
        return result
    }

    func sections() -> AnyView {
        AnyView(ContactsSection(feature: self))
    }
}

private struct ContactsSection: View {
    @ObservedObject var feature: ContactsFeature

    var body: some View {
        Section {
            Toggle(L("Sync contacts to the watch", "Kişileri saate senkronla"), isOn: Binding(get: { feature.enabled }, set: { new in
                feature.enabled = new
                if new { Task { await feature.push() } }
            }))
            if !feature.accessGranted {
                Text(L("Reading contacts needs access to your contacts.", "Kişileri okumak için kişi erişimi gerekir."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L("Allow access", "Erişime izin ver")) { feature.requestAccessThenPush() }
            } else if feature.isBusy {
                HStack { Spacer(); ProgressView().controlSize(.small); Text(L("Pushing…", "Gönderiliyor…")).font(.caption); Spacer() }
            } else if let last = feature.lastSync {
                Label(L("\(feature.contactCount) contacts pushed \(last.formatted(date: .omitted, time: .shortened))", "\(feature.contactCount) kişi \(last.formatted(date: .omitted, time: .shortened)) gönderildi"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.green)
            }
            if let issue = feature.lastIssue {
                Text(issue).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            if feature.accessGranted {
                Button(L("Push contacts now", "Kişileri şimdi gönder")) { Task { await feature.push() } }
            }
        } header: {
            Text(L("Contacts", "Kişiler"))
        }
        .onAppear { feature.refreshAccessState() }
    }
}
