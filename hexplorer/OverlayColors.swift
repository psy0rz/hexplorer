import SwiftUI

/// The colors and line widths of the hexagon overlay. They are constants: the map renderers
/// read them only when MapKit asks for a renderer, so a change would not show on the map.
final class OverlayColors {
    static let shared = OverlayColors()

    let partial      = Color(red: 0.8, green: 0.8, blue: 0.8)
    let partialWidth = 1.0

    let dense        = Color(red: 1, green: 1, blue: 0)
    let denseWidth   = 1.0
    let denseFill    = Color(red: 1, green: 1, blue: 0).opacity(0.2)

    let full         = Color(red: 1, green: 0, blue: 1)
    let fullWidth    = 1.0
    let fullFill     = Color(red: 1, green: 0, blue: 1).opacity(0.2)

    /// Dark line below the outlines of all visited cells, so they stay visible on light backgrounds.
    /// It is wider than the outlines; the difference is split over both sides.
    let halo         = Color.black
    let haloWidth    = 2.0

    private init() {}
}
