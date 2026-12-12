/// How much a level moves per tick.
public enum StepSize: String, CaseIterable, Codable, Sendable {
    case smooth, one, five, ten

    /// nil = continuous.
    public var fraction: Float? {
        switch self {
        case .smooth: nil
        case .one: 0.01
        case .five: 0.05
        case .ten: 0.10
        }
    }

    public var label: String {
        switch self {
        case .smooth: "Smooth"
        case .one: "1%"
        case .five: "5%"
        case .ten: "10%"
        }
    }
}

/// Turns slide movement into a level (0...1) and says when to play a haptic tick.
///
/// - Smooth: the level follows the finger exactly; a tick plays every 1/16
///   (the same spacing as the macOS volume keys).
/// - Stepped: the level snaps to multiples of the step, changing once the
///   finger has moved half a step towards the next one; a tick plays on every
///   change.
/// - A distinct `boundary` tick plays when the level reaches 0% or 100%.
public struct LevelStepper: Sendable, Equatable {
    public enum Tick: Sendable, Equatable { case none, step, boundary }

    public static let smoothTickSpacing: Float = 1.0 / 16

    public let step: StepSize
    /// Unquantized position of the finger, in level units.
    public private(set) var raw: Float
    /// The level to apply.
    public private(set) var value: Float
    private var smoothBucket: Int

    public init(start: Float, step: StepSize) {
        let s = min(max(start, 0), 1)
        self.step = step
        self.raw = s
        self.value = s
        self.smoothBucket = Self.bucket(s)
    }

    /// Move by `delta` level units. Returns which tick (if any) to play.
    public mutating func apply(delta: Float) -> Tick {
        guard delta != 0 else { return .none }
        let old = value
        raw = min(max(raw + delta, 0), 1)

        if let s = step.fraction {
            let q = min(max((raw / s).rounded() * s, 0), 1)
            // Only move in the direction the finger is travelling; this keeps a
            // level like 37% from jumping down to 35% when you start sliding up.
            if (delta > 0 && q > value + 1e-5) || (delta < 0 && q < value - 1e-5) {
                value = q
            }
            // Reaching an end exactly, even if it isn't a multiple of the step.
            if raw >= 1 { value = 1 }
            if raw <= 0 { value = 0 }
        } else {
            value = raw
        }

        guard value != old else { return .none }
        if value >= 1 || value <= 0 { return .boundary }
        if step.fraction != nil { return .step }
        let b = Self.bucket(value)
        defer { smoothBucket = b }
        return b != smoothBucket ? .step : .none
    }

    private static func bucket(_ v: Float) -> Int { Int((v / smoothTickSpacing).rounded(.down)) }
}
