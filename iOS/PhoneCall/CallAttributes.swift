import ActivityKit
import Foundation

struct CallAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable { var status: String }
    let started: Date
}
