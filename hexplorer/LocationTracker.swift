import Foundation
import CoreLocation
import OSLog
import SwiftyH3

/// Debug messages about the location fixes. They show in the Xcode console and in Console.app.
nonisolated private let locationLogger = Logger(subsystem: "hexplorer", category: "LocationTracker")

@MainActor
@Observable
final class LocationTracker {
    static let shared = LocationTracker()

    /// Fixes with a larger error radius than this (in meters) are rejected.
    /// A res-13 cell has an edge of about 3.5 m, so a less accurate fix records the wrong cells.
    private static let maximumHorizontalAccuracy: CLLocationAccuracy = 20

    /// How often the buffer is written to the database while the app is active,
    /// so the map shows new cells quickly.
    private static let activeFlushInterval: TimeInterval = 1
    /// How often the buffer is written while the app is not active. Less frequent
    /// writes let the CPU and the disk stay idle longer.
    private static let inactiveFlushInterval: TimeInterval = 60

    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?
    private var updatesTask: Task<Void, Never>?

    private var locationBuffer: [CLLocation] = []
    private var flushTimer: Timer?
    private var lastLeafCellID: UInt64 = 0

    private(set) var isTracking = false
    private(set) var flushCount = 0
    /// The coordinates that the last flush wrote, so the map can skip a reload for visits outside its area.
    private(set) var lastFlushedCoordinates: [CLLocationCoordinate2D] = []

    /// The number of res-13 cells in this tracking session that were not visited before.
    private(set) var sessionNewCellCount = 0
    /// The start time of this tracking session, or nil when tracking is off.
    private(set) var trackingStartDate: Date?

    /// Set from the scene phase. Changes the flush interval, and flushes the buffer
    /// when the app becomes active or stops being active.
    var isAppActive = true {
        didSet {
            guard isAppActive != oldValue else { return }
            flushBuffer()
            if isTracking { scheduleFlushTimer() }
        }
    }

    var trackingWasActive: Bool {
        get { UserDefaults.standard.bool(forKey: "locationTrackingActive") }
        set { UserDefaults.standard.set(newValue, forKey: "locationTrackingActive") }
    }

    private init() {
        UserDefaults.standard.register(defaults: ["locationTrackingActive": true])
    }

    func startTracking() {
        guard !isTracking else { return }

        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }

        backgroundSession = CLBackgroundActivitySession()
        isTracking = true
        trackingWasActive = true
        sessionNewCellCount = 0
        let sessionStartDate = Date()
        trackingStartDate = sessionStartDate
        TrackingLiveActivityController.shared.start(trackingStartDate: sessionStartDate)
        
        scheduleFlushTimer()

        updatesTask = Task {
            do {
                for try await update in CLLocationUpdate.liveUpdates(.default) {
                    // Check the cancellation and not `isTracking`: after a quick stop and start,
                    // `isTracking` is true again for the new session, but this task is still the old one.
                    guard !Task.isCancelled else { break }
                    // A stationary update is also recorded: it has the position where the device
                    // stopped. When it is in the same cell as the last fix, the cell check skips it.
                    guard let location = update.location else { continue }
                    // A negative value means the fix has no valid coordinate.
                    guard location.horizontalAccuracy >= 0,
                          location.horizontalAccuracy <= Self.maximumHorizontalAccuracy else {
                        locationLogger.debug("Rejected location: horizontalAccuracy=\(location.horizontalAccuracy) m")
                        continue
                    }

                    let latLng = H3LatLng(
                        latitudeDegs: location.coordinate.latitude,
                        longitudeDegs: location.coordinate.longitude
                    )
                    // A fix in the same leaf cell as the last fix adds nothing. A fix without a cell
                    // cannot be recorded, so it is skipped too.
                    guard let leafCell = try? latLng.cell(at: CellStore.leafResolution),
                          leafCell.id != lastLeafCellID else { continue }
                    lastLeafCellID = leafCell.id

                    locationBuffer.append(location)
                }
            } catch {
                print("Location updates ended: \(error)")
            }

            // A cancelled task was stopped by `stopTracking()`, which also flushed the buffer.
            // Otherwise the updates ended by themselves, so stop the session that this task belongs to.
            if !Task.isCancelled {
                stopTracking()
            }
        }
    }

    func stopTracking() {
        isTracking = false
        trackingWasActive = false
        trackingStartDate = nil

        flushBuffer()

        updatesTask?.cancel()
        updatesTask = nil

        flushTimer?.invalidate()
        flushTimer = nil

        backgroundSession?.invalidate()
        backgroundSession = nil

        lastLeafCellID = 0
        TrackingLiveActivityController.shared.end(newCellCount: sessionNewCellCount)
    }

    /// Replaces the flush timer with one that fires at the interval for the current app state.
    private func scheduleFlushTimer() {
        flushTimer?.invalidate()
        let flushInterval = isAppActive ? Self.activeFlushInterval : Self.inactiveFlushInterval
        flushTimer = Timer.scheduledTimer(withTimeInterval: flushInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushBuffer()
            }
        }
        // Lets the system group the timer with other wakeups.
        flushTimer?.tolerance = flushInterval * 0.1
    }

    private func flushBuffer() {
        guard !locationBuffer.isEmpty else { return }
        let locationsToWrite = locationBuffer
        locationBuffer.removeAll()

        let visits = locationsToWrite.map {
            LocationVisit(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, visitedAt: $0.timestamp)
        }
        do {
            let newLeafCellIDs = try CellStore.shared.recordVisits(visits)
            sessionNewCellCount += newLeafCellIDs.count
            // Update the Live Activity only when the count changed, to keep the updates few.
            if !newLeafCellIDs.isEmpty {
                TrackingLiveActivityController.shared.update(newCellCount: sessionNewCellCount)
            }
            lastFlushedCoordinates = locationsToWrite.map(\.coordinate)
            flushCount += 1
        } catch {
            print("Failed to record visits: \(error)")
        }
    }
}
