import Foundation
import GroupActivities

/// Share the identity and timeline only. Each participant uses their own authorized source.
struct Watching: GroupActivity, Sendable {
    static let activityIdentifier = "dev.example.foyer.screening"
    let serverID: String
    let itemID: String
    let label: String
    let position: Double
    var metadata: GroupActivityMetadata {
        var v = GroupActivityMetadata()
        v.title = label
        v.type = .watchTogether
        v.supportsContinuationOnTV = true
        return v
    }
}

struct SharedTransport: Codable, Sendable {
    enum Action: String, Codable, Sendable { case play, pause, seek, request }
    let action: Action
    let seconds: Double
    let sent: Date
    let playing: Bool
}
