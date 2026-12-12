import Foundation

public enum ActivationKey: String, CaseIterable, Codable, Sendable {
    case none, function, leftOption

    public var label: String {
        switch self {
        case .none: "None"
        case .function: "Fn / Globe"
        case .leftOption: "Left Option"
        }
    }

    public func allows(functionHeld: Bool, leftOptionHeld: Bool) -> Bool {
        switch self {
        case .none: true
        case .function: functionHeld
        case .leftOption: leftOptionHeld
        }
    }
}

public enum TapAction: String, CaseIterable, Codable, Sendable {
    case off, mute, quarter, half, custom

    public var label: String {
        switch self {
        case .off: "Off"
        case .mute: "Mute / Unmute"
        case .quarter: "25%"
        case .half: "50%"
        case .custom: "Custom"
        }
    }
}

public struct TapPreset: Codable, Equatable, Sendable {
    public var action: TapAction
    public var customPercent = 75

    public init(_ action: TapAction) { self.action = action }

    public var level: Float? {
        switch action {
        case .off, .mute: nil
        case .quarter: 0.25
        case .half: 0.5
        case .custom: Float(min(100, max(0, customPercent))) / 100
        }
    }
}

public struct GestureExtras: Codable, Equatable, Sendable {
    public var activationKey: ActivationKey = .none
    public var shiftFineControl = true
    public var volume = TapPreset(.mute)
    public var brightness = TapPreset(.off)
    public var keyboard = TapPreset(.off)

    public init() {}

    public init(savedData: Data?) {
        self = savedData.flatMap { try? PropertyListDecoder().decode(Self.self, from: $0) } ?? Self()
        if brightness.action == .mute { brightness.action = .off }
        if keyboard.action == .mute { keyboard.action = .off }
        volume.customPercent = min(100, max(0, volume.customPercent))
        brightness.customPercent = min(100, max(0, brightness.customPercent))
        keyboard.customPercent = min(100, max(0, keyboard.customPercent))
    }

    public func gain(fineControl: Bool, shiftHeld: Bool) -> Float {
        fineControl || (shiftFineControl && shiftHeld) ? 0.4 : 1.6
    }
}

public struct PresetLevel: Equatable, Sendable {
    public let value: Float
    public let muted: Bool

    public init(value: Float, muted: Bool = false) {
        self.value = value
        self.muted = muted
    }
}

/// Each target has its own return value. Changes to one display or sound
/// output cannot replace the return value of another.
public struct PresetCycle<Target: Hashable> {
    private var previous: [Target: PresetLevel] = [:]

    public init() {}

    public mutating func next(for target: Target, current: PresetLevel, preset: Float) -> PresetLevel {
        if let original = previous.removeValue(forKey: target) { return original }
        previous[target] = current
        return PresetLevel(value: preset)
    }

    public mutating func clear() { previous.removeAll() }
}
