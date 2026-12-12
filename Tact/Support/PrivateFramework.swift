import Foundation

/// Loads a private (undocumented) Apple framework at runtime with `dlopen`, and
/// looks up C functions with `dlsym`. Nothing here ever crashes: a missing
/// framework or symbol just returns nil and is logged, so the feature that
/// needed it can be switched off with a reason shown to the user.
final class PrivateFramework {
    let name: String
    let path: String
    private let handle: UnsafeMutableRawPointer?

    init(name: String, path: String) {
        self.name = name
        self.path = path
        self.handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL)
        if handle == nil {
            let err = dlerror().map { String(cString: $0) } ?? "unknown error"
            Log.privateAPI.error("dlopen failed for \(name, privacy: .public): \(err, privacy: .public)")
        }
    }

    convenience init(privateFramework name: String) {
        self.init(name: name, path: "/System/Library/PrivateFrameworks/\(name).framework/\(name)")
    }

    var isLoaded: Bool { handle != nil }

    /// Returns the function pointer cast to `T` (a `@convention(c)` type), or nil.
    func function<T>(_ symbol: String, as type: T.Type) -> T? {
        guard let handle, let ptr = dlsym(handle, symbol) else {
            Log.privateAPI.error("Missing symbol \(symbol, privacy: .public) in \(self.name, privacy: .public)")
            return nil
        }
        return unsafeBitCast(ptr, to: type)
    }

    func hasSymbol(_ symbol: String) -> Bool {
        guard let handle else { return false }
        return dlsym(handle, symbol) != nil
    }
}
