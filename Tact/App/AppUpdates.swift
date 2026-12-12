import Foundation
import Observation
#if canImport(Sparkle)
import Sparkle
#endif

enum UpdateChannel: String, CaseIterable {
    case stable, beta

    var label: String { self == .stable ? "Stable" : "Beta" }
}

@MainActor
@Observable
final class AppUpdates {
    var channel = UpdateChannel(rawValue: UserDefaults.standard.string(forKey: "updateChannel") ?? "") ?? .stable {
        didSet { UserDefaults.standard.set(channel.rawValue, forKey: "updateChannel") }
    }

    private(set) var canCheck = false
    private(set) var isConfigured = false

    #if canImport(Sparkle)
    @ObservationIgnored private let delegate = UpdateDelegate()
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var availability: NSKeyValueObservation?
    #endif

    func start() {
        #if canImport(Sparkle)
        guard controller == nil,
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: nil)
        self.controller = controller
        availability = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let canCheck = updater.canCheckForUpdates
            DispatchQueue.main.async { [weak self] in self?.canCheck = canCheck }
        }
        isConfigured = true
        controller.startUpdater()
        #endif
    }

    func check() {
        #if canImport(Sparkle)
        guard canCheck else { return }
        controller?.checkForUpdates(nil)
        #endif
    }
}

#if canImport(Sparkle)
private final class UpdateDelegate: NSObject, SPUUpdaterDelegate {
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UserDefaults.standard.string(forKey: "updateChannel") == UpdateChannel.beta.rawValue ? ["beta"] : []
    }
}
#endif
