import SwiftUI

struct FilterOptionsPanel: View {
    @Bindable var filter: FilterState
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Display Mode", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Spacer()
                Button("Reset", systemImage: "arrow.counterclockwise") { filter.resetActiveModeToDefaults() }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset \(filter.mode.rawValue) to defaults")
                PanelCloseButton(onClose: onClose)
            }
            Divider()
            Picker("Mode", selection: $filter.mode) {
                ForEach(FilterMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Label(filter.mode.explanation, systemImage: filter.mode.systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            modeControls
        }
        .bottomPanelStyle()
    }

    /// The slider of the active mode. The two thumbs are the borders between partial, dense and full.
    /// For ages a lower value is denser, so the segments run full → partial; for amounts
    /// a higher value is denser, so they run partial → full.
    private var modeControls: some View {
        let partialSegmentColor = Color.secondary.opacity(0.3)
        let stops = filter.mode.stops
        let lowerValueIsDenser = filter.mode.lowerValueIsDenser
        return TwoThumbStopSlider(
            lowerStopIndex: $filter.activeThumbStopIndices.lower,
            upperStopIndex: $filter.activeThumbStopIndices.upper,
            stopCount: stops.count,
            stopLabel: { stops[$0].label },
            lowerSegmentColor: lowerValueIsDenser ? OverlayColors.full : partialSegmentColor,
            middleSegmentColor: OverlayColors.dense,
            upperSegmentColor: lowerValueIsDenser ? partialSegmentColor : OverlayColors.full
        )
    }
}
