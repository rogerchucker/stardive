import AppIntents
import Foundation

extension Notification.Name {
    static let stardiveStopRequested = Notification.Name("stardive.stopRequested")
    static let stardiveCancelRequested = Notification.Name("stardive.cancelRequested")
}

/// The Stop button in the Dynamic Island. A LiveActivityIntent runs in the app's process, so
/// posting here reaches the running session without bringing the app to the front.
struct StopSessionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "End Stardive Session"
    static var isDiscoverable: Bool = false
    @Parameter(title: "Session") var sessionID: String?

    init() {}
    init(sessionID: String?) { self.sessionID = sessionID }

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stardiveStopRequested, object: sessionID)
        return .result()
    }
}

/// The Cancel button shown while a risky action counts down.
struct CancelConfirmationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Cancel Stardive Action"
    static var isDiscoverable: Bool = false
    @Parameter(title: "Session") var sessionID: String?

    init() {}
    init(sessionID: String?) { self.sessionID = sessionID }

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stardiveCancelRequested, object: sessionID)
        return .result()
    }
}
