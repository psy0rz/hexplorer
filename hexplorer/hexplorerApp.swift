import SwiftUI

@main
struct HexplorerApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Ensure CellStore is initialized on the main thread before any renderer accesses it
        _ = CellStore.shared

        // No tracking runs yet at launch, so a Live Activity from an earlier run is stale. This also
        // runs in a background relaunch after a swipe in the app switcher, which removes the activity.
        TrackingLiveActivityController.shared.endLeftoverActivities()

        // A swipe in the app switcher stops the process, but not the Live Activity. While tracking runs,
        // the location session keeps the app running in the background, so this notification arrives.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                TrackingLiveActivityController.shared.endAllActivitiesBeforeTermination()
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .onChange(of: scenePhase, initial: true) { _, newScenePhase in
            // Restart tracking if it was active before the app was terminated. Only in the foreground:
            // after a swipe in the app switcher, iOS can relaunch the app in the background. A restart
            // there would keep the app running, and the Live Activity cannot start in the background.
            let tracker = LocationTracker.shared
            if newScenePhase == .active, tracker.trackingWasActive, !tracker.isTracking {
                tracker.startTracking()
            }
        }
    }
}
