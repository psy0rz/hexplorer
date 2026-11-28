import SwiftUI

/// The bottom panel where the user selects the map style and the labels.
struct MapLayersPanel: View {
    @Bindable var settings: MapLayerSettings
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Map", systemImage: "square.2.layers.3d")
                    .font(.headline)
                Spacer()
                PanelCloseButton(onClose: onClose)
            }
            Divider()
            Picker("Map Style", selection: $settings.mapStyle) {
                ForEach(MapStyle.allCases) { mapStyle in
                    Text(mapStyle.rawValue).tag(mapStyle)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Labels", isOn: $settings.showsSatelliteLabels)
                .disabled(settings.mapStyle == .standard)
            Toggle("Points of Interest", isOn: $settings.showsPointsOfInterest)
                .disabled(!settings.canShowPointsOfInterest)
        }
        .bottomPanelStyle()
    }
}
