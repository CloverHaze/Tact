import XCTest
@testable import TactCore

final class DDCTests: XCTestCase {
    func testGetAndSetPacketsUseExpectedChecksumsAndByteOrder() {
        XCTAssertEqual(DDCFeature.brightness.request(), [0x82, 0x01, 0x10, 0xAC])
        XCTAssertEqual(DDCFeature.volume.request(value: 300), [0x84, 0x03, 0x62, 0x01, 0x2C, 0xF7])
    }

    func testReadsNativeRangeAndAcceptsIOAVLengthSubstitution() {
        let reply: [UInt8] = [0x6E, 0x88, 0x02, 0, 0x10, 0, 0x01, 0x2C, 0, 0x78, 0xF1]
        XCTAssertEqual(DDCFeature.brightness.decode(reply), .value(current: 120, maximum: 300))
        var substituted = reply
        substituted[1] = 0x51
        XCTAssertEqual(DDCFeature.brightness.decode(substituted), .value(current: 120, maximum: 300))
    }

    func testRecognizesUnsupportedAndRejectsMalformedReplies() {
        let unsupported: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x62, 0, 0, 0, 0, 0, 0xD7]
        XCTAssertEqual(DDCFeature.volume.decode(unsupported), .unsupported)
        XCTAssertEqual(DDCFeature.brightness.decode(unsupported), .invalid)
        XCTAssertEqual(DDCFeature.volume.decode(Array(unsupported.dropLast())), .invalid)
        var badChecksum = unsupported
        badChecksum[10] ^= 0x01
        XCTAssertEqual(DDCFeature.volume.decode(badChecksum), .invalid)
    }
}
