import ActivityKit
import Foundation

/// The Live Activity shown while a session runs: Lock Screen and Dynamic Island.
struct RigActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// `lost`: the Bluetooth link dropped mid-session; the app is reconnecting.
        enum Phase: String, Codable, Hashable { case heating, holding, done, lost }
        var phase: Phase
        var temperatureF: Int
        var targetF: Int
        /// When the hold ends, so the countdown ticks without updates.
        var holdEnds: Date?
        var holdSeconds: Int
        /// Temperature when the session started, for the heat-up progress.
        var startF: Int?
        /// How many 10 s extensions the hold already has, 0 to 9. Nil in
        /// content from before this was sent.
        var extendSteps: Int? = nil
        /// What the profile is doing once the timer runs: "Rising", "Easing
        /// down", "Holding". Nil before that, and in older content.
        var motion: String? = nil
    }

    var rigName: String
    var profile: String
    var unitsCelsius: Bool
}
