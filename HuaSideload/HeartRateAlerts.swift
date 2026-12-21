import Foundation
import UserNotifications

// Local notifications when the live heart rate crosses the user's high/low thresholds. Settings
// live in UserDefaults; the decision itself is HeartRateAlertLogic (pure, unit-tested). Nothing is
// recorded or sent anywhere — the watch's live stream is only compared to two numbers.

@MainActor
final class HeartRateAlerts: ObservableObject {
    @Published var enabled: Bool { didSet { store.set(enabled, forKey: keys.enabled); objectWillChange.send() } }
    @Published var high: Int { didSet { store.set(high, forKey: keys.high) } }
    @Published var low: Int { didSet { store.set(low, forKey: keys.low) } }
    @Published private(set) var lastAlertText: String?

    var log: (LogKind, String) -> Void = { _, _ in }

    private let store = UserDefaults.standard
    private var keys: (enabled: String, high: String, low: String) {
        ("HuaSideload.heartAlerts.enabled", "HuaSideload.heartAlerts.high", "HuaSideload.heartAlerts.low")
    }
    private var state = HeartRateAlertState()
    private var lastAlert: (kind: HeartRateAlertKind, at: Date)?

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: "HuaSideload.heartAlerts.enabled")
        high = (defaults.object(forKey: "HuaSideload.heartAlerts.high") as? Int) ?? 130
        low = (defaults.object(forKey: "HuaSideload.heartAlerts.low") as? Int) ?? 45
        UNUserNotificationCenter.current().delegate = HeartRateNotificationDelegate.shared
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.log(.error, L("Heart rate alerts: notifications unavailable — \(error.localizedDescription)",
                                       "Nabız uyarıları: bildirimler kullanılamıyor — \(error.localizedDescription)"))
                } else if !granted {
                    self.log(.info, L("Heart rate alerts: notification permission denied (Settings > HuaSideload)",
                                      "Nabız uyarıları: bildirim izni reddedildi (Ayarlar > HuaSideload)"))
                }
            }
        }
    }

    func evaluate(bpm: Int) {
        guard enabled else { return }
        guard let kind = HeartRateAlertLogic.evaluate(bpm: bpm, high: high, low: low, state: &state,
                                                      lastAlert: lastAlert, now: Date()) else { return }
        lastAlert = (kind, Date())
        let text = kind == .high
            ? L("Your heart rate is high: \(bpm) BPM", "Nabzınız yüksek: \(bpm) BPM")
            : L("Your heart rate is low: \(bpm) BPM", "Nabzınız düşük: \(bpm) BPM")
        lastAlertText = text
        log(kind == .high ? .error : .info, "❤️ " + text)
        notify(title: kind == .high ? L("High heart rate", "Yüksek nabız") : L("Low heart rate", "Düşük nabız"), body: text)
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "HuaSideload.heartAlert.\(UUID().uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

// Shows the banner while the app is in the foreground too (otherwise iOS swallows it).
final class HeartRateNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = HeartRateNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}