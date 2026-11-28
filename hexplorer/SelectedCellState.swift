import Foundation
import MapKit
import SwiftyH3

/// Holds the currently selected (tapped) hexagon cell and its geographic boundary.
@Observable
final class SelectedCellState {
    static let shared = SelectedCellState()

    /// The H3 cell index that is currently highlighted, or nil.
    var selectedCellIndex: UInt64? = nil

    /// The stored visit data of the selected cell, or nil when the cell is not visited.
    var selectedVisitedCell: VisitedCell? = nil

    /// The H3 resolution of the selected cell. Each new tap sets it to the resolution of the zoom;
    /// the stepper in the cell panel changes it.
    var selectedCellResolution = 12

    /// The resolution derived from the current map zoom scale. Updated as the map scrolls/zooms.
    var currentZoomResolution: Int = 12

    /// Increments at each change of the visible map region. The highlight reads it,
    /// so it draws the selected cell again at its new screen position.
    var mapViewportVersion = 0

    /// The coordinate that was tapped, used to re-resolve the cell when resolution changes.
    var tappedCoordinate: CLLocationCoordinate2D? = nil

    /// The geographic boundary of the selected cell (in coordinate space).
    var selectedCellBoundary: [CLLocationCoordinate2D] = []

    private init() {}

    /// Selects the cell at the coordinate, at the resolution of the current zoom.
    /// When that cell is already selected, it clears the selection.
    func toggleSelection(at coordinate: CLLocationCoordinate2D) {
        guard let resolution = H3Cell.Resolution(rawValue: Int32(currentZoomResolution)) else { return }
        let latLng = H3LatLng(latitudeDegs: coordinate.latitude, longitudeDegs: coordinate.longitude)
        guard let tappedCell = try? latLng.cell(at: resolution) else { return }

        if selectedCellIndex == tappedCell.id {
            clear()
        } else {
            let tappedVisitedCell = CellStore.shared.visitedCells(among: [tappedCell.id])[tappedCell.id]
            select(cell: tappedCell, visitedCell: tappedVisitedCell, coordinate: coordinate)
        }
    }

    func select(cell: H3Cell, visitedCell: VisitedCell?, coordinate: CLLocationCoordinate2D) {
        tappedCoordinate = coordinate
        // Snap the display resolution to the current zoom level on each new tap.
        selectedCellResolution = currentZoomResolution
        applyCell(cell, visitedCell: visitedCell)
    }

    /// Re-resolves the tapped coordinate at a new resolution and updates state.
    func reselect(at resolution: Int) {
        guard let tappedCoordinate else { return }
        guard let cellResolution = H3Cell.Resolution(rawValue: Int32(resolution)) else { return }
        let latLng = H3LatLng(latitudeDegs: tappedCoordinate.latitude, longitudeDegs: tappedCoordinate.longitude)
        guard let cell = try? latLng.cell(at: cellResolution) else { return }
        let reselectedVisitedCell = CellStore.shared.visitedCells(among: [cell.id])[cell.id]
        selectedCellResolution = resolution
        applyCell(cell, visitedCell: reselectedVisitedCell)
    }

    /// Reads the stored visit data of the selected cell again, for example after new visits.
    func reloadSelectedVisitedCell() {
        guard let selectedCellIndex else { return }
        selectedVisitedCell = CellStore.shared.visitedCells(among: [selectedCellIndex])[selectedCellIndex]
    }

    func clear() {
        selectedCellIndex = nil
        selectedVisitedCell = nil
        selectedCellBoundary = []
        tappedCoordinate = nil
    }

    private func applyCell(_ cell: H3Cell, visitedCell: VisitedCell?) {
        selectedCellIndex = cell.id
        selectedVisitedCell = visitedCell
        selectedCellBoundary = (try? cell.boundary.map { $0.coordinates }) ?? []
    }
}

extension H3LatLng {
    var coordinates: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitudeDegs, longitude: longitudeDegs)
    }
}
