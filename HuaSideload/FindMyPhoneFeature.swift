import SwiftUI
import AVFoundation

// Find My Phone (service 0x0B). When the user taps "Find device" on the watch, the watch sends
// 0x0B/0x01 (TLV 0x01 = 1). The phone rings loudly through its own speaker until the user stops it
// on the watch (0x0B/0x01 = 0), in the app, or the connection is lost. The audio session is set to
// playback so the tone keeps ringing in the background (UIBackgroundMode "audio" is already on).

@MainActor
final class FindMyPhoneFeature: WatchFeature, ObservableObject {
    @Published private(set) var isRinging = false
    @Published private(set) var startedAt: Date?

    private weak var host: WatchFeatureHost?
    private let tone = FindPhoneTone()

    var watchPackages: [String] { [] }

    func attach(to host: WatchFeatureHost) {
        self.host = host
        // Log audio failures to the Log tab so a silent ring is diagnosable instead of looking
        // "working" while playing nothing.
        tone.onError = { [weak host] note in
            host?.log(.error, L("🔇 Find-phone audio: \(note)", "🔇 Telefonu bul sesi: \(note)"))
        }
        tone.onInfo = { [weak host] note in
            host?.log(.info, L("Find-phone audio: \(note)", "Telefonu bul sesi: \(note)"))
        }
        // Pre-activate the playback session while we're in the foreground so a background
        // BLE wake can ring without restarting a session from scratch.
        tone.prepare()
    }

    func watchPaired() {
        tone.prepare()
    }

    func connectionLost() {
        // No watch to stop it from: stop ringing so the phone isn't stuck playing forever.
        stopRinging(reason: .connectionLost)
    }

    func findPhoneRequested(_ start: Bool) {
        if start { startRinging() } else { stopRinging(reason: .watch) }
    }

    // The phone never rings forever: an automatic stop after this long mirrors Huawei Health and
    // saves us if the watch's stop is lost.
    static let maxRingSeconds: TimeInterval = 60
    private var autoStopTask: Task<Void, Never>?

    func startRinging() {
        guard !isRinging else { return }
        isRinging = true
        startedAt = Date()
        tone.start()
        if !tone.isAudible {
            // The audio session could not be started. From the field this happened when another
            // app (Spotify via the music card) held the audio focus; the errors used to be
            // swallowed, which made the ring look working while being silent. Now each failure is
            // logged so the Log tab shows exactly why.
            host?.log(.error, L("🔇 Ring could not start: audio session busy (check audio in the Log tab)",
                               "🔇 Zil başlatılamadı: ses oturumu meşgul (Log sekmesinde sese bakın)"))
        }
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxRingSeconds))
            guard let self, self.isRinging else { return }
            self.stopRinging(reason: .timeout)
        }
        host?.log(.success, L("🔔 Find phone: ringing the phone", "🔔 Telefonu bul: telefon çalıyor"))
    }

    func stopRinging(reason: StopReason) {
        let wasRinging = isRinging
        autoStopTask?.cancel()
        autoStopTask = nil
        isRinging = false
        startedAt = nil
        guard wasRinging else { return }
        tone.stop()
        host?.log(.info, L("Find phone stopped", "Telefonu bul durduruldu"))
        // Tell the watch to leave its Find-device screen (0x0B/0x02 StopRequest) — once per ended
        // ring. Never reply to the watch's 0x0B/0x02 acknowledgement: echoing an ack made the two
        // sides ping-pong forever (a real loop seen in the field log, every 0.36 s).
        host?.sendCommand(FindPhoneService.serviceId, FindPhoneService.stopCommand, FindPhoneService.stopRequest())
    }

    enum StopReason { case watch, app, connectionLost, timeout }

    // Manual test control from the app.
    func testRing() { startRinging() }

    func sections() -> AnyView {
        AnyView(FindMyPhoneSection(feature: self))
    }
}

private struct FindMyPhoneSection: View {
    @ObservedObject var feature: FindMyPhoneFeature

    var body: some View {
        Section {
            Text(L("When you tap Find device on the watch, the phone rings loudly even in the background. Stop it on the watch, in the app, or it stops automatically after \(Int(FindMyPhoneFeature.maxRingSeconds)) seconds.",
                   "Saatte Telefonu bul'a dokunduğunda telefon, arka planda bile yüksek sesle çalar. Saatten, uygulamadan durdurabilirsin ya da \(Int(FindMyPhoneFeature.maxRingSeconds)) saniye sonra kendiliğinden durur."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                if feature.isRinging {
                    Label(L("Ringing…", "Çalıyor…"), systemImage: "phone.fill")
                        .foregroundStyle(.red)
                    Button(L("Stop", "Durdur")) { feature.stopRinging(reason: .app) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Label(L("Standby", "Beklemede"), systemImage: "phone")
                        .foregroundStyle(.secondary)
                    Button(L("Test ring", "Test çal")) { feature.testRing() }
                        .buttonStyle(.bordered)
                }
            }
        } header: {
            Text(L("Find My Phone", "Telefonu Bul"))
        }
    }
}

// A loud, looping find-phone alarm synthesized in memory (no bundled asset): alternating
// 880 Hz / 1174 Hz sawtooth bursts, the classic "find my phone" pattern.
//
// The ring shares one AVAudioSession with the rest of the app, so it is also the ring's job to
// notice when that session is taken away (another app playing, a call ending, our own volume
// probe) and to take it back. The policy lives in FindPhoneAudioArbiter (unit-tested); this class
// only executes it against AVFoundation.
@MainActor
private final class FindPhoneTone {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let sampleRate: Double = 44_100
    private var graphReady = false
    private var playing = false
    private var arbiter = FindPhoneAudioArbiter()
    private var retryTask: Task<Void, Never>?
    private var reArmObserver: UUID?
    private var isPrepared = false

    /// Surfaces audio failures to the Log tab instead of swallowing them. Set by the feature.
    var onError: ((String) -> Void)?
    /// Explainable session changes (interruptions, retries, re-arms) for the Log tab.
    var onInfo: ((String) -> Void)?

    /// Whether audio is actually playing right now.
    var isAudible: Bool { playing }
    /// Whether the ring is keeping the shared session (other features must not deactivate it).
    var isHolding: Bool { arbiter.isArmed }

    /// Whether the user asked to ring and it has not been stopped.
    var wantsRing: Bool { arbiter.wantsRing }

    /// Configure and activate the playback session once (kept active), install the session
    /// observers, and register for re-arms from our own features, so a background BLE wake can
    /// start the ring and a ring after any other audio still sounds.
    func prepare() {
        installObservers()
        perform([.activateSession])
    }

    func start() {
        perform(arbiter.ringRequested())
    }

    func stop() {
        perform(arbiter.ringEnded())
    }

    // MARK: - Events

    private func installObservers() {
        guard !isPrepared else { return }
        isPrepared = true
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                               object: nil, queue: .main) { [weak self] note in
            let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let resume = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            Task { @MainActor in
                switch raw {
                case .began: self?.handle(.interruptionBegan)
                case .ended: self?.handle(.interruptionEnded(wantsResume: resume))
                default: break
                }
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                               object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor in
                switch reason {
                case .oldDeviceUnavailable: self?.handle(.routeLost)
                case .newDeviceAvailable: self?.handle(.deviceAvailable)
                default: break
                }
            }
        }
        // Own-feature teardown (watch speaker call ended, volume probe released) asks for a re-arm
        // instead of leaving the shared session inactive. The handler runs on the main actor.
        reArmObserver = FindPhoneAudioHold.addReArmObserver { [weak self] reason in
            self?.onInfo?("re-arm requested by \(reason)")
            self?.handle(.sessionDeactivatedElsewhere)
        }
    }

    private func handle(_ event: FindPhoneAudioEvent) {
        perform(arbiter.handle(event))
    }

    // MARK: - Actions

    private func perform(_ actions: [FindPhoneAudioAction]) {
        loop: for action in actions {
            switch action {
            case .activateSession:
                // A failure already queued the retry; starting the tone now would fail again and
                // count a second failure.
                guard activateSession() else { break loop }
            case .startTone:
                startTone()
            case .stopTone:
                stopTone()
            case .retryActivation(let attempt, let delayMillis):
                scheduleRetry(attempt: attempt, afterMillis: delayMillis)
            }
        }
        updateHold()
    }

    private func updateHold() {
        FindPhoneAudioHold.setHolding(arbiter.isArmed)
    }

    private func activateSession() -> Bool {
        guard !arbiter.isArmed else { return true }
        do {
            let session = AVAudioSession.sharedInstance()
            // .duckOthers: when the ring starts, iOS ducks any other playing app (e.g. Spotify from
            // the music card) and lets the alarm play over it, instead of being refused the session.
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true, options: [])
            handle(.sessionArmed)
            return true
        } catch {
            // The session is usually recoverable by retrying: the arbiter returns the next attempt
            // (see FindPhoneAudioRetry) and every step is logged.
            onError?("Audio prepare: \(error.localizedDescription)")
            handle(.activationFailed)
            return false
        }
    }

    private func scheduleRetry(attempt: Int, afterMillis: Int) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(afterMillis))
            guard let self, !Task.isCancelled else { return }
            self.onInfo?("retrying audio session (attempt \(attempt + 1))")
            // A failed activation also loses the tone, so restart it when a ring is still wanted.
            self.perform(self.wantsRing ? [.activateSession, .startTone] : [.activateSession])
        }
    }

    private func startTone() {
        guard !playing else { return }
        prepareGraph()
        do {
            if !engine.isRunning { try engine.start() }
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
            player.scheduleBuffer(generateBuffer(format: format), at: nil, options: .loops, completionHandler: nil)
            player.play()
            playing = true
            handle(.sessionArmed)
        } catch {
            playing = false
            onError?("Ring start: \(error.localizedDescription)")
            handle(.activationFailed)
        }
    }

    private func stopTone() {
        retryTask?.cancel()
        retryTask = nil
        // Never leave the session armed-but-idle when the ring was stopped mid-interruption: the
        // arbiter already decided, we only stop the player and keep the session (D-065).
        if playing {
            player.stop()
            playing = false
        }
        engine.stop()
    }

    private func prepareGraph() {
        guard !graphReady else { return }
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        graphReady = true
    }

    // Sawtooth is perceived much louder than a pure sine at the same amplitude.
    private func generateBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let duration: Double = 2.0 // the whole two-second pattern loops
        let frames = AVAudioFrameCount(duration * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        let data = buffer.floatChannelData![0]
        buffer.frameLength = frames

        let segments: [(frequency: Double, seconds: Double)] = [
            (880, 0.45), (0, 0.08), (1174, 0.45), (0, 0.08), (880, 0.45), (0, 0.08), (1174, 0.45), (0, 0.36),
        ]
        var index = 0
        var phase: Double = 0
        var segmentStart = 0.0
        for seg in segments {
            let end = segmentStart + seg.seconds
            while index < Int(end * sampleRate) && index < Int(duration * sampleRate) {
                if seg.frequency == 0 {
                    data[index] = 0
                } else {
                    let p = phase
                    data[index] = Float(2 * (p - floor(p + 0.5))) * 0.5 // clamped sawtooth in [-1,1]
                    phase += seg.frequency / sampleRate
                }
                index += 1
            }
            segmentStart = end
        }
        return buffer
    }
}
