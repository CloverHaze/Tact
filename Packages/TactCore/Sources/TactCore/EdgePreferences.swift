import Foundation

public struct EdgePreferences: Codable, Equatable, Sendable {
    public static let widths: ClosedRange<Double> = 0.04...0.16

    public var width = 0.08
    public var sensitivity = 0.5
    public var swapSides = false
    public var bottomQuarterOnly = false
    public var volumeEnabled = true
    public var brightnessEnabled = true
    public var keyboardEnabled = true
    public var frozenCursor = true
    public var fineControl = false
    public var showZones = false

    public init() {}

    public init(savedData: Data?) {
        self = savedData.flatMap { try? PropertyListDecoder().decode(Self.self, from: $0) } ?? Self()
        width = width.isFinite ? min(max(width, Self.widths.lowerBound), Self.widths.upperBound) : 0.08
        sensitivity = sensitivity.isFinite ? min(max(sensitivity, 0), 1) : 0.5
    }

    public var volumeEdge: TrackpadEdge { swapSides ? .left : .right }
    public var brightnessEdge: TrackpadEdge { swapSides ? .right : .left }

    public func gestureConfig(brightnessAvailable: Bool, keyboardAvailable: Bool,
                              switcherEnabled: Bool = false, extras: GestureExtras = GestureExtras()) -> GestureConfig {
        var config = GestureConfig()
        config.sideZoneWidth = Float(width)
        config.topBottomZoneHeight = Float(width * 1.5)
        config.engageDistance = Float(0.055 - sensitivity * 0.04)
        config.bottomQuarterOnly = bottomQuarterOnly
        config.enabledEdges = []
        if volumeEnabled { config.enabledEdges.insert(volumeEdge) }
        if brightnessEnabled && brightnessAvailable { config.enabledEdges.insert(brightnessEdge) }
        if keyboardEnabled && keyboardAvailable { config.enabledEdges.insert(.top) }
        config.tapEdges = []
        if volumeEnabled && extras.volume.action != .off { config.tapEdges.insert(volumeEdge) }
        if config.enabledEdges.contains(brightnessEdge) && extras.brightness.level != nil {
            config.tapEdges.insert(brightnessEdge)
        }
        if config.enabledEdges.contains(.top) && extras.keyboard.level != nil { config.tapEdges.insert(.top) }
        if switcherEnabled {
            config.enabledEdges.insert(.bottom)
            config.tapEdges.insert(.bottom)
        }
        return config
    }
}
