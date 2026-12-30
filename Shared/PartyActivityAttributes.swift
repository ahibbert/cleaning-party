import ActivityKit
import Foundation

struct PartyActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var stepTitle: String
        var stepNumber: Int
        var totalSteps: Int
        var endDate: Date
        var paused: Bool
    }

    var partyID: UUID
    var partySize: String
    var targetMinutes: Int
}
