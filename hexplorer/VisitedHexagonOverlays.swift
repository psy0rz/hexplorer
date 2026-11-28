import SwiftUI
import MapKit
import SwiftyH3

/// Target hexagon edge length in screen points.
private let targetEdgePixels: Double = 15

/// Precomputed average edge lengths in meters for each H3 resolution (0–15).
private let h3EdgeLengthMeters: [Double] = (0...15).map { resolutionNumber in
    H3Cell.Resolution(rawValue: Int32(resolutionNumber))!.averageHexagonEdgeLength.value
}

extension MKMapView {
    /// The H3 resolution whose average edge length on the screen is closest to `targetEdgePixels`,
    /// at the current zoom and at the latitude of the map center. Up to `CellStore.maxResolution`.
    /// `nil` before the map view has a size.
    var h3ZoomResolution: H3Cell.Resolution? {
        guard bounds.width > 0, visibleMapRect.width > 0 else { return nil }
        let zoomScale = Double(bounds.width) / visibleMapRect.width
        let pixelsPerMeter = MKMapPointsPerMeterAtLatitude(centerCoordinate.latitude) * zoomScale

        let nearestResolution = (0...CellStore.maxResolution).min { firstResolution, secondResolution in
            abs(h3EdgeLengthMeters[firstResolution] * pixelsPerMeter - targetEdgePixels)
                < abs(h3EdgeLengthMeters[secondResolution] * pixelsPerMeter - targetEdgePixels)
        }
        return nearestResolution.flatMap { H3Cell.Resolution(rawValue: Int32($0)) }
    }
}

// MARK: - Overlays

/// Shows the visited cells as native MapKit overlays: one overlay for each density, with its
/// own fill and stroke, on top of one dark halo overlay for all cells. The halo keeps the
/// light outlines visible on light map backgrounds. MapKit draws the overlays and moves them
/// with the map; this class only replaces the overlays whose cells changed.
final class VisitedHexagonOverlays {
    static let shared = VisitedHexagonOverlays()

    /// The overlay layers. The order of the cases is the drawing order on the map,
    /// from bottom to top; `insert(_:for:replacing:on:)` depends on it.
    ///
    /// Each visited cell is in two layers: the halo layer, and the layer of its density.
    /// `densityLayer(for:resolution:)` gives the density from the active filter mode.
    /// Two adjacent cells share an edge. When they have different densities, both layers
    /// draw that edge, and the line of the higher (denser) layer is on top.
    private enum OverlayLayer: CaseIterable {
        /// All visited cells, as a wide dark line below all other layers. It shows as a thin
        /// dark edge on each side of the light outlines, so they stay visible on light backgrounds.
        case halo
        /// The cells that are visited a little: outline only.
        case partial
        /// The cells that are visited more: fill and outline.
        case dense
        /// The cells that are visited the most: the strongest fill and outline, on top of everything.
        case full
    }

    /// The overlay of one layer that is on the map now, and the cells it shows.
    /// A reload compares the cells, and replaces the overlay only if they changed.
    private struct LayerContent {
        let overlay: MKMultiPolygon
        let cellIDs: Set<UInt64>
    }

    // The cells are loaded for an area larger than the viewport, so that a pan
    // does not query H3 and the database again.
    private var loadedMapRect = MKMapRect.null
    private var loadedResolution: H3Cell.Resolution?

    private var contentByLayer: [OverlayLayer: LayerContent] = [:]

    private init() {}

    /// Loads the cells and updates the overlays if the viewport left the loaded area
    /// or the resolution changed. Otherwise it does nothing.
    func mapViewportDidChange(_ mapView: MKMapView) {
        guard let resolution = mapView.h3ZoomResolution else { return }
        let visibleMapRect = mapView.visibleMapRect
        if resolution != loadedResolution || !loadedMapRect.contains(visibleMapRect) {
            loadHexagons(around: visibleMapRect, resolution: resolution, on: mapView)
        }
    }

    /// Discards the loaded cells and loads them again, for example after new visits or a filter change.
    func reloadHexagons(on mapView: MKMapView) {
        loadedResolution = nil
        mapViewportDidChange(mapView)
    }

    /// Returns the renderer for one of the overlays of this class, or `nil` for other overlays.
    func renderer(for overlay: any MKOverlay) -> MKOverlayRenderer? {
        guard let multiPolygon = overlay as? MKMultiPolygon,
              let layer = OverlayLayer.allCases.first(where: { contentByLayer[$0]?.overlay === multiPolygon })
        else { return nil }

        let colors = OverlayColors.shared
        let renderer = MKMultiPolygonRenderer(multiPolygon: multiPolygon)
        switch layer {
        case .halo:
            renderer.strokeColor = UIColor(colors.halo)
            renderer.lineWidth = colors.haloWidth
        case .partial:
            renderer.strokeColor = UIColor(colors.partial)
            renderer.lineWidth = colors.partialWidth
        case .dense:
            renderer.fillColor = UIColor(colors.denseFill)
            renderer.strokeColor = UIColor(colors.dense)
            renderer.lineWidth = colors.denseWidth
        case .full:
            renderer.fillColor = UIColor(colors.fullFill)
            renderer.strokeColor = UIColor(colors.full)
            renderer.lineWidth = colors.fullWidth
        }
        return renderer
    }

    // MARK: - Private

    /// Loads the visited cells near the viewport and puts them on the map, in these steps:
    /// 1. Find all H3 cells of the resolution in the viewport plus padding.
    /// 2. Get the cells of those that are visited from the database.
    /// 3. Give each visited cell a density, and put its polygon into the halo layer and
    ///    into the layer of its density (see `OverlayLayer`).
    /// 4. Replace the overlays of the layers whose cells changed.
    private func loadHexagons(around visibleMapRect: MKMapRect, resolution: H3Cell.Resolution, on mapView: MKMapView) {
        let loadStartTime = ContinuousClock.now

        // Load half a viewport extra on each side.
        let paddedMapRect = visibleMapRect
            .insetBy(dx: -visibleMapRect.width / 2, dy: -visibleMapRect.height / 2)
            .intersection(.world)

        let candidateCells = Self.hexagons(in: MKCoordinateRegion(paddedMapRect), resolution: resolution)
        let visitedByID = CellStore.shared.visitedCells(among: Set(candidateCells.map { $0.id }))

        // The polygons go to MapKit; the cell IDs let `updateOverlays` find the changed layers.
        var polygonsByLayer: [OverlayLayer: [MKPolygon]] = [:]
        var cellIDsByLayer: [OverlayLayer: Set<UInt64>] = [:]
        for cell in candidateCells {
            guard let visitedCell = visitedByID[cell.id],
                  let boundary = try? cell.boundary.map({ MKMapPoint($0.coordinates) }),
                  !boundary.isEmpty else { continue }

            let polygon = MKPolygon(points: boundary, count: boundary.count)
            // The same polygon goes into the halo layer and into its density layer.
            for layer in [OverlayLayer.halo, Self.densityLayer(for: visitedCell, resolution: resolution)] {
                polygonsByLayer[layer, default: []].append(polygon)
                cellIDsByLayer[layer, default: []].insert(cell.id)
            }
        }

        let changedLayers = updateOverlays(polygonsByLayer: polygonsByLayer, cellIDsByLayer: cellIDsByLayer, on: mapView)
        loadedMapRect = paddedMapRect
        loadedResolution = resolution

        let cellCounts = OverlayLayer.allCases.map { "\($0)=\(cellIDsByLayer[$0]?.count ?? 0)" }.joined(separator: ", ")
        print("loadHexagons: res=\(resolution.rawValue), candidates=\(candidateCells.count), \(cellCounts), changed=[\(changedLayers.map { "\($0)" }.joined(separator: ", "))], took \(loadStartTime.duration(to: .now))")
    }

    /// Replaces only the layers whose cells changed, and returns them. A new overlay goes directly
    /// above the overlay it replaces, so the drawing order stays the same, and the old overlay
    /// is removed after that, so the map does not flicker.
    private func updateOverlays(
        polygonsByLayer: [OverlayLayer: [MKPolygon]],
        cellIDsByLayer: [OverlayLayer: Set<UInt64>],
        on mapView: MKMapView
    ) -> [OverlayLayer] {
        var changedLayers: [OverlayLayer] = []

        for layer in OverlayLayer.allCases {
            let newCellIDs = cellIDsByLayer[layer] ?? []
            let oldContent = contentByLayer[layer]
            guard newCellIDs != (oldContent?.cellIDs ?? []) else { continue }
            changedLayers.append(layer)

            if let polygons = polygonsByLayer[layer], !polygons.isEmpty {
                let newOverlay = MKMultiPolygon(polygons)
                // Set the content first: MapKit asks for the renderer while the overlay is inserted.
                contentByLayer[layer] = LayerContent(overlay: newOverlay, cellIDs: newCellIDs)
                insert(newOverlay, for: layer, replacing: oldContent?.overlay, on: mapView)
            } else {
                contentByLayer[layer] = nil
            }
            if let oldOverlay = oldContent?.overlay {
                mapView.removeOverlay(oldOverlay)
            }
        }
        return changedLayers
    }

    /// Inserts the overlay at the position of its layer: above the overlay it replaces, else above
    /// the nearest lower layer, else below the nearest higher layer.
    private func insert(_ overlay: MKMultiPolygon, for layer: OverlayLayer, replacing oldOverlay: MKMultiPolygon?, on mapView: MKMapView) {
        if let oldOverlay {
            mapView.insertOverlay(overlay, above: oldOverlay)
            return
        }

        let layers = OverlayLayer.allCases
        guard let layerIndex = layers.firstIndex(of: layer) else { return }

        if let lowerOverlay = layers[..<layerIndex].reversed().lazy.compactMap({ self.contentByLayer[$0]?.overlay }).first {
            mapView.insertOverlay(overlay, above: lowerOverlay)
        } else if let higherOverlay = layers[(layerIndex + 1)...].lazy.compactMap({ self.contentByLayer[$0]?.overlay }).first {
            mapView.insertOverlay(overlay, below: higherOverlay)
        } else {
            mapView.addOverlay(overlay, level: .aboveLabels)
        }
    }

    /// Returns the density layer of a visited cell (`partial`, `dense` or `full`, never `halo`),
    /// from the filter mode and the slider positions in `FilterState`.
    private static func densityLayer(for visitedCell: VisitedCell, resolution: H3Cell.Resolution) -> OverlayLayer {
        let filter = FilterState.shared
        switch filter.mode {
        case .time:
            return densityLayer(
                forAge: Date().timeIntervalSince(visitedCell.lastVisitedAt),
                fullMaxAge: FilterState.ageStops[filter.veryRecentAgeStopIndex].value,
                denseMaxAge: FilterState.ageStops[filter.recentAgeStopIndex].value
            )
        case .discovered:
            return densityLayer(
                forAge: Date().timeIntervalSince(visitedCell.firstVisitedAt),
                fullMaxAge: FilterState.ageStops[filter.newlyDiscoveredAgeStopIndex].value,
                denseMaxAge: FilterState.ageStops[filter.recentlyDiscoveredAgeStopIndex].value
            )
        case .coverage:
            return densityLayer(
                forAmount: explorationScore(visitedLeaves: visitedCell.visitedLeaves, resolution: resolution),
                denseMinimum: FilterState.coverageStops[filter.denseCoverageStopIndex].value,
                fullMinimum: FilterState.coverageStops[filter.fullCoverageStopIndex].value
            )
        case .visits:
            return densityLayer(
                forAmount: Double(visitedCell.visitCount),
                denseMinimum: FilterState.visitCountStops[filter.denseVisitCountStopIndex].value,
                fullMinimum: FilterState.visitCountStops[filter.fullVisitCountStopIndex].value
            )
        }
    }

    /// For ages: younger is denser.
    private static func densityLayer(forAge age: TimeInterval, fullMaxAge: TimeInterval, denseMaxAge: TimeInterval) -> OverlayLayer {
        if age <= fullMaxAge { return .full }
        if age <= denseMaxAge { return .dense }
        return .partial
    }

    /// For amounts such as the exploration score or the visit count: more is denser.
    private static func densityLayer(forAmount amount: Double, denseMinimum: Double, fullMinimum: Double) -> OverlayLayer {
        if amount >= fullMinimum { return .full }
        if amount >= denseMinimum { return .dense }
        return .partial
    }

    /// The exploration score of a cell, from 0 to 1: `log(visitedLeaves) / log(leafCount)`, where
    /// leafCount is the number of leaf cells in the cell (7 per resolution step).
    ///
    /// A route is a line and full coverage is a surface. One straight walk through a cell visits
    /// about √leafCount leaves, so it scores 0.5 at every resolution; a network of routes scores
    /// about 0.75, and a fully visited cell 1. A single visited point scores 0, and a visited
    /// leaf cell scores 1.
    static func explorationScore(visitedLeaves: Int, resolution: H3Cell.Resolution) -> Double {
        let resolutionStepsToLeaves = CellStore.maxResolution - Int(resolution.rawValue)
        guard resolutionStepsToLeaves > 0 else { return 1 }
        guard visitedLeaves > 1 else { return 0 }
        let logLeafCount = Double(resolutionStepsToLeaves) * log(7.0)
        return min(log(Double(visitedLeaves)) / logLeafCount, 1)
    }

    /// Returns H3 cells within the region at the given resolution.
    private static func hexagons(in region: MKCoordinateRegion, resolution: H3Cell.Resolution) -> [H3Cell] {
        let northLatitude = region.center.latitude + region.span.latitudeDelta / 2
        let southLatitude = region.center.latitude - region.span.latitudeDelta / 2
        let westLongitude = region.center.longitude - region.span.longitudeDelta / 2
        let eastLongitude = region.center.longitude + region.span.longitudeDelta / 2

        let regionPolygon = H3Polygon([
            H3LatLng(latitudeDegs: northLatitude, longitudeDegs: westLongitude),
            H3LatLng(latitudeDegs: northLatitude, longitudeDegs: eastLongitude),
            H3LatLng(latitudeDegs: southLatitude, longitudeDegs: eastLongitude),
            H3LatLng(latitudeDegs: southLatitude, longitudeDegs: westLongitude),
        ])

        do {
            return try regionPolygon.cells(at: resolution)
        } catch {
            print("Error getting cells: \(error)")
            return []
        }
    }
}
