/// The four trackpad edges.
public enum TrackpadEdge: String, Sendable, CaseIterable, Codable {
    case left, right, top, bottom

    /// Side edges slide vertically; top/bottom slide horizontally.
    public var isSide: Bool { self == .left || self == .right }
}

/// What the engine reports. Slide deltas are along the edge, as a fraction of
/// the trackpad's length in that direction: + is up (side edges) or right
/// (top/bottom edges).
public enum GestureEvent: Sendable, Equatable {
    /// One finger touched down inside an edge zone (not yet a gesture).
    case armed(TrackpadEdge)
    case slideBegan(TrackpadEdge)
    case slide(TrackpadEdge, delta: Float)
    case slideEnded(TrackpadEdge)
    /// A single quick tap in an edge zone. Reported for every tap (so the app
    /// can swallow the click that tap-to-click generates).
    case tap(TrackpadEdge)
    case doubleTap(TrackpadEdge)
}

/// Tunable numbers. All distances are in "trackpad heights", so a distance means
/// the same physical length horizontally and vertically (x distances are scaled
/// by `aspectRatio`).
public struct GestureConfig: Sendable, Equatable {
    /// Physical width / height of the trackpad (built-in 15" Air ≈ 1.68).
    public var aspectRatio: Float = 1.6
    /// Width of the left/right zones, as a fraction of trackpad width.
    public var sideZoneWidth: Float = 0.08
    /// Height of the top/bottom zones, as a fraction of trackpad height.
    public var topBottomZoneHeight: Float = 0.12
    /// Side zones only count in the lower quarter of the trackpad.
    public var bottomQuarterOnly: Bool = false
    public var enabledEdges: Set<TrackpadEdge> = [.left, .right, .top]
    /// Edges where double-tap does something (taps there are reported).
    public var tapEdges: Set<TrackpadEdge> = [.right]

    /// Travel along the edge before a slide engages (the "sensitivity").
    public var engageDistance: Float = 0.035
    /// Movement must be at least this many times more along the edge than across it.
    public var directionRatio: Float = 2.0
    /// Moving this far across the edge before engaging cancels the gesture.
    public var maxAcrossTravel: Float = 0.06

    /// A tap is a touch shorter than this...
    public var tapMaxDuration: Double = 0.25
    /// ...that moves less than this.
    public var tapMaxMovement: Float = 0.025
    /// Max time from the first tap's lift to the second tap's touch-down.
    public var doubleTapInterval: Double = 0.35
    /// The two taps must land this close together.
    public var doubleTapMaxDistance: Float = 0.12

    /// Contacts bigger than this (zTotal) are treated as a palm and ignored.
    /// 0 disables the check.
    public var maxTouchSize: Float = 0

    public init() {}
}

/// Turns raw touch frames into edge gestures. Pure Swift with no system calls:
/// feed it frames, get events back. One instance per trackpad.
///
/// The guards ("when in doubt, ignore"):
/// - The finger must touch down inside an enabled edge zone, while no other
///   finger is on the trackpad.
/// - It must stay the only finger. A second finger cancels everything until
///   all fingers lift.
/// - It must move along the edge (direction ratio) far enough to engage, and
///   not wander across the edge first.
/// - Nothing engages while a mouse button is held (a press-and-drag).
public struct GestureEngine: Sendable {
    public enum Phase: Sendable, Equatable {
        case idle
        /// A finger is down in a zone; we don't know yet if it's a gesture.
        case candidate
        case engaged(TrackpadEdge)
        /// Not ours: ignore everything until all fingers lift.
        case rejected
    }

    public var config: GestureConfig
    public private(set) var phase: Phase = .idle

    private struct Point { var x: Float; var y: Float }

    private var touchID: Int32 = 0
    private var edges: [TrackpadEdge] = []          // candidate edges (two in a corner)
    private var start = Point(x: 0, y: 0)
    private var startTime: Double = 0
    private var last = Point(x: 0, y: 0)
    private var maxTravel: Float = 0        // furthest the finger got from `start`

    private var lastTap: (edge: TrackpadEdge, time: Double, at: Point)?

    public init(config: GestureConfig = GestureConfig()) {
        self.config = config
    }

    public var isEngaged: Bool { if case .engaged = phase { true } else { false } }

    /// Forget everything (e.g. when the feature is switched off or the Mac sleeps).
    /// Reports `slideEnded` if a slide was in progress.
    public mutating func reset(emit: (GestureEvent) -> Void = { _ in }) {
        if case .engaged(let edge) = phase { emit(.slideEnded(edge)) }
        phase = .idle
        lastTap = nil
    }

    /// A settings change invalidates the current gesture until all fingers lift.
    public mutating func cancelUntilLift(emit: (GestureEvent) -> Void = { _ in }) {
        if case .engaged(let edge) = phase { emit(.slideEnded(edge)) }
        if phase != .idle { phase = .rejected }
        lastTap = nil
    }

    /// Process one frame. `buttonDown` = a mouse button is physically held.
    public mutating func process(_ frame: TouchFrame, buttonDown: Bool = false, canStart: Bool = true,
                                 emit: (GestureEvent) -> Void) {
        var count = 0
        var finger: Touch?
        for t in frame.touches where t.state.isTouching {
            count += 1
            finger = t
        }
        let now = frame.timestamp

        switch phase {
        case .idle:
            guard count > 0 else { return }
            guard canStart else { lastTap = nil; phase = .rejected; return }
            guard count == 1, let f = finger, !buttonDown, !isPalm(f) else { phase = .rejected; return }
            let zones = zonesContaining(f.x, f.y)
            guard !zones.isEmpty else { phase = .rejected; return }
            touchID = f.id
            edges = zones
            start = Point(x: f.x, y: f.y)
            last = start
            startTime = now
            maxTravel = 0
            phase = .candidate
            emit(.armed(nearestEdge(of: zones, to: start)))

        case .candidate:
            if count == 0 {
                finishCandidate(now: now, emit: emit)
                phase = .idle
                return
            }
            guard count == 1, let f = finger, f.id == touchID, !buttonDown, !isPalm(f) else {
                phase = .rejected
                return
            }
            let p = Point(x: f.x, y: f.y)
            last = p
            maxTravel = max(maxTravel, distance(start, p))
            if let edge = engageableEdge(to: p) {
                phase = .engaged(edge)
                emit(.slideBegan(edge))
                if edge == .bottom { emit(.slide(edge, delta: p.x - start.x)) }
                // Volume, brightness, and keyboard levels start after engagement.
                last = p
            } else if acrossTravelExceeded(to: p) {
                phase = .rejected
            }

        case .engaged(let edge):
            if edge == .bottom, buttonDown {
                emit(.slideEnded(edge))
                phase = count == 0 ? .idle : .rejected
                return
            }
            guard count == 1, let f = finger, f.id == touchID else {
                emit(.slideEnded(edge))
                phase = count == 0 ? .idle : .rejected
                return
            }
            let p = Point(x: f.x, y: f.y)
            if edge == .bottom, travel(edge, to: p).across >= config.maxAcrossTravel {
                emit(.slideEnded(edge))
                phase = .rejected
                return
            }
            let delta = edge.isSide ? p.y - last.y : p.x - last.x
            last = p
            maxTravel = max(maxTravel, distance(start, p))
            if delta != 0 { emit(.slide(edge, delta: delta)) }

        case .rejected:
            if count == 0 { phase = .idle }
        }
    }

    // MARK: - Helpers

    private func isPalm(_ t: Touch) -> Bool {
        config.maxTouchSize > 0 && t.size > config.maxTouchSize
    }

    /// Enabled edge zones containing this point (two in a corner).
    private func zonesContaining(_ x: Float, _ y: Float) -> [TrackpadEdge] {
        var result: [TrackpadEdge] = []
        let sideOK = !config.bottomQuarterOnly || y <= 0.25
        for edge in TrackpadEdge.allCases where config.enabledEdges.contains(edge) {
            let inside: Bool
            switch edge {
            case .left: inside = sideOK && x <= config.sideZoneWidth
            case .right: inside = sideOK && x >= 1 - config.sideZoneWidth
            case .top: inside = y >= 1 - config.topBottomZoneHeight
            case .bottom: inside = y <= config.topBottomZoneHeight
            }
            if inside { result.append(edge) }
        }
        return result
    }

    /// Movement since touch-down along / across an edge, in trackpad heights.
    private func travel(_ edge: TrackpadEdge, to p: Point) -> (along: Float, across: Float) {
        let dx = abs(p.x - start.x) * config.aspectRatio
        let dy = abs(p.y - start.y)
        return edge.isSide ? (dy, dx) : (dx, dy)
    }

    private func engageableEdge(to p: Point) -> TrackpadEdge? {
        for edge in edges {
            let t = travel(edge, to: p)
            if t.along >= config.engageDistance, t.along >= config.directionRatio * t.across {
                return edge
            }
        }
        return nil
    }

    /// True when the finger has moved too far across every candidate edge
    /// (e.g. sliding inward off the right edge, which is normal pointing).
    private func acrossTravelExceeded(to p: Point) -> Bool {
        edges.allSatisfy { edge in
            let t = travel(edge, to: p)
            return t.across >= config.maxAcrossTravel && t.across > t.along
        }
    }

    private func distance(_ a: Point, _ b: Point) -> Float {
        let dx = (a.x - b.x) * config.aspectRatio, dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    /// In a corner, the edge the point is physically closest to.
    private func nearestEdge(of zones: [TrackpadEdge], to p: Point) -> TrackpadEdge {
        func gap(_ e: TrackpadEdge) -> Float {
            switch e {
            case .left: p.x * config.aspectRatio
            case .right: (1 - p.x) * config.aspectRatio
            case .top: 1 - p.y
            case .bottom: p.y
            }
        }
        return zones.min { gap($0) < gap($1) } ?? zones[0]
    }

    /// The finger lifted before a slide engaged: was it a tap?
    private mutating func finishCandidate(now: Double, emit: (GestureEvent) -> Void) {
        let duration = now - startTime
        guard duration <= config.tapMaxDuration, maxTravel <= config.tapMaxMovement else {
            lastTap = nil
            return
        }
        let edge = nearestEdge(of: edges, to: start)
        guard config.tapEdges.contains(edge) else { lastTap = nil; return }
        emit(.tap(edge))
        if let prev = lastTap, prev.edge == edge,
           startTime - prev.time <= config.doubleTapInterval,
           distance(prev.at, start) <= config.doubleTapMaxDistance {
            emit(.doubleTap(edge))
            lastTap = nil          // a third tap starts a new pair
        } else {
            lastTap = (edge, now, start)
        }
    }

}
