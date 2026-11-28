import SwiftUI
import MapKit

struct HexagonHighlightView: View {
    let mapView: MKMapView

    private var selectedCellState: SelectedCellState { SelectedCellState.shared }

    var body: some View {
        // The screen points come from the map view, which SwiftUI does not observe.
        // This read makes SwiftUI draw the view again at each map move. Without a selection
        // there is nothing to draw, so the view does not read it and does not redraw.
        let _ = selectedCellState.tappedCoordinate != nil ? selectedCellState.mapViewportVersion : 0
        let cellBoundaryScreenPoints = selectedCellState.selectedCellBoundary.map { boundaryCoordinate in
            mapView.convert(boundaryCoordinate, toPointTo: mapView)
        }

        ZStack {
            // Crosshair centered on the tapped coordinate.
            if let tappedCoordinate = selectedCellState.tappedCoordinate {
                let tappedScreenPoint = mapView.convert(tappedCoordinate, toPointTo: mapView)
                GeometryReader { highlightGeometry in
                    Path { crosshairPath in
                        // Horizontal line.
                        crosshairPath.move(to: CGPoint(x: 0, y: tappedScreenPoint.y))
                        crosshairPath.addLine(to: CGPoint(x: highlightGeometry.size.width, y: tappedScreenPoint.y))
                        // Vertical line.
                        crosshairPath.move(to: CGPoint(x: tappedScreenPoint.x, y: 0))
                        crosshairPath.addLine(to: CGPoint(x: tappedScreenPoint.x, y: highlightGeometry.size.height))
                    }
                    .stroke(Color.yellow.opacity(0.6), lineWidth: 2)
                }
            }

            if cellBoundaryScreenPoints.count >= 3 {
                // Stroke with stacked shadows for the glow effect.
                HexPolygon(points: cellBoundaryScreenPoints)
                    .stroke(Color.yellow.opacity(0.95), lineWidth: 2.5)
                    .shadow(color: .yellow, radius: 6)
                    .shadow(color: .yellow, radius: 12)
                    .shadow(color: .yellow.opacity(0.5), radius: 20)
            }
        }
        .allowsHitTesting(false)
    }
}

struct HexPolygon: Shape {
    var points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var polygonPath = Path()
        guard let firstPoint = points.first else { return polygonPath }
        polygonPath.move(to: firstPoint)
        for nextPoint in points.dropFirst() { polygonPath.addLine(to: nextPoint) }
        polygonPath.closeSubpath()
        return polygonPath
    }
}
