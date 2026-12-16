import SwiftUI

// Additive section rendered inside the existing Features list via Feature.sections().
// It uses the same List/Section/Toggle styling as the rest of HuaSideload.
struct PlatformSettingsView: View {
    @ObservedObject var registry: ServiceRegistry
    let router: ServiceRouter
    @State private var permissionRevision = 0

    var body: some View {
        let _ = permissionRevision
        Section {
            ForEach(registry.allStatus(), id: \.id) { service in
                Toggle(isOn: Binding(
                    get: { registry.isEnabled(serviceID: service.id) },
                    set: { registry.setEnabled($0, serviceID: service.id) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.name)
                        Text(service.status.isEmpty
                             ? (service.access == .open ? L("Diagnostic", "Tanılama") : L("Needs approval per app", "Uygulama başına onay gerekir"))
                             : "\(service.access == .open ? L("Diagnostic", "Tanılama") : L("Needs approval per app", "Uygulama başına onay gerekir")) · \(service.status)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text(L("Companion services", "Eşlik hizmetleri"))
        } footer: {
            Text(L("Services run on this iPhone and are shared by your watch apps. Turning one off does not change Bluetooth, pairing, notifications, health, music or installation. Echo is only a communication diagnostic; real services require a verified app identity and your approval below.",
                   "Hizmetler bu iPhone'da çalışır ve saat uygulamaların tarafından paylaşılır. Birini kapatmak Bluetooth, eşleşme, bildirimler, sağlık, müzik veya kurulumu değiştirmez. Echo yalnızca iletişim tanılamasıdır; gerçek hizmetler doğrulanmış uygulama kimliği ve aşağıdaki onayını gerektirir."))
        }

        Section {
            let verified = router.knownStatuses().compactMap(\.verifiedIdentity)
            let perAppServices = registry.services.filter { $0.access == .perApp }
            if verified.isEmpty {
                Text(L("No verified watch apps yet. Sensitive services stay blocked for every app until its identity can be verified from the watch connection; package names alone are never accepted.",
                       "Henüz doğrulanmış saat uygulaması yok. Uygulama kimliği saat bağlantısından doğrulanana kadar hassas hizmetler tüm uygulamalara kapalıdır; paket adı tek başına kabul edilmez."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(verified, id: \.self) { identity in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(identity.package)
                        Text(L("Verified certificate ", "Doğrulanmış sertifika ") + String(identity.certificateFingerprint.prefix(16)) + "…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(perAppServices, id: \.id) { service in
                        Toggle(service.displayName, isOn: Binding(
                            get: { router.permissions.isGranted(identity, .perApp, serviceID: service.id) },
                            set: {
                                router.permissions.setGrant($0, identity: identity, serviceID: service.id)
                                permissionRevision &+= 1
                            }
                        ))
                    }
                }
            }
        } header: {
            Text(L("App permissions", "Uygulama izinleri"))
        } footer: {
            Text(L("Sensitive services are off for each app until you allow them here. A changed certificate or a reinstalled app must be approved again.",
                   "Hassas hizmetler burada izin verene kadar her uygulama için kapalıdır. Değişen sertifika veya yeniden kurulan uygulama tekrar onaylanmalıdır."))
        }
    }
}
