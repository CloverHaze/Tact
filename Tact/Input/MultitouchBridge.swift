import Foundation

// MARK: - Raw driver types
//
// Memory layout of one finger as MultitouchSupport hands it to us. This is not
// documented by Apple; it matches the layout used by every open-source
// MultitouchSupport client for over a decade. `MultitouchBridge` verifies the
// size at runtime (96 bytes) and refuses to run if it ever changes.

struct MTPoint { var x: Float; var y: Float }
struct MTVector { var position: MTPoint; var velocity: MTPoint }

struct MTTouchRaw {
    var frame: Int32
    var timestamp: Double
    var pathIndex: Int32        // stable id for this finger while it's down
    var state: Int32            // see TouchState
    var fingerID: Int32
    var handID: Int32
    var normalized: MTVector    // position 0...1, origin bottom-left
    var zTotal: Float           // contact size
    var field9: Int32
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var absolute: MTVector      // millimetres-ish
    var field14: Int32
    var field15: Int32
    var zDensity: Float
}

typealias MTDeviceRef = UnsafeMutableRawPointer

/// `void callback(MTDeviceRef, MTTouch*, int count, double timestamp, int frame, void *refcon)`
typealias MTContactFrameCallback = @convention(c) (
    MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32, UnsafeMutableRawPointer?
) -> Int32

// MARK: - Bridge

/// Typed access to the MultitouchSupport functions we use. Construction fails
/// (returns nil) if the framework or any required symbol is missing, or if the
/// touch struct size looks wrong, so callers can disable the feature cleanly.
final class MultitouchBridge {
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias RegisterWithRefcon = @convention(c) (MTDeviceRef, MTContactFrameCallback, UnsafeMutableRawPointer?) -> Void
    typealias Unregister = @convention(c) (MTDeviceRef, MTContactFrameCallback) -> Void
    typealias StartDevice = @convention(c) (MTDeviceRef, Int32) -> Int32
    typealias StopDevice = @convention(c) (MTDeviceRef) -> Int32
    typealias IsBuiltIn = @convention(c) (MTDeviceRef) -> Bool
    typealias GetDeviceID = @convention(c) (MTDeviceRef, UnsafeMutablePointer<UInt64>) -> Int32
    typealias GetDimensions = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    typealias GetFamilyID = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>) -> Int32

    static let expectedTouchSize = 96

    let createList: CreateList
    let register: RegisterWithRefcon
    let unregister: Unregister
    let start: StartDevice
    let stop: StopDevice
    let isBuiltIn: IsBuiltIn
    let getDeviceID: GetDeviceID
    let getDimensions: GetDimensions?
    let getFamilyID: GetFamilyID?

    /// Why the bridge could not be created (for the UI), set when init fails.
    private(set) static var lastFailureReason: String?

    init?() {
        guard MemoryLayout<MTTouchRaw>.size == Self.expectedTouchSize else {
            Self.fail("Unexpected MTTouch size \(MemoryLayout<MTTouchRaw>.size)")
            return nil
        }
        let fw = PrivateFramework(privateFramework: "MultitouchSupport")
        guard fw.isLoaded else { Self.fail("MultitouchSupport.framework not found"); return nil }
        guard
            let createList = fw.function("MTDeviceCreateList", as: CreateList.self),
            let register = fw.function("MTRegisterContactFrameCallbackWithRefcon", as: RegisterWithRefcon.self),
            let unregister = fw.function("MTUnregisterContactFrameCallback", as: Unregister.self),
            let start = fw.function("MTDeviceStart", as: StartDevice.self),
            let stop = fw.function("MTDeviceStop", as: StopDevice.self),
            let isBuiltIn = fw.function("MTDeviceIsBuiltIn", as: IsBuiltIn.self),
            let getDeviceID = fw.function("MTDeviceGetDeviceID", as: GetDeviceID.self)
        else {
            Self.fail("A required MultitouchSupport function is missing")
            return nil
        }
        self.createList = createList
        self.register = register
        self.unregister = unregister
        self.start = start
        self.stop = stop
        self.isBuiltIn = isBuiltIn
        self.getDeviceID = getDeviceID
        // Optional helpers: nice to have, not required.
        self.getDimensions = fw.function("MTDeviceGetSensorSurfaceDimensions", as: GetDimensions.self)
        self.getFamilyID = fw.function("MTDeviceGetFamilyID", as: GetFamilyID.self)
        Self.lastFailureReason = nil
    }

    private static func fail(_ reason: String) {
        lastFailureReason = reason
        Log.privateAPI.error("MultitouchBridge unavailable: \(reason, privacy: .public)")
    }
}
