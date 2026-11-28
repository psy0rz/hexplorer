import Foundation
import MapKit
import SwiftUI
import GRDB

// MARK: - Supporting types

enum FlagColor: String, Codable, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray

    var id: String { rawValue }

    var uiColor: UIColor {
        switch self {
        case .red:    return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green:  return .systemGreen
        case .blue:   return .systemBlue
        case .purple: return .systemPurple
        case .gray:   return .systemGray
        }
    }

    var label: String { rawValue.capitalized }
}

enum FlagPriority: String, Codable, CaseIterable, Identifiable {
    /// Always visible — never hidden when pins overlap.
    case required
    /// Visible at most zoom levels; hidden when heavily overlapping.
    case high
    /// Hidden early when pins overlap; useful for informational markers.
    case low

    var id: String { rawValue }

    var displayPriority: MKFeatureDisplayPriority {
        switch self {
        case .required: return .required
        case .high:     return .defaultHigh
        case .low:      return .defaultLow
        }
    }

    var label: String {
        switch self {
        case .required: return "Always show"
        case .high:     return "Normal"
        case .low:      return "Hide first"
        }
    }

    /// One-line explanation of the marker behaviour, shown under the editor picker.
    var behaviourDescription: String {
        switch self {
        case .required: return "Stays on the map when markers overlap."
        case .high:     return ""
        case .low:      return "Hides first when markers overlap. No label."
        }
    }

    /// SF Symbol shown on the map marker and in the editor picker; nil shows no icon.
    var symbolName: String? {
        switch self {
        case .required: return "star.fill"
        case .high:     return "flag.fill"
        case .low:      return nil
        }
    }
}

// MARK: - Model

struct MapFlag: Codable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "flag"

    let id: UUID
    var latitude: Double
    var longitude: Double
    var label: String
    var color: FlagColor
    var priority: FlagPriority

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(
        id: UUID = UUID(),
        coordinate: CLLocationCoordinate2D,
        label: String = "",
        color: FlagColor = .red,
        priority: FlagPriority = .high
    ) {
        self.id = id
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.label = label
        self.color = color
        self.priority = priority
    }
}

// MARK: - Store

@Observable
final class FlagStore {
    static let shared = FlagStore()

    private(set) var flags: [MapFlag] = []

    private var databasePool: DatabasePool { CellStore.shared.databasePool }

    private init() {
        reloadFromDatabase()
    }

    func addFlag(_ flag: MapFlag) {
        do {
            try databasePool.write { db in try flag.insert(db) }
            flags.append(flag)
        } catch {
            print("FlagStore addFlag error: \(error)")
        }
    }

    func updateFlag(_ editedFlag: MapFlag) {
        do {
            try databasePool.write { db in try editedFlag.update(db) }
            if let editedFlagIndex = flags.firstIndex(where: { $0.id == editedFlag.id }) {
                flags[editedFlagIndex] = editedFlag
            }
        } catch {
            print("FlagStore updateFlag error: \(error)")
        }
    }

    func removeFlag(id: UUID) {
        do {
            _ = try databasePool.write { db in try MapFlag.deleteOne(db, key: id) }
            flags.removeAll { $0.id == id }
        } catch {
            print("FlagStore removeFlag error: \(error)")
        }
    }

    /// Reads all flags from the database again, for example after an import or a clear.
    func reloadFromDatabase() {
        do {
            flags = try databasePool.read { db in try MapFlag.fetchAll(db) }
        } catch {
            print("FlagStore reloadFromDatabase error: \(error)")
        }
    }
}
