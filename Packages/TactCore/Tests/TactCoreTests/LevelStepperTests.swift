import XCTest
@testable import TactCore

final class LevelStepperTests: XCTestCase {
    func testSmoothFollowsFinger() {
        var s = LevelStepper(start: 0.5, step: .smooth)
        _ = s.apply(delta: 0.013)
        XCTAssertEqual(s.value, 0.513, accuracy: 1e-5)
    }

    func testSmoothTicksEverySixteenth() {
        var s = LevelStepper(start: 0.0001, step: .smooth)
        var ticks = 0
        for _ in 0..<100 { if s.apply(delta: 0.005) == .step { ticks += 1 } }   // 0 → 0.5
        XCTAssertEqual(ticks, 8)
    }

    func testFivePercentSnapsInDirectionOfTravel() {
        var s = LevelStepper(start: 0.37, step: .five)
        XCTAssertEqual(s.apply(delta: 0.001), .none)
        XCTAssertEqual(s.value, 0.37, accuracy: 1e-5)          // didn't drop to 0.35
        XCTAssertEqual(s.apply(delta: 0.006), .step)            // raw 0.377 → 0.40
        XCTAssertEqual(s.value, 0.40, accuracy: 1e-5)
    }

    func testFivePercentDown() {
        var s = LevelStepper(start: 0.37, step: .five)
        XCTAssertEqual(s.apply(delta: -0.025), .step)           // raw 0.345 → 0.35
        XCTAssertEqual(s.value, 0.35, accuracy: 1e-5)
    }

    func testOneTickPerStep() {
        var s = LevelStepper(start: 0.5, step: .ten)
        var ticks = 0
        for _ in 0..<30 { if s.apply(delta: 0.01) == .step { ticks += 1 } }      // 0.5 → 0.8
        XCTAssertEqual(ticks, 3)
        XCTAssertEqual(s.value, 0.8, accuracy: 1e-5)
    }

    func testBoundaryTickAtTopOnlyOnce() {
        var s = LevelStepper(start: 0.95, step: .smooth)
        var ticks: [LevelStepper.Tick] = []
        for _ in 0..<20 { ticks.append(s.apply(delta: 0.01)) }
        XCTAssertEqual(ticks.filter { $0 == .boundary }.count, 1)
        XCTAssertEqual(s.value, 1)
    }

    func testBoundaryAtZeroWithSteps() {
        var s = LevelStepper(start: 0.12, step: .ten)
        var last: LevelStepper.Tick = .none
        for _ in 0..<20 { let t = s.apply(delta: -0.01); if t != .none { last = t } }
        XCTAssertEqual(s.value, 0)
        XCTAssertEqual(last, .boundary)
    }

    func testReversingAtTopRespondsImmediately() {
        var s = LevelStepper(start: 0.9, step: .smooth)
        for _ in 0..<50 { _ = s.apply(delta: 0.01) }            // way past 100%
        _ = s.apply(delta: -0.02)
        XCTAssertEqual(s.value, 0.98, accuracy: 1e-5)            // no dead zone from overshoot
    }

    func testReachesExactEndFromOffGridStart() {
        var s = LevelStepper(start: 0.97, step: .five)
        _ = s.apply(delta: 0.05)
        XCTAssertEqual(s.value, 1)
    }
}
