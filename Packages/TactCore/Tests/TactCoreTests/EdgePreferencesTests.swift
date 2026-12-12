import Foundation
import XCTest
@testable import TactCore

final class EdgePreferencesTests: XCTestCase {
    func testMissingPreferencesPreservePhaseThreeDefaults() {
        let preferences = EdgePreferences(savedData: nil)
        let config = preferences.gestureConfig(brightnessAvailable: true, keyboardAvailable: true)
        XCTAssertEqual(config, GestureConfig())
        XCTAssertTrue(preferences.frozenCursor)
        XCTAssertFalse(preferences.fineControl)
    }

    func testPreferencesRoundTripAndClampSavedValues() throws {
        var preferences = EdgePreferences()
        preferences.swapSides = true
        preferences.bottomQuarterOnly = true
        preferences.fineControl = true
        preferences.showZones = true
        preferences.keyboardEnabled = false
        preferences.width = 0.12
        let saved = try PropertyListEncoder().encode(preferences)
        XCTAssertEqual(EdgePreferences(savedData: saved), preferences)

        preferences.width = 2
        preferences.sensitivity = -1
        let invalid = try PropertyListEncoder().encode(preferences)
        let recovered = EdgePreferences(savedData: invalid)
        XCTAssertEqual(recovered.width, EdgePreferences.widths.upperBound)
        XCTAssertEqual(recovered.sensitivity, 0)
        XCTAssertEqual(EdgePreferences(savedData: Data()), EdgePreferences())
    }

    func testSwapMovesVolumeTapAndRespectsAvailability() {
        var preferences = EdgePreferences()
        preferences.swapSides = true
        let config = preferences.gestureConfig(brightnessAvailable: false, keyboardAvailable: false)
        XCTAssertEqual(config.enabledEdges, [.left])
        XCTAssertEqual(config.tapEdges, [.left])

        preferences.volumeEnabled = false
        let disabled = preferences.gestureConfig(brightnessAvailable: true, keyboardAvailable: true)
        XCTAssertEqual(disabled.enabledEdges, [.right, .top])
        XCTAssertTrue(disabled.tapEdges.isEmpty)
    }

    func testHigherSensitivityShortensEngagementDistance() {
        var preferences = EdgePreferences()
        preferences.sensitivity = 0
        let low = preferences.gestureConfig(brightnessAvailable: true, keyboardAvailable: true)
        preferences.sensitivity = 1
        let high = preferences.gestureConfig(brightnessAvailable: true, keyboardAvailable: true)
        XCTAssertLessThan(high.engageDistance, low.engageDistance)
    }
}
