/// Lifecycle of a single finger contact, as reported by MultitouchSupport.
public enum TouchState: Int32, Sendable, CaseIterable {
    case notTracking = 0
    case startInRange = 1
    case hoverInRange = 2
    case makeTouch = 3
    case touching = 4
    case breakTouch = 5
    case lingerInRange = 6
    case outOfRange = 7

    /// True while the finger is actually pressing on the surface.
    public var isTouching: Bool { self == .makeTouch || self == .touching }

    public var label: String {
        switch self {
        case .notTracking: "not tracking"
        case .startInRange: "start"
        case .hoverInRange: "hover"
        case .makeTouch: "make"
        case .touching: "touching"
        case .breakTouch: "break"
        case .lingerInRange: "linger"
        case .outOfRange: "out"
        }
    }
}

/// One finger in one frame. Positions are normalized to 0...1:
/// x grows left → right, y grows bottom → top (origin = bottom-left corner).
public struct Touch: Sendable, Equatable {
    public var id: Int32
    public var state: TouchState
    public var x: Float
    public var y: Float
    public var velocityX: Float
    public var velocityY: Float
    /// Contact size / pressure-ish value (zTotal). Useful to reject palms.
    public var size: Float
    public var majorAxis: Float
    public var minorAxis: Float
    public var angle: Float

    public init(id: Int32, state: TouchState, x: Float, y: Float,
                velocityX: Float = 0, velocityY: Float = 0, size: Float = 0,
                majorAxis: Float = 0, minorAxis: Float = 0, angle: Float = 0) {
        self.id = id; self.state = state; self.x = x; self.y = y
        self.velocityX = velocityX; self.velocityY = velocityY; self.size = size
        self.majorAxis = majorAxis; self.minorAxis = minorAxis; self.angle = angle
    }
}

/// Every touch on one device at one instant.
public struct TouchFrame: Sendable, Equatable {
    public var deviceID: UInt64
    /// Seconds, monotonic (from the multitouch driver).
    public var timestamp: Double
    public var frameNumber: Int32
    public var touches: [Touch]

    public init(deviceID: UInt64, timestamp: Double, frameNumber: Int32, touches: [Touch]) {
        self.deviceID = deviceID; self.timestamp = timestamp
        self.frameNumber = frameNumber; self.touches = touches
    }

    /// Number of fingers actually pressing the surface.
    public var contactCount: Int { touches.reduce(0) { $0 + ($1.state.isTouching ? 1 : 0) } }
}
