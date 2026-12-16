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
            let statuses = router.knownStatuses()
            let perAppServices = registry.services.filter { $0.access == .perApp }
            if statuses.isEmpty {
                Text(L("No watch apps known yet. Sensitive services stay blocked for every app until its identity can be verified from the watch connection; package names alone are never accepted.",
                       "Henüz bilinen saat uygulaması yok. Uygulama kimliği saat bağlantısından doğrulanana kadar hassas hizmetler tüm uygulamalara kapalıdır; paket adı tek başına kabul edilmez."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(statuses, id: \.package) { status in
                    switch status {
                    case .verified(let identity):
                        VStack(alignment: .leading, spacing: 2) {
                            Text(identity.package)
                            Text(L("Verified certificate ", "Doğrulanmış sertifika ") + String(identity.certificateFingerprint.prefix(16)) + "…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if perAppServices.isEmpty {
                            Text(L("No per-app services are registered yet.", "Henüz uygulama başına hizmet kayıtlı değil."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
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
                    case .unverified(let package):
                        VStack(alignment: .leading, spacing: 2) {
                            Text(package)
                            Text(L("Unverified — sensitive services stay blocked until this app's identity is verified from the watch connection.",
                                   "Doğrulanmadı — bu uygulamanın kimliği saat bağlantısından doğrulanana kadar hassas hizmetler kapalıdır."))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    case .unknown(let package):
                        VStack(alignment: .leading, spacing: 2) {
                            Text(package)
                            Text(L("Not installed — no sensitive access.", "Yüklü değil — hassas erişim yok."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text(L("App permissions", "Uygulama izinleri"))
        } footer: {
            Text(L("Sensitive services are off for each verified app until you allow them here. Unverified apps cannot be granted access. A changed certificate or a reinstalled app must be approved again.",
                   "Hassas hizmetler burada izin verene kadar her doğrulanmış uygulama için kapalıdır. Doğrulanmamış uygulamalara izin verilemez. Değişen sertifika veya yeniden kurulan uygulama tekrar onaylanmalıdır."))
        }

        if let spotify = registry.service(id: "sp") as? SpotifyService {
            SpotifySettingsView(service: spotify)
        }
    }
}
