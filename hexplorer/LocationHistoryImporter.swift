import Foundation

/// A file format with a location history that the app can import.
nonisolated enum LocationHistoryFormat: Sendable {
    /// `Timeline.json` or `location-history.json` from Google Maps. See `GoogleTimelineParser`.
    case googleTimeline
    /// A GPX file with recorded tracks. See `GPXParser`.
    case gpx

    /// The name of the format in the progress pill and the result alert.
    var displayName: String {
        switch self {
        case .googleTimeline: "Google Timeline"
        case .gpx: "GPX"
        }
    }

    /// Returns all locations in the file, oldest first.
    func readLocations(from fileURL: URL) throws -> [LocationVisit] {
        switch self {
        case .googleTimeline: try GoogleTimelineParser.readLocations(from: fileURL)
        case .gpx: try GPXParser.readLocations(from: fileURL)
        }
    }
}

/// Parses the ISO 8601 times in the imported files. Some times have fractional seconds and some do not.
nonisolated struct ISO8601TimeParser {
    private let fractionalSecondsFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let wholeSecondsFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func date(from timeText: String) -> Date? {
        fractionalSecondsFormatter.date(from: timeText) ?? wholeSecondsFormatter.date(from: timeText)
    }
}

/// Records the locations of an imported location history file as visits.
@MainActor
@Observable
final class LocationHistoryImporter {
    static let shared = LocationHistoryImporter()

    /// The format of the import that runs now, or nil when no import runs.
    private(set) var importingFormat: LocationHistoryFormat?
    private(set) var recordedLocationCount = 0
    private(set) var totalLocationCount = 0

    var isImporting: Bool { importingFormat != nil }

    /// The number of locations in one write transaction, so the progress can update between transactions.
    private static let locationsPerWriteBatch = 1_000

    private init() {}

    /// Reads the file and records all locations in it. Returns the number of new res-13 cells.
    func importLocations(from fileURL: URL, format: LocationHistoryFormat) async throws -> Int {
        importingFormat = format
        recordedLocationCount = 0
        totalLocationCount = 0
        defer { importingFormat = nil }

        let locations = try await Task.detached(priority: .userInitiated) {
            try format.readLocations(from: fileURL)
        }.value
        totalLocationCount = locations.count

        let cellStore = CellStore.shared
        var newLeafCellCount = 0
        var batchStartIndex = 0
        while batchStartIndex < locations.count {
            let batchEndIndex = min(batchStartIndex + Self.locationsPerWriteBatch, locations.count)
            let visitBatch = Array(locations[batchStartIndex..<batchEndIndex])
            let batchNewLeafCellIDs = try await Task.detached(priority: .userInitiated) {
                try cellStore.recordVisits(visitBatch)
            }.value
            newLeafCellCount += batchNewLeafCellIDs.count
            recordedLocationCount = batchEndIndex
            batchStartIndex = batchEndIndex
        }
        return newLeafCellCount
    }
}
