import XCTest
@testable import TactCore

final class TouchTests: XCTestCase {
    func testContactCountOnlyCountsPressingFingers() {
        let frame = TouchFrame(deviceID: 1, timestamp: 0, frameNumber: 0, touches: [
            Touch(id: 1, state: .touching, x: 0.5, y: 0.5),
            Touch(id: 2, state: .makeTouch, x: 0.2, y: 0.2),
            Touch(id: 3, state: .hoverInRange, x: 0.9, y: 0.9),
            Touch(id: 4, state: .breakTouch, x: 0.1, y: 0.1),
        ])
        XCTAssertEqual(frame.contactCount, 2)
    }

    func testTouchStateRawValuesMatchDriver() {
        XCTAssertEqual(TouchState(rawValue: 4), .touching)
        XCTAssertNil(TouchState(rawValue: 42))
    }
}
