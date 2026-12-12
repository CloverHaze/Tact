import os

/// One `Logger` per subsystem. View them live in Terminal with:
///   log stream --predicate 'subsystem == "com.haptiker.Haptiker"' --level debug
/// or in Console.app (search for "Tact").
enum Log {
    static let subsystem = "com.haptiker.Haptiker"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let touch = Logger(subsystem: subsystem, category: "touch")
    static let permissions = Logger(subsystem: subsystem, category: "permissions")
    static let privateAPI = Logger(subsystem: subsystem, category: "private-api")
    static let ui = Logger(subsystem: subsystem, category: "ui")
}
