import Foundation

// Pure high/low heart-rate alert decision (the manager lives in HeartRateAlerts.swift). Hysteresis
// keeps one long high stretch from spamming: an alert fires once, re-arms only after the rate comes
// back inside a small margin, and a cooldown covers flapping around a threshold.

enum HeartRateAlertKind: String, Equatable {
    case high, low

    var name: String {
        switch self {
        case .high: return L("High", "Yüksek")
        case .low: return L("Low", "Düşük")
        }
    }
}

struct HeartRateAlertState: Equatable {
    var highArmed = true
    var lowArmed = true
}

enum HeartRateAlertLogic {
    // Readings outside this are sensor noise, not alerts.
    static let validRange = 25...250
    static let rearmMargin = 5
    static let cooldown: TimeInterval = 90

    static func evaluate(bpm: Int, high: Int, low: Int, state: inout HeartRateAlertState,
                         lastAlert: (kind: HeartRateAlertKind, at: Date)?, now: Date) -> HeartRateAlertKind? {
        guard validRange.contains(bpm), low < high else { return nil }
        // Re-arm before the cooldown check, so a dip during the cooldown still re-arms the alert.
        if bpm <= high - rearmMargin { state.highArmed = true }
        if bpm >= low + rearmMargin { state.lowArmed = true }
        let cooled = lastAlert.map { now.timeIntervalSince($0.at) >= cooldown } ?? true
        if bpm >= high, state.highArmed, cooled {
            state.highArmed = false
            return .high
        }
        if bpm <= low, state.lowArmed, cooled {
            state.lowArmed = false
            return .low
        }
        return nil
    }
}