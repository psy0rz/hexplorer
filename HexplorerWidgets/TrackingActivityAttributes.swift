import ActivityKit
import Foundation

/// The data of the tracking Live Activity on the Lock Screen and in the Dynamic Island.
/// This file is a member of both the app (which starts the activity) and the widget extension
/// (which shows it), so the two always use the same type. It is `nonisolated`: the app makes its
/// types main-actor-isolated by default, and ActivityKit uses the type off the main actor.
nonisolated struct TrackingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// The number of res-13 cells in this tracking session that were not visited before.
        var newCellCount: Int
    }

    /// When tracking started. The system counts the duration from this date, so the app
    /// does not have to update the activity every second.
    var trackingStartDate: Date
}
