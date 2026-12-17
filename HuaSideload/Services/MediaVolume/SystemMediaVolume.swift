import AVFoundation
import MediaPlayer
import UIKit

// Native iPhone media-volume probe for HuaSideload.
//
// Ported only from the iOS `MPVolumeView` set/readback half of:
//   https://github.com/boogie/cordova-plugin-boogie-volumebuttons
//   revision 8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c (v1.1.0)
//   MIT License, Copyright (c) 2026 András Bártházi
// Full notice: docs/THIRD_PARTY_NOTICES.md
//
// Deliberately omitted: Cordova bridge, ambient/background audio loop, CallKit,
// AVAudioSession category/activation and the baseline snap-back. The current audio route
// is never changed. Reading `outputVolume` and moving the hidden MPVolumeView slider only
// adjusts the existing route's media volume.
@MainActor
final class SystemMediaVolume: MediaVolumeSystem {
    private var volumeView: MPVolumeView?
    private var detachWork: DispatchWorkItem?

    func reading() -> MediaVolumeReading {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let route = outputs.map { "\($0.portType.rawValue):\($0.portName)" }
            .joined(separator: ",")
        let percent = Int((session.outputVolume * 100.0).rounded())
        return MediaVolumeReading(percent: min(100, max(0, percent)),
                                  route: route.isEmpty ? "no-route" : route,
                                  available: !outputs.isEmpty)
    }

    func setPercent(_ percent: Int) -> Bool {
        let value = Float(min(100, max(0, percent))) / 100.0
        let view = volumeView ?? makeVolumeView()
        attach(view)
        guard let slider = findSlider(in: view) else {
            scheduleDetach()
            return false
        }
        slider.setValue(value, animated: false)
        slider.sendActions(for: .touchUpInside)
        scheduleDetach()
        return true
    }

    private func makeVolumeView() -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -4000, y: -4000, width: 1, height: 1))
        view.alpha = 0.01
        volumeView = view
        return view
    }

    private func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let found = findSlider(in: subview) { return found }
        }
        return nil
    }

    private func attach(_ view: MPVolumeView) {
        detachWork?.cancel()
        detachWork = nil
        if view.superview != nil { return }
        let window = mainWindow()
        let parent = window?.rootViewController?.view ?? window
        guard let parent else { return }
        parent.addSubview(view)
        parent.layoutIfNeeded()
    }

    // Keep the hidden view alive briefly so the system can apply the slider value; then
    // remove it. No audio session activation is performed.
    private func scheduleDetach() {
        detachWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let view = self.volumeView else { return }
            view.removeFromSuperview()
        }
        detachWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func mainWindow() -> UIWindow? {
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) {
            return window
        }
        return UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first
    }
}