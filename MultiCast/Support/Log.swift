import Foundation
import os

/// os.Logger categories. Never log from an audio thread (nothing in the C core does).
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "app.multicast.MultiCast"
    static let devices = Logger(subsystem: subsystem, category: "devices")
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let recovery = Logger(subsystem: subsystem, category: "recovery")
    static let ui = Logger(subsystem: subsystem, category: "ui")
}

/// Every aggregate device / tap MultiCast creates carries this UID prefix, so
/// leftovers from a crash can be found and destroyed on next launch.
enum MultiCastIDs {
    static let prefix = "app.multicast."
    static let multiOutputPrefix = prefix + "multiout."
    static let tapAggregatePrefix = prefix + "tapagg."

    static func isOurs(_ uid: String) -> Bool { uid.hasPrefix(prefix) }
}
