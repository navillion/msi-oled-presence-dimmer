import Foundation

enum DimMethod: String { case hardware, software }

/// Thin UserDefaults wrapper. Defaults are tuned for OLED care without being annoying.
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "enabled": true,
            "idleTimeout": 120.0,        // seconds of no keyboard/mouse before dimming
            "dimLevel": 0,               // monitor brightness (0–100) while dimmed
            "displayOffAfter": 0.0,      // extra seconds after dimming before display sleep (0 = never)
            "respectAssertions": true,   // don't dim while an app keeps the display awake (video, calls)
            "method": DimMethod.hardware.rawValue,
            "useSensor": true,
            "absentTimeout": 30.0,       // dim this soon when the sensor reports nobody there
            "mediaKeys": false,          // volume/brightness keys control the monitor (needs Accessibility)
            "orangeWhenAway": false,     // orange menu bar icon while the sensor sees nobody looking
        ])
    }

    var enabled: Bool { get { d.bool(forKey: "enabled") } set { d.set(newValue, forKey: "enabled") } }
    var idleTimeout: TimeInterval { get { d.double(forKey: "idleTimeout") } set { d.set(newValue, forKey: "idleTimeout") } }
    var dimLevel: Int { get { d.integer(forKey: "dimLevel") } set { d.set(newValue, forKey: "dimLevel") } }
    var displayOffAfter: TimeInterval { get { d.double(forKey: "displayOffAfter") } set { d.set(newValue, forKey: "displayOffAfter") } }
    var respectAssertions: Bool { get { d.bool(forKey: "respectAssertions") } set { d.set(newValue, forKey: "respectAssertions") } }
    var method: DimMethod {
        get { DimMethod(rawValue: d.string(forKey: "method") ?? "") ?? .hardware }
        set { d.set(newValue.rawValue, forKey: "method") }
    }
    var useSensor: Bool { get { d.bool(forKey: "useSensor") } set { d.set(newValue, forKey: "useSensor") } }
    var absentTimeout: TimeInterval { get { d.double(forKey: "absentTimeout") } set { d.set(newValue, forKey: "absentTimeout") } }

    var orangeWhenAway: Bool { get { d.bool(forKey: "orangeWhenAway") } set { d.set(newValue, forKey: "orangeWhenAway") } }

    var mediaKeys: Bool { get { d.bool(forKey: "mediaKeys") } set { d.set(newValue, forKey: "mediaKeys") } }

    /// Volume to go back to after muting; nil when not muted.
    var volumeBeforeMute: Int? {
        get { d.object(forKey: "volumeBeforeMute") as? Int }
        set { if let v = newValue { d.set(v, forKey: "volumeBeforeMute") } else { d.removeObject(forKey: "volumeBeforeMute") } }
    }

    /// Brightness to restore if the app quit/crashed while the monitor was dimmed.
    var pendingRestore: Int? {
        get { d.object(forKey: "pendingRestore") as? Int }
        set { if let v = newValue { d.set(v, forKey: "pendingRestore") } else { d.removeObject(forKey: "pendingRestore") } }
    }
}
