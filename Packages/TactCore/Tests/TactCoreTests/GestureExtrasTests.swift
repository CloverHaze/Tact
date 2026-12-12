import Foundation
import XCTest
@testable import TactCore

final class GestureExtrasTests: XCTestCase {
    func testOlderSettingsKeepDefaultMuteAndNoActivationKey() {
        let extras = GestureExtras(savedData: nil)
        XCTAssertEqual(extras.activationKey, .none)
        XCTAssertTrue(extras.shiftFineControl)
        XCTAssertEqual(extras.volume.action, .mute)
        XCTAssertEqual(extras.brightness.action, .off)
        XCTAssertEqual(extras.keyboard.action, .off)
    }

    func testSavedSettingsRoundTripAndRepairInvalidPresets() throws {
        var extras = GestureExtras()
        extras.activationKey = .leftOption
        extras.shiftFineControl = false
        extras.brightness = TapPreset(.custom)
        extras.brightness.customPercent = 40
        XCTAssertEqual(GestureExtras(savedData: try PropertyListEncoder().encode(extras)), extras)

        extras.keyboard.action = .mute
        extras.brightness.customPercent = 150
        let repaired = GestureExtras(savedData: try PropertyListEncoder().encode(extras))
        XCTAssertEqual(repaired.keyboard.action, .off)
        XCTAssertEqual(repaired.brightness.level, 1)
    }

    func testActivationUsesOnlyTheSelectedModifier() {
        XCTAssertTrue(ActivationKey.none.allows(functionHeld: false, leftOptionHeld: false))
        XCTAssertTrue(ActivationKey.leftOption.allows(functionHeld: false, leftOptionHeld: true))
        XCTAssertFalse(ActivationKey.leftOption.allows(functionHeld: true, leftOptionHeld: false))
        XCTAssertTrue(ActivationKey.function.allows(functionHeld: true, leftOptionHeld: false))
        XCTAssertFalse(ActivationKey.function.allows(functionHeld: false, leftOptionHeld: true))
    }

    func testShiftChangesOnlyTheNextIncrementAndDoesNotCompoundPersistentFineControl() {
        var extras = GestureExtras()
        XCTAssertEqual(extras.gain(fineControl: false, shiftHeld: false), 1.6)
        XCTAssertEqual(extras.gain(fineControl: false, shiftHeld: true), 0.4)
        XCTAssertEqual(extras.gain(fineControl: true, shiftHeld: true), 0.4)
        extras.shiftFineControl = false
        XCTAssertEqual(extras.gain(fineControl: false, shiftHeld: true), 1.6)
    }

    func testTapConfigurationFollowsSwapAndSkipsDisabledTools() {
        var edges = EdgePreferences()
        edges.swapSides = true
        var extras = GestureExtras()
        extras.volume.action = .off
        extras.brightness.action = .quarter
        extras.keyboard.action = .half
        let enabled = edges.gestureConfig(brightnessAvailable: true, keyboardAvailable: true,
                                          switcherEnabled: true, extras: extras)
        XCTAssertEqual(enabled.tapEdges, [.right, .top, .bottom])
        let unavailable = edges.gestureConfig(brightnessAvailable: false, keyboardAvailable: false, extras: extras)
        XCTAssertTrue(unavailable.tapEdges.isEmpty)
    }

    func testSecondTapRestoresLevelAndMuteIndependentlyPerTarget() {
        var cycle = PresetCycle<String>()
        let muted = PresetLevel(value: 0.83, muted: true)
        let dim = PresetLevel(value: 0.17)
        XCTAssertEqual(cycle.next(for: "sound", current: muted, preset: 0.5), PresetLevel(value: 0.5))
        XCTAssertEqual(cycle.next(for: "display", current: dim, preset: 0.25), PresetLevel(value: 0.25))
        XCTAssertEqual(cycle.next(for: "sound", current: PresetLevel(value: 0.5), preset: 0.5), muted)
        XCTAssertEqual(cycle.next(for: "display", current: PresetLevel(value: 0.25), preset: 0.25), dim)
        XCTAssertEqual(cycle.next(for: "sound", current: muted, preset: 0.5), PresetLevel(value: 0.5))
    }
}
