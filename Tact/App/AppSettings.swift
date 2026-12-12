import Foundation
import Observation
import TactCore

/// The single settings store, backed by UserDefaults. Every setting has a
/// default value registered in `init`.
///
/// `schemaVersion` lets future builds migrate old values (see `migrate()`).
@MainActor
@Observable
final class AppSettings {
    static let currentSchemaVersion = 4
    static let switcherDelayRange: ClosedRange<Double> = 0.25...1.5

    @ObservationIgnored private let defaults: UserDefaults

    /// Called after any gesture-relevant setting changes.
    @ObservationIgnored var onChange: (() -> Void)?

    /// Master on/off switch (the toggle in the menu bar panel).
    var isEnabled: Bool { didSet { save(isEnabled, Keys.isEnabled) } }
    var hasCompletedOnboarding: Bool { didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.onboarding) } }

    // Feel
    var stepSize: StepSize { didSet { save(stepSize.rawValue, Keys.stepSize) } }
    var hapticsEnabled: Bool { didSet { save(hapticsEnabled, Keys.haptics) } }
    var hapticEngine: HapticEngineKind { didSet { save(hapticEngine.rawValue, Keys.hapticEngine) } }
    var switcherEnabled: Bool { didSet { save(switcherEnabled, Keys.switcherEnabled) } }
    var switcherDelay: Double { didSet { save(switcherDelay, Keys.switcherDelay) } }
    var extras: GestureExtras {
        didSet {
            if let data = try? PropertyListEncoder().encode(extras) { save(data, Keys.extras) }
        }
    }
    var edges: EdgePreferences {
        didSet {
            guard let data = try? PropertyListEncoder().encode(edges) else { return }
            defaults.set(data, forKey: Keys.edges)
            var previous = oldValue
            previous.showZones = edges.showZones
            if previous != edges { onChange?() }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.isEnabled: true,
            Keys.onboarding: false,
            Keys.stepSize: StepSize.smooth.rawValue,
            Keys.haptics: true,
            Keys.hapticEngine: HapticEngineKind.system.rawValue,
            Keys.switcherEnabled: false,
            Keys.switcherDelay: 0.6,
        ])
        isEnabled = defaults.bool(forKey: Keys.isEnabled)
        hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
        stepSize = StepSize(rawValue: defaults.string(forKey: Keys.stepSize) ?? "") ?? .smooth
        hapticsEnabled = defaults.bool(forKey: Keys.haptics)
        hapticEngine = HapticEngineKind(rawValue: defaults.string(forKey: Keys.hapticEngine) ?? "") ?? .system
        switcherEnabled = defaults.bool(forKey: Keys.switcherEnabled)
        let delay = defaults.double(forKey: Keys.switcherDelay)
        switcherDelay = delay.isFinite ? min(max(delay, Self.switcherDelayRange.lowerBound), Self.switcherDelayRange.upperBound) : 0.6
        edges = EdgePreferences(savedData: defaults.data(forKey: Keys.edges))
        extras = GestureExtras(savedData: defaults.data(forKey: Keys.extras))
        migrate()
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onChange?()
    }

    private func migrate() {
        let stored = defaults.integer(forKey: Keys.schemaVersion)   // 0 = fresh install
        if stored < Self.currentSchemaVersion {
            // Versions 2 through 4 add independent keys with backwards-compatible defaults.
            defaults.set(Self.currentSchemaVersion, forKey: Keys.schemaVersion)
        }
    }

    private enum Keys {
        static let schemaVersion = "schemaVersion"
        static let isEnabled = "isEnabled"
        static let onboarding = "hasCompletedOnboarding"
        static let stepSize = "stepSize"
        static let haptics = "hapticsEnabled"
        static let hapticEngine = "hapticEngine"
        static let switcherEnabled = "switcherEnabled"
        static let switcherDelay = "switcherDelay"
        static let edges = "edgePreferences"
        static let extras = "gestureExtras"
    }
}
