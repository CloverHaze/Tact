import CoreGraphics
import ColorSync
import Foundation
import IOKit
import TactCore

/// Used exclusively from the monitor I/O queue.
protocol MonitorChannel {
    func read(_ feature: DDCFeature) -> DDCFeature.Reply
    func write(_ feature: DDCFeature, value: UInt16) -> Bool
}

struct MonitorConnection {
    let displayID: CGDirectDisplayID
    let name: String
    let stableID: String
    let channel: (any MonitorChannel)?
    let reason: String?
}

protocol MonitorDiscovery {
    var unavailableReason: String? { get }
    func connectedDisplays() -> [MonitorConnection]
}

struct IOAVMonitorBackend: MonitorDiscovery {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Write = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn
    private typealias Read = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias DisplayInfo = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private struct API {
        let create: Create
        let write: Write
        let read: Read
        let displayInfo: DisplayInfo

        init?() {
            let io = PrivateFramework(name: "IOKit", path: "/System/Library/Frameworks/IOKit.framework/IOKit")
            let display = PrivateFramework(name: "CoreDisplay", path: "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay")
            guard let create = io.function("IOAVServiceCreateWithService", as: Create.self),
                  let write = io.function("IOAVServiceWriteI2C", as: Write.self),
                  let read = io.function("IOAVServiceReadI2C", as: Read.self),
                  let displayInfo = display.function("CoreDisplay_DisplayCreateInfoDictionary", as: DisplayInfo.self) else { return nil }
            self.create = create
            self.write = write
            self.read = read
            self.displayInfo = displayInfo
        }
    }

    private struct Channel: MonitorChannel {
        let service: CFTypeRef
        let chip: UInt32
        let api: API
        private let source: UInt32 = 0x51

        func read(_ feature: DDCFeature) -> DDCFeature.Reply {
            guard send(feature.request()) else { return .invalid }
            // DDC/CI monitors need time to prepare a reply to a Get VCP request.
            Thread.sleep(forTimeInterval: 0.05)
            var response = [UInt8](repeating: 0, count: 12)
            let result = response.withUnsafeMutableBytes {
                api.read(service, chip, source, $0.baseAddress!, UInt32($0.count))
            }
            guard result == kIOReturnSuccess else { return .invalid }
            return feature.decode(response)
        }

        func write(_ feature: DDCFeature, value: UInt16) -> Bool {
            send(feature.request(value: value))
        }

        private func send(_ bytes: [UInt8]) -> Bool {
            bytes.withUnsafeBytes {
                api.write(service, chip, source, $0.baseAddress!, UInt32($0.count)) == kIOReturnSuccess
            }
        }
    }

    private let api: API?

    init() {
        #if arch(arm64)
        api = API()
        #else
        api = nil
        #endif
    }

    var unavailableReason: String? {
        #if arch(arm64)
        api == nil ? "The macOS monitor-control API is unavailable" : nil
        #else
        "External monitor control requires Apple Silicon"
        #endif
    }

    func connectedDisplays() -> [MonitorConnection] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        let externalIDs = ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }
        guard !externalIDs.isEmpty else { return [] }
        let channels = api.map(Self.channels) ?? [:]
        let displays = externalIDs.map { display in
            let info = api?.displayInfo(display)?.takeRetainedValue() as NSDictionary?
            let names = info?["DisplayProductName"] as? [String: String]
            let name = names?["en_US"] ?? names?.sorted(by: { $0.key < $1.key }).first?.value
                ?? info?["DisplayProductName"] as? String ?? "External display"
            let uuid = CGDisplayCreateUUIDFromDisplayID(display).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
            let path = info?["IODisplayLocation"] as? String
            return (display: display, name: name, uuid: uuid, framebuffer: path.flatMap(Self.registryID))
        }
        let framebufferCounts = Dictionary(grouping: displays.compactMap(\.framebuffer), by: { $0 })
        return displays.map { display, name, uuid, framebuffer in
            if let framebuffer, framebufferCounts[framebuffer]?.count != 1 {
                return MonitorConnection(displayID: display, name: name, stableID: uuid, channel: nil,
                                         reason: "Multiple displays share this DDC/CI connection")
            }
            let channel = framebuffer.flatMap { channels[$0] }
            return MonitorConnection(displayID: display, name: name, stableID: uuid, channel: channel,
                                     reason: channel == nil ? unavailableReason ?? "No DDC/CI connection for this display" : nil)
        }
    }

    private static func registryID(_ path: String) -> UInt64? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        return registryID(entry)
    }

    private static func registryID(_ entry: io_registry_entry_t) -> UInt64? {
        var value: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(entry, &value) == KERN_SUCCESS ? value : nil
    }

    /// The DCP proxy appears in the IOService traversal for its framebuffer.
    /// CoreDisplay supplies the framebuffer's exact path for this CG display.
    /// Based on m1ddc's IORegistry and I2C transport observations:
    /// https://github.com/waydabber/m1ddc/tree/main/sources
    private static func channels(_ api: API) -> [UInt64: Channel] {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                           &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }

        var framebuffer: UInt64?
        var candidates: [UInt64: [Channel]] = [:]
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            if IOObjectConformsTo(entry, "IOMobileFramebuffer") != 0 {
                framebuffer = registryID(entry)
                continue
            }
            guard let framebuffer, IOObjectConformsTo(entry, "DCPAVServiceProxy") != 0,
                  property(entry, "Location") == "External",
                  let service = api.create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            candidates[framebuffer, default: []].append(Channel(service: service, chip: chipAddress(entry), api: api))
        }
        return candidates.compactMapValues { $0.count == 1 ? $0[0] : nil }
    }

    private static func chipAddress(_ entry: io_registry_entry_t) -> UInt32 {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return 0x37 }
        defer { IOObjectRelease(parent) }
        return property(parent, "EPICProviderClass") == "AppleDCPMCDP29XX" ? 0xB7 : 0x37
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }
}
