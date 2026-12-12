import CoreGraphics
import Foundation
import TactCore
import os

/// Tracks connected monitors and serializes their DDC traffic. Gesture and UI
/// callers read cached values and enqueue writes without waiting on a monitor.
final class DDCMonitorController: @unchecked Sendable {
    static let statusDidChange = Notification.Name("Tact.DDCMonitorStatusDidChange")

    struct Report: Identifiable, Equatable {
        let id: CGDirectDisplayID
        let name: String
        let brightness: String
        let volume: String
    }

    struct Target: Hashable, Sendable {
        let displayID: CGDirectDisplayID
        let generation: UInt64
        let feature: DDCFeature
    }

    enum Status: Equatable, Sendable {
        case checking
        case unavailable(String)
        case ready(Target, level: Float)
    }

    private struct Reading {
        var value: UInt16
        var maximum: UInt16
        var lastRead: DispatchTime
        var restoreVolume: Float?
    }

    private struct Request {
        let level: Float
        let order: UInt64
        let target: Target
    }

    private enum FeatureState {
        case checking
        case unavailable(String)
        case ready(Reading)
    }

    private struct Display {
        let name: String
        let stableID: String
        var features: [DDCFeature: FeatureState]
    }

    private struct State {
        var generation: UInt64 = 0
        var order: UInt64 = 0
        var discovering = true
        var displays: [CGDirectDisplayID: Display] = [:]
        var writes: [Target: Request] = [:]
        var reading: Target?
        var reads: [Target] = []
        var pumping = false
    }

    private enum Operation {
        case write(Request, maximum: UInt16)
        case read(Target, initial: Bool, stableID: String)
        case discard
    }

    private let queue = DispatchQueue(label: "com.tact.ddc", qos: .utility)
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let discovery: any MonitorDiscovery
    private let defaults: UserDefaults
    private var channels: [CGDirectDisplayID: any MonitorChannel] = [:]
    private var channelGeneration: UInt64 = 0
    private var nextIO = DispatchTime.now() // accessed only by the queue
    private var failures: [Target: Int] = [:]
    private var writeFailures: [Target: Int] = [:]

    init(discovery: any MonitorDiscovery = IOAVMonitorBackend(), defaults: UserDefaults = .standard) {
        self.discovery = discovery
        self.defaults = defaults
    }

    var isAvailable: Bool { discovery.unavailableReason == nil }
    var unavailableReason: String? { discovery.unavailableReason }

    func refresh() {
        guard isAvailable else { return }
        let generation = state.withLock { current -> UInt64 in
            current.generation += 1
            current.discovering = true
            current.displays.removeAll()
            current.writes.removeAll()
            current.reads.removeAll()
            return current.generation
        }
        notifyStatusChanged()
        queue.asyncAfter(deadline: .now() + .milliseconds(350)) { [self] in
            guard isCurrent(generation) else { return }
            discover(generation: generation, retry: true)
        }
    }

    func status(for display: CGDirectDisplayID, feature: DDCFeature) -> Status {
        guard isAvailable else { return .unavailable(unavailableReason ?? "DDC/CI unavailable") }
        return state.withLock { current in
            status(display: display, feature: feature, state: current)
        }
    }

    func reports() -> [Report] {
        state.withLock { current in
            current.displays.map { id, display in
                Report(id: id, name: display.name,
                       brightness: description(of: display.features[.brightness]),
                       volume: description(of: display.features[.volume]))
            }.sorted { $0.id < $1.id }
        }
    }

    private func description(of feature: FeatureState?) -> String {
        switch feature {
        case .ready: return "Available"
        case .unavailable(let reason): return reason
        default: return "Checking"
        }
    }

    private func notifyStatusChanged() {
        NotificationCenter.default.post(name: Self.statusDidChange, object: self)
    }

    /// CoreAudio does not publish a CG display ID for a digital output.
    /// A unique display-name match avoids changing a different monitor.
    func audioStatus(named name: String) -> Status {
        guard isAvailable else { return .unavailable(unavailableReason ?? "DDC/CI unavailable") }
        return state.withLock { current in
            if current.discovering { return .checking }
            let matching = current.displays.filter { $0.value.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            guard matching.count == 1, let display = matching.keys.first else {
                return .unavailable(matching.isEmpty ? "No DDC/CI monitor matches the sound output" : "Multiple monitors match the sound output")
            }
            return status(display: display, feature: .volume, state: current)
        }
    }

    func set(_ level: Float, for target: Target) {
        guard level.isFinite else { return }
        enqueue(target) { _, _ in min(max(level, 0), 1) }
    }

    func setMuted(_ muted: Bool, for target: Target) {
        guard target.feature == .volume else { return }
        enqueue(target) { reading, level in
            if muted { return level > 0 ? 0 : nil }
            return level == 0 ? reading.restoreVolume ?? 0.25 : nil
        }
    }

    /// Refresh values adjusted from the monitor's controls while the panel is open.
    func poll(_ target: Target) {
        let schedule = state.withLock { current -> Bool in
            guard let reading = reading(for: target, state: current),
                  current.writes[target] == nil, current.reading != target, !current.reads.contains(target),
                  DispatchTime.now().uptimeNanoseconds - reading.lastRead.uptimeNanoseconds > 2_000_000_000 else { return false }
            current.reads.append(target)
            return startPump(&current)
        }
        if schedule { queue.async { [self] in pump() } }
    }

    private func status(display: CGDirectDisplayID, feature: DDCFeature, state: State) -> Status {
        if state.discovering { return .checking }
        guard let value = state.displays[display]?.features[feature] else {
            return .unavailable("No DDC/CI connection for this display")
        }
        switch value {
        case .checking: return .checking
        case .unavailable(let reason): return .unavailable(reason)
        case .ready(let reading):
            let target = Target(displayID: display, generation: state.generation, feature: feature)
            return .ready(target, level: state.writes[target]?.level ?? Float(reading.value) / Float(reading.maximum))
        }
    }

    private func reading(for target: Target, state: State) -> Reading? {
        guard target.generation == state.generation,
              case .ready(let reading) = state.displays[target.displayID]?.features[target.feature] else { return nil }
        return reading
    }

    private func enqueue(_ target: Target, level: (Reading, Float) -> Float?) {
        let schedule = state.withLock { current -> Bool in
            guard let reading = reading(for: target, state: current),
                  let desired = level(reading, current.writes[target]?.level ?? Float(reading.value) / Float(reading.maximum)) else { return false }
            current.order += 1
            let order = current.writes[target]?.order ?? current.order
            current.writes[target] = Request(level: desired, order: order, target: target)
            return startPump(&current)
        }
        if schedule { queue.async { [self] in pump() } }
    }

    private func startPump(_ state: inout State) -> Bool {
        guard !state.pumping else { return false }
        state.pumping = true
        return true
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        state.withLock { $0.generation == generation }
    }

    private func discover(generation: UInt64, retry: Bool) {
        let displays = discovery.connectedDisplays()
        let published = state.withLock { current -> Bool in
            guard current.generation == generation else { return false }
            current.discovering = false
            for display in displays {
                let features = DDCFeature.allCases.map { feature -> (DDCFeature, FeatureState) in
                    if display.channel == nil { return (feature, .unavailable(display.reason ?? "DDC/CI unavailable")) }
                    current.reads.append(Target(displayID: display.displayID, generation: generation, feature: feature))
                    return (feature, .checking)
                }
                current.displays[display.displayID] = Display(name: display.name, stableID: display.stableID,
                                                               features: Dictionary(uniqueKeysWithValues: features))
            }
            return true
        }
        guard published else { return }
        channels = Dictionary(uniqueKeysWithValues: displays.compactMap { display in
            display.channel.map { (display.displayID, $0) }
        })
        channelGeneration = generation
        failures.removeAll()
        writeFailures.removeAll()
        notifyStatusChanged()
        let schedule = state.withLock { !$0.reads.isEmpty && startPump(&$0) }
        if schedule { pump() }
        if retry && displays.contains(where: { $0.channel == nil }) {
            queue.asyncAfter(deadline: .now() + .seconds(2)) { [self] in
                // Retry topology discovery only if nothing was matched on the first pass.
                guard isCurrent(generation), channels.isEmpty else { return }
                discover(generation: generation, retry: false)
            }
        }
    }

    private func pump() {
        // Keep reads and writes spaced apart, even across different VCP codes.
        if DispatchTime.now().uptimeNanoseconds < nextIO.uptimeNanoseconds {
            queue.asyncAfter(deadline: nextIO) { [self] in pump() }
            return
        }
        let operation: Operation? = state.withLock { current in
            if let request = current.writes.values.min(by: { $0.order < $1.order }) {
                if let value = reading(for: request.target, state: current) { return .write(request, maximum: value.maximum) }
                current.writes.removeValue(forKey: request.target)
                return .discard
            }
            if !current.reads.isEmpty {
                let target = current.reads.removeFirst()
                guard let display = current.displays[target.displayID], target.generation == current.generation else {
                    return .discard
                }
                current.reading = target
                let initial = reading(for: target, state: current) == nil
                return .read(target, initial: initial, stableID: display.stableID)
            }
            current.pumping = false
            return nil
        }
        guard let operation else { return }
        switch operation {
        case .write(let request, let maximum):
            performWrite(request, maximum: maximum)
        case .read(let target, let initial, let stableID):
            performRead(target, initial: initial, stableID: stableID)
        case .discard:
            break
        }
        nextIO = .now() + .milliseconds(85)
        queue.asyncAfter(deadline: nextIO) { [self] in pump() }
    }

    private func performWrite(_ request: Request, maximum: UInt16) {
        let target = request.target
        guard isCurrent(target.generation), target.generation == channelGeneration,
              let channel = channels[target.displayID] else { return }
        let raw = UInt16((Double(request.level) * Double(maximum)).rounded())
        let ok = channel.write(target.feature, value: raw)
        if ok {
            writeFailures[target] = nil
        } else {
            writeFailures[target, default: 0] += 1
            if writeFailures[target] == 1 { return }
        }
        let remembered = state.withLock { current -> (Float, String)? in
            guard var reading = reading(for: target, state: current) else { return nil }
            // Compare the actual queued value as well as the order. A newer drag
            // sample must survive the completion of this I/O operation.
            if let pending = current.writes[target], pending.level == request.level {
                current.writes.removeValue(forKey: target)
            }
            if ok {
                let level = Float(raw) / Float(maximum)
                if target.feature == .volume, level > 0 {
                    reading.restoreVolume = level
                }
                reading.value = raw
                reading.lastRead = .now()
                current.displays[target.displayID]?.features[target.feature] = .ready(reading)
                if target.feature == .volume, level > 0 {
                    return (level, current.displays[target.displayID]?.stableID ?? "")
                }
            } else {
                current.writes.removeValue(forKey: target)
                current.displays[target.displayID]?.features[target.feature] = .unavailable("Monitor did not accept DDC/CI changes")
                current.reads.removeAll { $0 == target }
            }
            return nil
        }
        if let (level, id) = remembered { rememberVolume(level, id: id) }
        if !ok {
            Log.privateAPI.error("DDC/CI write failed for display \(target.displayID), code \(target.feature.rawValue)")
            notifyStatusChanged()
        }
    }

    private func performRead(_ target: Target, initial: Bool, stableID: String) {
        let reply: DDCFeature.Reply
        if isCurrent(target.generation), target.generation == channelGeneration, let channel = channels[target.displayID] {
            reply = channel.read(target.feature)
        } else {
            reply = .invalid
        }
        let storedVolume = target.feature == .volume && !stableID.isEmpty
            ? defaults.object(forKey: volumeKey(stableID)) as? Float : nil
        let savedVolume = storedVolume.flatMap { $0 > 0 && $0 <= 1 ? $0 : nil }
        let remembered = state.withLock { current -> Float? in
            current.reading = nil
            guard target.generation == current.generation else { return nil }
            switch reply {
            case .value(let value, let maximum):
                let level = Float(value) / Float(maximum)
                let restore = target.feature == .volume ? (value > 0 ? level : savedVolume) : nil
                current.displays[target.displayID]?.features[target.feature] =
                    .ready(Reading(value: value, maximum: maximum, lastRead: .now(), restoreVolume: restore))
                failures[target] = nil
                return value > 0 ? restore : nil
            case .unsupported:
                current.displays[target.displayID]?.features[target.feature] = .unavailable("This monitor does not support DDC/CI \(target.feature)")
                current.writes.removeValue(forKey: target)
            case .invalid:
                failures[target, default: 0] += 1
                if initial && failures[target] == 1 {
                    current.reads.append(target)
                } else if var previous = reading(for: target, state: current), failures[target, default: 0] < 3 {
                    previous.lastRead = .now()
                    current.displays[target.displayID]?.features[target.feature] = .ready(previous)
                } else {
                    current.displays[target.displayID]?.features[target.feature] = .unavailable("Monitor is not responding to DDC/CI")
                    current.writes.removeValue(forKey: target)
                }
            }
            return nil
        }
        if let remembered { rememberVolume(remembered, id: stableID) }
        if initial || reply == .unsupported || failures[target, default: 0] >= 3 { notifyStatusChanged() }
    }

    private func volumeKey(_ id: String) -> String { "ddcLastAudible.\(id)" }

    private func rememberVolume(_ level: Float, id: String) {
        guard !id.isEmpty, defaults.float(forKey: volumeKey(id)) != level else { return }
        defaults.set(level, forKey: volumeKey(id))
    }
}
