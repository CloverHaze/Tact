import XCTest
@testable import TactCore

/// Builds synthetic touch sequences at 100 frames/second.
private struct Script {
    var engine: GestureEngine
    var time: Double = 0
    var events: [GestureEvent] = []
    var buttonDown = false
    var canStart = true

    init(_ config: GestureConfig = GestureConfig()) { engine = GestureEngine(config: config) }

    /// One frame with the given fingers (id, x, y).
    mutating func frame(_ fingers: [(Int32, Float, Float)], size: Float = 0.5) {
        let touches = fingers.map { Touch(id: $0.0, state: .touching, x: $0.1, y: $0.2, size: size) }
        let f = TouchFrame(deviceID: 1, timestamp: time, frameNumber: Int32(time * 100), touches: touches)
        engine.process(f, buttonDown: buttonDown, canStart: canStart) { events.append($0) }
        time += 0.01
    }

    mutating func lift() { frame([]) }

    mutating func wait(_ seconds: Double) { time += seconds }

    /// Move one finger in a straight line over `frames` frames.
    mutating func drag(id: Int32 = 1, from a: (Float, Float), to b: (Float, Float), frames: Int = 20) {
        for i in 0...frames {
            let t = Float(i) / Float(frames)
            frame([(id, a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)])
        }
    }

    mutating func tap(at p: (Float, Float)) {
        frame([(1, p.0, p.1)])
        frame([(1, p.0, p.1)])
        lift()
    }

    var slideTotal: Float {
        events.reduce(0) { if case .slide(_, let d) = $1 { $0 + d } else { $0 } }
    }
    func has(_ e: GestureEvent) -> Bool { events.contains(e) }
    var hasAnySlide: Bool { events.contains { if case .slideBegan = $0 { true } else { false } } }
}

final class GestureEngineTests: XCTestCase {

    // MARK: Slides

    func testRightEdgeSlideUpEngagesAndReportsPositiveDeltas() {
        var s = Script()
        s.drag(from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertTrue(s.has(.armed(.right)))
        XCTAssertTrue(s.has(.slideBegan(.right)))
        XCTAssertGreaterThan(s.slideTotal, 0.3)        // 0.4 travel minus the engage dead zone
        XCTAssertLessThanOrEqual(s.slideTotal, 0.4)
        XCTAssertTrue(s.engine.isEngaged)
        s.lift()
        XCTAssertTrue(s.has(.slideEnded(.right)))
        XCTAssertEqual(s.engine.phase, .idle)
    }

    func testSlideDownReportsNegativeDeltas() {
        var s = Script()
        s.drag(from: (0.96, 0.8), to: (0.96, 0.4))
        XCTAssertLessThan(s.slideTotal, -0.3)
    }

    func testLeftEdgeSlide() {
        var s = Script()
        s.drag(from: (0.03, 0.2), to: (0.03, 0.6))
        XCTAssertTrue(s.has(.slideBegan(.left)))
    }

    func testTopEdgeSlidesSideways() {
        var s = Script()
        s.drag(from: (0.3, 0.95), to: (0.6, 0.95))
        XCTAssertTrue(s.has(.slideBegan(.top)))
        XCTAssertGreaterThan(s.slideTotal, 0.2)
    }

    func testTopEdgeVerticalMovementIsNotASlide() {
        var s = Script()
        s.drag(from: (0.5, 0.97), to: (0.5, 0.6))
        XCTAssertFalse(s.hasAnySlide)
    }

    func testTinyMovementDoesNotEngage() {
        var s = Script()
        s.drag(from: (0.96, 0.5), to: (0.96, 0.52))
        XCTAssertFalse(s.hasAnySlide)
        XCTAssertEqual(s.engine.phase, .candidate)
    }

    func testSettingsChangeEndsSlideAndWaitsForLift() {
        var s = Script()
        s.drag(from: (0.97, 0.25), to: (0.97, 0.5))
        s.events.removeAll()
        s.engine.cancelUntilLift { s.events.append($0) }
        XCTAssertEqual(s.events, [.slideEnded(.right)])
        s.drag(from: (0.97, 0.5), to: (0.97, 0.8))
        XCTAssertEqual(s.events, [.slideEnded(.right)])
        s.lift()
        s.drag(from: (0.97, 0.25), to: (0.97, 0.5))
        XCTAssertTrue(s.has(.slideBegan(.right)))
    }

    // MARK: Guards

    func testActivationIsLatchedAtTouchdown() {
        var script = Script()
        script.canStart = false
        script.frame([(1, 0.96, 0.3)])
        script.canStart = true
        script.drag(from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertFalse(script.hasAnySlide)
        script.lift()

        script.frame([(1, 0.96, 0.3)])
        script.canStart = false
        script.drag(from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertTrue(script.hasAnySlide)
    }

    func testDoubleTapCannotPairAcrossATouchWithoutTheActivationKey() {
        var script = Script()
        script.tap(at: (0.96, 0.5))
        script.canStart = false
        script.tap(at: (0.96, 0.5))
        script.canStart = true
        script.tap(at: (0.96, 0.5))
        XCTAssertFalse(script.has(.doubleTap(.right)))
    }

    func testFingerStartingInMiddleAndSlidingIntoEdgeIsIgnored() {
        var s = Script()
        s.drag(from: (0.5, 0.5), to: (0.97, 0.5))
        s.drag(from: (0.97, 0.5), to: (0.97, 0.9))   // same finger keeps going up the edge
        XCTAssertFalse(s.hasAnySlide)
        XCTAssertTrue(s.events.isEmpty)
    }

    func testTwoFingerScrollAtEdgeIsIgnored() {
        var s = Script()
        for i in 0...20 {
            let y = 0.3 + Float(i) * 0.02
            s.frame([(1, 0.95, y), (2, 0.88, y)])
        }
        XCTAssertFalse(s.hasAnySlide)
        XCTAssertTrue(s.events.isEmpty)
    }

    func testSecondFingerLandingFirstThenOneAtEdgeIsIgnored() {
        var s = Script()
        s.frame([(2, 0.5, 0.5)])                 // a finger is already resting
        s.drag(id: 1, from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertFalse(s.hasAnySlide)
    }

    func testSecondFingerDuringSlideEndsIt() {
        var s = Script()
        s.drag(from: (0.96, 0.3), to: (0.96, 0.5))
        XCTAssertTrue(s.engine.isEngaged)
        s.frame([(1, 0.96, 0.52), (2, 0.5, 0.5)])
        XCTAssertTrue(s.has(.slideEnded(.right)))
        XCTAssertEqual(s.engine.phase, .rejected)
        let before = s.events.count
        s.frame([(1, 0.96, 0.7)])                 // second finger lifts; still rejected
        XCTAssertEqual(s.events.count, before)
        s.lift()
        XCTAssertEqual(s.engine.phase, .idle)
    }

    func testMovingAcrossTheEdgeCancels() {
        var s = Script()
        s.drag(from: (0.97, 0.5), to: (0.7, 0.52))   // sliding inward = normal pointing
        XCTAssertFalse(s.hasAnySlide)
        XCTAssertEqual(s.engine.phase, .rejected)
    }

    func testDiagonalMovementDoesNotEngage() {
        var s = Script()
        // Equal physical movement along and across: ratio 1 < 2.
        s.drag(from: (0.95, 0.40), to: (0.95 - 0.05 / 1.6, 0.45))
        XCTAssertFalse(s.hasAnySlide)
    }

    func testButtonHeldPreventsEngaging() {
        var s = Script()
        s.buttonDown = true
        s.drag(from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertFalse(s.hasAnySlide)
    }

    func testPalmIsIgnoredWhenThresholdSet() {
        var config = GestureConfig()
        config.maxTouchSize = 2
        var s = Script(config)
        for i in 0...20 { s.frame([(1, 0.96, 0.3 + Float(i) * 0.02)], size: 5) }
        XCTAssertFalse(s.hasAnySlide)
    }

    func testDisabledEdgeIsIgnored() {
        var config = GestureConfig()
        config.enabledEdges = [.left]
        var s = Script(config)
        s.drag(from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertFalse(s.hasAnySlide)
    }

    func testBottomQuarterOnly() {
        var config = GestureConfig()
        config.bottomQuarterOnly = true
        var s = Script(config)
        s.drag(from: (0.96, 0.5), to: (0.96, 0.8))
        XCTAssertFalse(s.hasAnySlide)
        s.lift()
        s.drag(from: (0.96, 0.05), to: (0.96, 0.24))
        XCTAssertTrue(s.has(.slideBegan(.right)))
    }

    func testCornerPicksEdgeFromDirection() {
        var config = GestureConfig()
        config.enabledEdges = [.right, .top]
        var s = Script(config)
        s.drag(from: (0.97, 0.97), to: (0.97, 0.6))   // down from top-right corner
        XCTAssertTrue(s.has(.slideBegan(.right)))
        s.lift()
        s.events.removeAll()
        s.drag(from: (0.97, 0.97), to: (0.7, 0.97))   // left from the same corner
        XCTAssertTrue(s.has(.slideBegan(.top)))
    }

    func testNewGestureWorksAfterRejection() {
        var s = Script()
        s.drag(from: (0.5, 0.5), to: (0.6, 0.5))
        s.lift()
        s.drag(from: (0.96, 0.3), to: (0.96, 0.7))
        XCTAssertTrue(s.has(.slideBegan(.right)))
    }

    func testResetEndsSlide() {
        var s = Script()
        s.drag(from: (0.96, 0.3), to: (0.96, 0.6))
        var ended: [GestureEvent] = []
        s.engine.reset { ended.append($0) }
        XCTAssertEqual(ended, [.slideEnded(.right)])
        XCTAssertEqual(s.engine.phase, .idle)
    }

    // MARK: Taps

    func testDoubleTapOnRightEdge() {
        var s = Script()
        s.tap(at: (0.96, 0.5))
        s.wait(0.1)
        s.tap(at: (0.96, 0.51))
        XCTAssertEqual(s.events.filter { $0 == .tap(.right) }.count, 2)
        XCTAssertTrue(s.has(.doubleTap(.right)))
    }

    func testSingleTapIsNotDoubleTap() {
        var s = Script()
        s.tap(at: (0.96, 0.5))
        XCTAssertTrue(s.has(.tap(.right)))
        XCTAssertFalse(s.has(.doubleTap(.right)))
    }

    func testSlowTapsAreNotDoubleTap() {
        var s = Script()
        s.tap(at: (0.96, 0.5))
        s.wait(0.6)
        s.tap(at: (0.96, 0.5))
        XCTAssertFalse(s.has(.doubleTap(.right)))
    }

    func testTripleTapGivesOneDoubleTap() {
        var s = Script()
        for _ in 0..<3 { s.tap(at: (0.96, 0.5)); s.wait(0.1) }
        XCTAssertEqual(s.events.filter { $0 == .doubleTap(.right) }.count, 1)
    }

    func testLongPressIsNotATap() {
        var s = Script()
        for _ in 0..<40 { s.frame([(1, 0.96, 0.5)]) }   // 0.4 s
        s.lift()
        XCTAssertFalse(s.has(.tap(.right)))
    }

    func testTapsInMiddleAreIgnored() {
        var s = Script()
        s.tap(at: (0.5, 0.5)); s.wait(0.1); s.tap(at: (0.5, 0.5))
        XCTAssertTrue(s.events.isEmpty)
    }

    func testTapOnEdgeWithoutTapActionIsNotReported() {
        var s = Script()   // default tapEdges = [.right]
        s.tap(at: (0.03, 0.5)); s.wait(0.1); s.tap(at: (0.03, 0.5))
        XCTAssertFalse(s.events.contains { if case .tap = $0 { true } else { false } })
    }

    func testTwoFingerTapAtEdgeIsNotATap() {
        var s = Script()
        s.frame([(1, 0.96, 0.5), (2, 0.85, 0.5)])
        s.lift()
        s.wait(0.1)
        s.frame([(1, 0.96, 0.5), (2, 0.85, 0.5)])
        s.lift()
        XCTAssertTrue(s.events.isEmpty)
    }

    // MARK: App switcher

    func testSlowSlideOpensBottomSwitcherBeforeFingerLiftsInEitherDirection() {
        let config = EdgePreferences().gestureConfig(brightnessAvailable: true, keyboardAvailable: true,
                                                     switcherEnabled: true)
        for direction: Float in [-1, 1] {
            var script = Script(config)
            script.drag(from: (0.5, 0.05), to: (0.5 + 0.3 * direction, 0.05), frames: 80)
            XCTAssertTrue(script.has(.slideBegan(.bottom)))
            XCTAssertTrue(script.engine.isEngaged)
            XCTAssertGreaterThan(script.slideTotal * direction, 0.25)
            script.lift()
            XCTAssertTrue(script.has(.slideEnded(.bottom)))
        }
    }

    func testDiagonalBottomMotionDoesNotOpenSwitcher() {
        let config = EdgePreferences().gestureConfig(brightnessAvailable: true, keyboardAvailable: true,
                                                     switcherEnabled: true)
        var script = Script(config)
        script.drag(from: (0.5, 0.05), to: (0.6, 0.3))
        XCTAssertFalse(script.has(.slideBegan(.bottom)))
    }

    func testBottomEdgeIsOffByDefaultAndCanDoubleTapWhenEnabled() {
        let preferences = EdgePreferences()
        var off = Script(preferences.gestureConfig(brightnessAvailable: true, keyboardAvailable: true))
        off.tap(at: (0.5, 0.05))
        off.tap(at: (0.5, 0.05))
        off.drag(from: (0.3, 0.05), to: (0.6, 0.05), frames: 10)
        off.lift()
        XCTAssertTrue(off.events.isEmpty)

        var on = Script(preferences.gestureConfig(brightnessAvailable: true, keyboardAvailable: true,
                                                  switcherEnabled: true))
        on.tap(at: (0.5, 0.05))
        on.tap(at: (0.5, 0.05))
        XCTAssertTrue(on.has(.doubleTap(.bottom)))
    }

    func testBottomSlideEndsIfFingerLeavesTheEdgeAcrossItsWidth() {
        var config = GestureConfig()
        config.enabledEdges = [.bottom]
        var s = Script(config)
        s.drag(from: (0.3, 0.05), to: (0.45, 0.05), frames: 5)
        s.drag(from: (0.45, 0.05), to: (0.6, 0.17), frames: 6)
        s.lift()
        XCTAssertTrue(s.has(.slideEnded(.bottom)))
        XCTAssertFalse(s.engine.isEngaged)
    }

    func testBottomSlideEndsWhenButtonIsPressedAfterEngagement() {
        var config = GestureConfig()
        config.enabledEdges = [.bottom]
        var s = Script(config)
        s.drag(from: (0.3, 0.05), to: (0.6, 0.05), frames: 10)
        s.buttonDown = true
        s.lift()
        XCTAssertTrue(s.has(.slideEnded(.bottom)))
        XCTAssertFalse(s.engine.isEngaged)
    }
}
