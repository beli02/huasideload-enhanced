import SwiftUI

// Find Watch (phone → watch), the reverse of Find My Phone: the phone makes the watch vibrate/ring
// so the user can find it, over the DataSync config command (service 0x37/0x01, findDevice module).
// The watch rings natively; the iPhone only asks. Gated on expand-capability bits 79 + 83; when the
// DataSync path is unavailable on this firmware the button falls back to a vibrating notification
// (0x02) so it never just does nothing.
//
// Unlike Find My Phone this needs no audio session: the sound comes from the watch itself.

@MainActor
final class FindWatchFeature: WatchFeature, ObservableObject {
    @Published private(set) var isRinging = false
    @Published private(set) var startedAt: Date?

    private weak var host: WatchFeatureHost?
    private var autoStopTask: Task<Void, Never>?
    private var pendingRing: Task<Void, Never>?
    private var capabilityVerdict: FindWatchCapability.Verdict?

    var watchPackages: [String] { [] }

    func attach(to host: WatchFeatureHost) {
        self.host = host
        capabilityVerdict = nil
    }

    func watchPaired() {
        // Re-query each pairing: bits could differ per firmware/connection.
        capabilityVerdict = nil
    }

    func connectionLost() {
        stopRinging(reason: .connectionLost)
    }

    // The phone never rings the watch forever: the watch's own Find-device screen also times out,
    // and this is our guarantee if the watch's stop is lost.
    static let maxRingSeconds: TimeInterval = 30

    func ringWatch() {
        guard !isRinging else { return }
        guard let host, host.isPaired else {
            host?.log(.error, L("Find watch: pair the watch first", "Saati bul: önce saati eşleştir"))
            return
        }
        Task { await gateAndRing() }
    }

    func stopRingWatch() {
        stopRinging(reason: .app)
    }

    /// Gate on the DataSync capability bits, then ring. When the bitmap can't be read (.unknown) or
    /// the bits are present (.allowed) we send the real 0x37/0x01 command; when a required bit is
    /// missing (.blocked) we fall back to a vibrating notification so the button never does nothing.
    private func gateAndRing() async {
        guard let host else { return }
        switch await supportsFindWatch() {
        case .allowed, .unknown:
            sendFindDeviceAction(.start)
        case .blocked(let missing):
            let bits = missing.map(String.init).joined(separator: ", ")
            host.log(.error, L("Find watch not supported: missing capability bits \(bits)",
                               "Saati bul desteklenmiyor: eksik yetenek bitleri \(bits)"))
            host.notify(title: L("Find your watch", "Saatinizi bulun"),
                        text: L("Vibrating the watch instead (Find-device over 0x37 is not available on this firmware)",
                                "Saat bunun yerine titreşiyor (0x37 ile cihaz bulma bu donanım yazılımında yok)"))
        }
    }

    private func sendFindDeviceAction(_ requested: FindWatchAction) {
        guard let host, host.isPaired else { return }
        let tlv: HuaweiTLV = requested == .start ? FindWatchConfig.ringRequest : FindWatchConfig.stopRequest
        let label = requested == .start ? L("Find watch: ring the watch", "Saati bul: saati çal")
                                         : L("Find watch: stop", "Saati bul: durdur")
        let match: (HuaweiPacket) -> Bool = { FindWatchConfig.isFindDeviceReply($0.tlv) }

        if requested == .start {
            isRinging = true
            startedAt = Date()
            armAutoStop()
            // The watch does not answer every ring request (some firmwares keep the screen local):
            // don't block the UI state on the ack, but log it when it does arrive.
            let task = Task { [weak self, weak host] in
                do {
                    let reply = try await host?.requestDataSyncConfig(tlv, label: label, timeout: 8, match: match)
                    guard let self, let reply, let tlv = reply.tlv else { return }
                    let ack = FindWatchConfig.Ack(tlv: tlv)
                    if ack.ok {
                        host?.log(.success, L("Find watch: the watch accepted (7F=100000)", "Saati bul: saat kabul etti (7F=100000)"))
                    } else {
                        host?.log(.error, String(format: L("Find watch: watch answered 0x%X", "Saati bul: saat 0x%X yanıtladı"), ack.code))
                    }
                } catch {
                    // A timeout is normal: the ring still went out and the watch rings on its own.
                    host?.log(.info, L("Find watch: no answer (the watch rings anyway)", "Saati bul: cevap yok (saat yine de çalar)"))
                }
            }
            pendingRing = task
        } else {
            // Stop: fire and forget, the watch leaves its Find-device screen.
            host.sendCommand(HuaweiDataSync.serviceId, HuaweiDataSync.configCommand, tlv)
        }
    }

    private func armAutoStop() {
        autoStopTask?.cancel()
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxRingSeconds))
            guard let self else { return }
            self.stopRinging(reason: .timeout)
        }
    }

    private func stopRinging(reason: StopReason) {
        pendingRing?.cancel()
        pendingRing = nil
        autoStopTask?.cancel()
        autoStopTask = nil
        let wasRinging = isRinging
        isRinging = false
        startedAt = nil
        guard wasRinging || reason == .app else { return }
        // Only tell the watch to stop when we actually rang it (or the user asked to stop).
        sendFindDeviceAction(.stop)
        host?.log(.info, L("Find watch stopped", "Saati bul durduruldu"))
    }

    enum StopReason { case app, timeout, connectionLost }
    private enum FindWatchAction { case start, stop }

    // MARK: - Capability

    /// Whether Find Watch can talk to this watch over DataSync. Returns the gate verdict; unknown
    /// means "bitmap not read yet" and the feature then tries the real command anyway.
    func supportsFindWatch() async -> FindWatchCapability.Verdict {
        if let verdict = capabilityVerdict { return verdict }
        guard let host, host.isPaired else { return .blocked(missing: [FindWatchCapability.findDeviceBit]) }
        do {
            let reply = try await host.requestCommand(PairingSetup.deviceConfig, PairingSetup.expandCapabilityCommand,
                                                      HuaweiTLV().with(0x01),
                                                      label: L("Find watch capability", "Saati bul yeteneği"), timeout: 6)
            let bits = reply.tlv?.value(0x01) ?? []
            let verdict = FindWatchCapability.verdict(bits: bits)
            capabilityVerdict = verdict
            return verdict
        } catch {
            return .unknown
        }
    }

    // MARK: - UI

    func sections() -> AnyView {
        AnyView(FindWatchSection(feature: self))
    }
}

private struct FindWatchSection: View {
    @ObservedObject var feature: FindWatchFeature

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Ring the watch so you can find it. It vibrates and rings on its own; stop it here or on the watch.",
                       "Saati bulmak için saatini çal. Saat kendisi titreşir ve çalar; buradan ya da saatten durdurabilirsin."))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    if feature.isRinging {
                        Label(L("Ringing the watch…", "Saat çalınıyor…"), systemImage: "clock.badge")
                            .foregroundStyle(.orange)
                        Button(L("Stop", "Durdur")) { feature.stopRingWatch() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Label(L("Idle", "Beklemede"), systemImage: "clock")
                            .foregroundStyle(.secondary)
                        Button(L("Ring the watch", "Saati çal")) { feature.ringWatch() }
                            .buttonStyle(.bordered)
                    }
                }
            }
        } header: {
            Text(L("Find Watch", "Saati Bul"))
        }
    }
}
