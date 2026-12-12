/// Running apps in most-recently activated order.
public struct AppSwitchHistory<ID: Equatable> {
    public private(set) var recent: [ID] = []

    public init() {}

    /// Seeds running apps whose activation has not been observed yet.
    public mutating func include(_ id: ID) {
        if !recent.contains(id) { recent.append(id) }
    }

    public mutating func activate(_ id: ID) {
        remove(id)
        recent.insert(id, at: 0)
    }

    public mutating func remove(_ id: ID) {
        recent.removeAll { $0 == id }
    }
}

public struct AppSwitchSelection {
    public private(set) var index: Int
    private var lastBoundary: Int?

    public init(index: Int) { self.index = index }

    /// Returns true once on reaching each end until the selection moves away.
    public mutating func move(by steps: Int, count: Int) -> Bool {
        guard count > 0, steps != 0 else { return false }
        let boundedSteps = max(-count, min(count, steps))
        index = max(0, min(count - 1, index + boundedSteps))
        let boundary = (steps < 0 && index == 0) || (steps > 0 && index == count - 1)
        let playTick = boundary && lastBoundary != index
        lastBoundary = boundary ? index : nil
        return playTick
    }
}
