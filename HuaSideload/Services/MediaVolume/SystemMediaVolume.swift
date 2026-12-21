import AVFoundation
import MediaPlayer
import UIKit

// IOS AVAudioSession adapter for the reusable media-volume probe. It exposes only
// configuration/activation/restoration needed by MediaVolumeAudioSessionLease.
@MainActor
final class SystemMediaVolumeAudioSession: MediaVolumeAudioSession {
    private let session = AVAudioSession.sharedInstance()

    func configuration() -> MediaVolumeAudioConfiguration {
        MediaVolumeAudioConfiguration(category: session.category.rawValue,
                                      mode: session.mode.rawValue,
                                      options: session.categoryOptions.rawValue)
    }

    func configureProbe() throws {
        // .playback + .mixWithOthers only; no ducking, route override or category side effects.
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }

    func activate() throws {
        try session.setActive(true)
    }

    func deactivate() throws {
        try session.setActive(false)
    }

    func restore(_ configuration: MediaVolumeAudioConfiguration) throws {
        let category = AVAudioSession.Category(rawValue: configuration.category)
        let mode = AVAudioSession.Mode(rawValue: configuration.mode)
        let options = AVAudioSession.CategoryOptions(rawValue: configuration.options)
        try session.setCategory(category, mode: mode, options: options)
    }
}

// Native iPhone media-volume probe for HuaSideload.
//
// Ported only from the iOS `MPVolumeView` set/readback half of:
//   https://github.com/boogie/cordova-plugin-boogie-volumebuttons
//   revision 8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c (v1.1.0)
//   MIT License, Copyright (c) 2026 András Bártházi
// Full notice: docs/THIRD_PARTY_NOTICES.md
//
// Detached one-view, next-main-queue-turn direct slider.value assignment reviewed
// from flutter_volume_controller's iOS Extensions.swift and VolumeController.swift
// (https://github.com/yosemiteyss/flutter_volume_controller, MIT). Session activation
// is tested through a bounded exclusive lease: .playback + .mixWithOthers, never
// ducking, route overrides, silent loops or synthetic touch events.
@MainActor
final class SystemMediaVolume: MediaVolumeSystem {
    private let audioSession: MediaVolumeAudioSession
    private let volumeView: MPVolumeView
    private var notifiedPercent: Int?
    private var volumeObserver: NSObjectProtocol?

    init(audioSession: MediaVolumeAudioSession? = nil) {
        let view = MPVolumeView(frame: .zero)
        view.showsVolumeSlider = true
        self.volumeView = view
        self.audioSession = audioSession ?? SystemMediaVolumeAudioSession()

        // On iOS 18+, AVAudioSession.outputVolume can stay at the pre-deactivation
        // value after volume is changed while the app is backgrounded/locked. The
        // system volume notification still carries the current media volume.
        let name = Notification.Name("AVSystemController_SystemVolumeDidChangeNotification")
        volumeObserver = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            guard let number = note.userInfo?["AVSystemController_AudioVolumeNotificationParameter"] as? NSNumber else {
                return
            }
            let percent = min(100, max(0, Int((number.doubleValue * 100.0).rounded())))
            MainActor.assumeIsolated { self?.notifiedPercent = percent }
        }
    }

    func reading() -> MediaVolumeReading {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let route = outputs.map { "\($0.portType.rawValue):\($0.portName)" }
            .joined(separator: ",")
        let sessionPercent = min(100, max(0, Int((session.outputVolume * 100.0).rounded())))
        let percent = MediaVolumeSourceResolver.percent(slider: sliderPercent(),
                                                         session: sessionPercent,
                                                         notified: notifiedPercent)
        return MediaVolumeReading(percent: percent,
                                  route: route.isEmpty ? "no-route" : route,
                                  available: !outputs.isEmpty,
                                  outputUIDs: outputs.map(\.uid))
    }

    func volumeDiagnostics() -> String {
        let session = AVAudioSession.sharedInstance()
        let sessionPercent = min(100, max(0, Int((session.outputVolume * 100.0).rounded())))
        let slider = sliderPercent().map(String.init) ?? "nil"
        let notified = notifiedPercent.map(String.init) ?? "nil"
        return "session=\(sessionPercent) slider=\(slider) notified=\(notified) chosen=\(reading().percent)"
    }

    func step(_ direction: Int, matching expected: MediaVolumeReading,
                    verifyForMillis: Int64,
                    requestIsValid: () -> Bool) async -> MediaVolumeWriteReport {
        await change(expected: expected, verifyForMillis: verifyForMillis,
                     targetPercent: { MediaVolumeMath.requested(before: $0, direction: direction) },
                     requestIsValid: requestIsValid)
    }

    func set(_ target: Int, matching expected: MediaVolumeReading,
             verifyForMillis: Int64,
             requestIsValid: () -> Bool) async -> MediaVolumeWriteReport {
        let clamped = MediaVolumeMath.clampPercent(target)
        return await change(expected: expected, verifyForMillis: verifyForMillis,
                            targetPercent: { _ in clamped },
                            requestIsValid: requestIsValid)
    }

    private func change(expected: MediaVolumeReading, verifyForMillis: Int64,
                        targetPercent: @escaping (Int) -> Int,
                        requestIsValid: () -> Bool) async -> MediaVolumeWriteReport {
        await MediaVolumeAssignment.perform(session: audioSession,
                                            ownership: .shared,
                                            expected: expected,
                                            targetPercent: targetPercent,
                                            verifyForMillis: verifyForMillis,
                                            reading: reading,
                                            requestIsValid: requestIsValid) {
            // The upstream system-UI path writes through a retained, detached view.
            volumeView.setNeedsLayout()
            volumeView.layoutIfNeeded()
            await nextMainQueueTurn()
            guard let slider = findSlider(in: volumeView) else { return nil }
            return { [weak self] target in
                slider.value = Float(target) / 100.0
                self?.notifiedPercent = target
            }
        }
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    private func sliderPercent() -> Int? {
        volumeView.setNeedsLayout()
        volumeView.layoutIfNeeded()
        guard let slider = findSlider(in: volumeView) else { return nil }
        return min(100, max(0, Int((slider.value * 100.0).rounded())))
    }

    private func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let found = findSlider(in: subview) { return found }
        }
        return nil
    }
}
