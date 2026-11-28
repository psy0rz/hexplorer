import Foundation

/// How the map decides the density (partial, dense or full) of a visited cell.
enum FilterMode: String, CaseIterable, Identifiable {
    /// How recently the cell was visited (`lastVisitedAt`).
    case time       = "Time"
    /// How well the cell is explored: the exploration score from its visited leaf cells
    /// (0.5 ≈ one route through the cell, 1 = fully visited), the same at every zoom level.
    case coverage   = "Coverage"
    /// How often the cell was visited (`visitCount`).
    case visits     = "Visits"
    /// How recently the cell was visited for the first time (`firstVisitedAt`).
    case discovered = "Discovered"

    var id: String { rawValue }

    /// The SF Symbol of the mode, on the filter button and next to the explanation in the panel.
    var systemImage: String {
        switch self {
        case .time:       "clock"
        case .coverage:   "square.grid.3x3.fill"
        case .visits:     "repeat"
        case .discovered: "sparkles"
        }
    }

    /// One sentence for the filter panel that tells what the mode shows.
    var explanation: String {
        switch self {
        case .time:       "Colors cells by how recently you were last there."
        case .coverage:   "Colors cells by how well you explored them: 0.5 is about one route through the cell, 1 is everything."
        case .visits:     "Colors cells by how many times you came back to them."
        case .discovered: "Colors cells by when you visited them for the first time."
        }
    }

    // MARK: - Slider

    /// The selectable values of the slider of this mode, from low to high.
    var stops: [FilterStop] {
        switch self {
        case .time, .discovered: FilterStop.ageStops
        case .coverage:          FilterStop.coverageStops
        case .visits:            FilterStop.visitCountStops
        }
    }

    /// True for ages, where a lower value is denser: the lower thumb is the border between full
    /// and dense, the upper thumb the border between dense and partial.
    /// False for amounts, where a higher value is denser: the lower thumb is the border between
    /// partial and dense, the upper thumb the border between dense and full.
    var lowerValueIsDenser: Bool {
        switch self {
        case .time, .discovered: true
        case .coverage, .visits: false
        }
    }

    /// The default positions of the two thumbs, as stop labels.
    /// - Time: visited at most 1 d ago → full, at most 1 wk ago → dense, older → partial.
    /// - Coverage: a score of at least 0.70 → full, at least 0.50 → dense, less → partial.
    /// - Visits: at least 5 visits → full, at least 2 visits → dense, fewer → partial.
    /// - Discovered: first visited at most 1 wk ago → full, at most 1 mo ago → dense, older → partial.
    fileprivate var defaultThumbStopLabels: (lower: String, upper: String) {
        switch self {
        case .time:       ("1 d", "1 wk")
        case .coverage:   ("0.50", "0.70")
        case .visits:     ("2", "5")
        case .discovered: ("1 wk", "1 mo")
        }
    }

    /// The UserDefaults keys of the two thumb positions.
    fileprivate var thumbStopUserDefaultsKeys: (lower: String, upper: String) {
        switch self {
        case .time:       ("filter.time.veryRecentAge", "filter.time.recentAge")
        case .coverage:   ("filter.coverage.dense", "filter.coverage.full")
        case .visits:     ("filter.visits.dense", "filter.visits.full")
        case .discovered: ("filter.discovered.newlyAge", "filter.discovered.recentlyAge")
        }
    }

    fileprivate var defaultThumbStopIndices: ThumbStopIndices {
        let defaultLabels = defaultThumbStopLabels
        return ThumbStopIndices(lower: stops.index(ofLabel: defaultLabels.lower) ?? 0,
                                upper: stops.index(ofLabel: defaultLabels.upper) ?? stops.count - 1)
    }
}

/// One selectable value on a filter slider.
struct FilterStop {
    let value: Double
    let label: String

    /// Ages in seconds: fine steps for recent ages, coarse steps for old ages.
    fileprivate static let ageStops: [FilterStop] = {
        let hour: Double = 3600
        let day = 24 * hour
        return [
            FilterStop(value: 1 * hour,  label: "1 h"),
            FilterStop(value: 2 * hour,  label: "2 h"),
            FilterStop(value: 3 * hour,  label: "3 h"),
            FilterStop(value: 6 * hour,  label: "6 h"),
            FilterStop(value: 12 * hour, label: "12 h"),
            FilterStop(value: 1 * day,   label: "1 d"),
            FilterStop(value: 2 * day,   label: "2 d"),
            FilterStop(value: 3 * day,   label: "3 d"),
            FilterStop(value: 5 * day,   label: "5 d"),
            FilterStop(value: 7 * day,   label: "1 wk"),
            FilterStop(value: 14 * day,  label: "2 wk"),
            FilterStop(value: 21 * day,  label: "3 wk"),
            FilterStop(value: 30 * day,  label: "1 mo"),
            FilterStop(value: 61 * day,  label: "2 mo"),
            FilterStop(value: 91 * day,  label: "3 mo"),
            FilterStop(value: 182 * day, label: "6 mo"),
            FilterStop(value: 365 * day, label: "1 yr"),
        ]
    }()

    /// Exploration scores: fine steps from 0.5 (one route through the cell) to 0.8, where most cells are.
    fileprivate static let coverageStops: [FilterStop] = [0.10, 0.20, 0.30, 0.40, 0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.90, 1.00]
        .map { FilterStop(value: $0, label: String(format: "%.2f", $0)) }

    /// Visit counts: fine steps for few visits, coarse steps for many.
    fileprivate static let visitCountStops: [FilterStop] = [1, 2, 3, 4, 5, 7, 10, 15, 20, 30, 50, 100]
        .map { FilterStop(value: $0, label: "\(Int($0))") }
}

private extension Array where Element == FilterStop {
    func index(ofLabel label: String?) -> Int? {
        firstIndex { $0.label == label }
    }
}

/// The positions of the two thumbs of a filter slider, as indices into the stops of the mode.
/// The slider keeps `lower` below `upper`.
struct ThumbStopIndices: Equatable {
    var lower: Int
    var upper: Int
}

/// The filter settings: the active mode, and the positions of the two thumbs of each mode.
/// The thumbs are the borders between partial, dense and full (see `FilterMode.lowerValueIsDenser`).
///
/// All settings are stored in UserDefaults. A thumb position is stored as the label of its stop,
/// not as the index, so a stored setting stays correct when a stop list changes; an unknown
/// label falls back to the default.
@Observable
final class FilterState {
    static let shared = FilterState()

    var mode = FilterMode(rawValue: UserDefaults.standard.string(forKey: "filter.mode") ?? "") ?? .time {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "filter.mode") }
    }

    /// The thumb positions of all modes. It always has an entry for each mode.
    /// The map reloads when it changes.
    private(set) var thumbStopIndicesByMode: [FilterMode: ThumbStopIndices] = Dictionary(
        uniqueKeysWithValues: FilterMode.allCases.map { mode in (mode, FilterState.storedThumbStopIndices(of: mode)) }
    ) {
        didSet {
            for mode in FilterMode.allCases where thumbStopIndicesByMode[mode] != oldValue[mode] {
                Self.storeThumbStopIndices(thumbStopIndices(of: mode), of: mode)
            }
        }
    }

    /// The thumb positions of the active mode, for the slider in the filter panel.
    var activeThumbStopIndices: ThumbStopIndices {
        get { thumbStopIndices(of: mode) }
        set { thumbStopIndicesByMode[mode] = newValue }
    }

    private init() {}

    func thumbStopIndices(of mode: FilterMode) -> ThumbStopIndices {
        thumbStopIndicesByMode[mode] ?? mode.defaultThumbStopIndices
    }

    /// Sets the two thumbs of the active mode back to their defaults. The other modes keep their positions.
    func resetActiveModeToDefaults() {
        thumbStopIndicesByMode[mode] = mode.defaultThumbStopIndices
    }

    // MARK: - Storage

    /// Reads the stored stop labels of the mode; a label that is not stored, or that is no longer
    /// in the stop list, falls back to the default.
    private static func storedThumbStopIndices(of mode: FilterMode) -> ThumbStopIndices {
        let userDefaultsKeys = mode.thumbStopUserDefaultsKeys
        let defaultIndices = mode.defaultThumbStopIndices
        return ThumbStopIndices(
            lower: mode.stops.index(ofLabel: UserDefaults.standard.string(forKey: userDefaultsKeys.lower)) ?? defaultIndices.lower,
            upper: mode.stops.index(ofLabel: UserDefaults.standard.string(forKey: userDefaultsKeys.upper)) ?? defaultIndices.upper
        )
    }

    private static func storeThumbStopIndices(_ thumbStopIndices: ThumbStopIndices, of mode: FilterMode) {
        let userDefaultsKeys = mode.thumbStopUserDefaultsKeys
        UserDefaults.standard.set(mode.stops[thumbStopIndices.lower].label, forKey: userDefaultsKeys.lower)
        UserDefaults.standard.set(mode.stops[thumbStopIndices.upper].label, forKey: userDefaultsKeys.upper)
    }
}
