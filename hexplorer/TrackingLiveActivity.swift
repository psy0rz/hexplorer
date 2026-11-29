import ActivityKit
import Foundation

/// Starts, updates and ends the tracking Live Activity.
/// Its data type `TrackingActivityAttributes` is in HexplorerWidgets/TrackingActivityAttributes.swift,
/// which is a member of both the app and the widget extension.
@MainActor
final class TrackingLiveActivityController {
    static let shared = TrackingLiveActivityController()

    private var trackingActivity: Activity<TrackingActivityAttributes>?

    /// The last queued operation. Each operation waits for the one before it, so start, update and end
    /// run in the order of the calls. Without this, an end that comes before the start has
    /// finished finds no activity, and the activity that starts after it never ends.
    private var lastQueuedOperation: Task<Void, Never>?

    private init() {}

    /// Ends activities that are left from an earlier run. The system keeps a Live Activity
    /// after the app process stops, for example after a swipe in the app switcher.
    func endLeftoverActivities() {
        enqueue {
            await Self.endAllActivities()
        }
    }

    /// Ends activities that are left from an earlier run, then starts a new one.
    /// A request fails when the app is not in the foreground; then there is no activity for this session.
    func start(trackingStartDate: Date) {
        enqueue {
            await Self.endAllActivities()
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            do {
                self.trackingActivity = try Activity.request(
                    attributes: TrackingActivityAttributes(trackingStartDate: trackingStartDate),
                    content: ActivityContent(state: .init(newCellCount: 0), staleDate: nil)
                )
            } catch {
                print("Could not start the tracking Live Activity: \(error)")
            }
        }
    }

    func update(newCellCount: Int) {
        enqueue {
            guard let trackingActivity = self.trackingActivity else { return }
            await trackingActivity.update(ActivityContent(state: .init(newCellCount: newCellCount), staleDate: nil))
        }
    }

    func end(newCellCount: Int) {
        enqueue {
            guard let trackingActivity = self.trackingActivity else { return }
            self.trackingActivity = nil
            await trackingActivity.end(
                ActivityContent(state: .init(newCellCount: newCellCount), staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
    }

    /// Ends all activities before the process stops, for example after a swipe in the app switcher.
    /// The system keeps a Live Activity after the process stops, so without this it stays on the Lock Screen.
    /// Blocks the main thread until the activities have ended (at most 2 s), because the process stops
    /// right after the termination notification returns.
    func endAllActivitiesBeforeTermination() {
        let activitiesEnded = DispatchSemaphore(value: 0)
        // Detached and nonisolated: the main thread waits below, so the work must not need the main actor.
        Task.detached {
            await Self.endAllActivities()
            activitiesEnded.signal()
        }
        _ = activitiesEnded.wait(timeout: .now() + 2)
    }

    nonisolated private static func endAllActivities() async {
        for leftoverActivity in Activity<TrackingActivityAttributes>.activities {
            await leftoverActivity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Runs the operation after all operations that were queued before it.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previousOperation = lastQueuedOperation
        lastQueuedOperation = Task {
            await previousOperation?.value
            await operation()
        }
    }
}
