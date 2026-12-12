import ActivityKit

struct SSHActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let count: Int
        let needsVerification: Bool
    }
}
