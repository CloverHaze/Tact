import Foundation

/// A quick launch-time check of every private API Tact relies on, shown in
/// Settings ▸ About so a broken macOS update is visible instead of silent.
struct Capability: Identifiable, Hashable {
    let id: String
    let feature: String
    let api: String
    let isAvailable: Bool
    let detail: String
}

enum CapabilityReport {
    static func probe() -> [Capability] {
        var result: [Capability] = []

        let mt = PrivateFramework(privateFramework: "MultitouchSupport")
        let mtSymbols = ["MTDeviceCreateList", "MTRegisterContactFrameCallbackWithRefcon",
                         "MTUnregisterContactFrameCallback", "MTDeviceStart", "MTDeviceStop"]
        result.append(make(id: "touch", feature: "Trackpad touches", api: "MultitouchSupport",
                           framework: mt, symbols: mtSymbols))

        let haptic = ["MTActuatorCreateFromDeviceID", "MTActuatorOpen", "MTActuatorActuate"].allSatisfy(mt.hasSymbol)
        result.append(Capability(id: "actuator", feature: "Crisp haptic ticks (optional)", api: "MTActuator",
                                 isAvailable: haptic,
                                 detail: haptic ? "Available" : "Not found, will use NSHapticFeedbackManager"))

        let ds = PrivateFramework(privateFramework: "DisplayServices")
        result.append(make(id: "brightness", feature: "Built-in display brightness", api: "DisplayServices",
                           framework: ds, symbols: ["DisplayServicesGetBrightness", "DisplayServicesSetBrightness"]))

        let cb = PrivateFramework(privateFramework: "CoreBrightness")
        let kbClass: AnyClass? = cb.isLoaded ? NSClassFromString("KeyboardBrightnessClient") : nil
        let kbOK = kbClass.map { cls in
            ["brightnessForKeyboard:", "setBrightness:forKeyboard:", "copyKeyboardBacklightIDs"]
                .allSatisfy { (cls as? NSObject.Type)?.instancesRespond(to: NSSelectorFromString($0)) ?? false }
        } ?? false
        result.append(Capability(id: "keyboard", feature: "Keyboard backlight", api: "CoreBrightness",
                                 isAvailable: kbOK,
                                 detail: kbOK ? "Available" : (cb.isLoaded ? "KeyboardBrightnessClient changed or missing" : "CoreBrightness not found")))

        let ddc = IOAVMonitorBackend()
        result.append(Capability(id: "ddc", feature: "External monitors (DDC/CI)", api: "IOAVService",
                                 isAvailable: ddc.unavailableReason == nil,
                                 detail: ddc.unavailableReason ?? "Available for supported monitor connections"))

        for c in result where !c.isAvailable {
            Log.privateAPI.error("Capability unavailable: \(c.feature, privacy: .public): \(c.detail, privacy: .public)")
        }
        return result
    }

    private static func make(id: String, feature: String, api: String,
                             framework: PrivateFramework, symbols: [String]) -> Capability {
        guard framework.isLoaded else {
            return Capability(id: id, feature: feature, api: api, isAvailable: false,
                              detail: "\(framework.name) could not be loaded")
        }
        let missing = symbols.filter { !framework.hasSymbol($0) }
        return Capability(id: id, feature: feature, api: api, isAvailable: missing.isEmpty,
                          detail: missing.isEmpty ? "Available" : "Missing: \(missing.joined(separator: ", "))")
    }
}
