import SwiftUI

struct FilterOptionsPanel: View {
    @Bindable var filter: FilterState
    var onClose: (() -> Void)? = nil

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
                Button { onClose?() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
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
        .padding(16)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    /// The slider of the active mode. The two thumbs are the borders between partial, dense and full.
    /// For ages a lower value is denser, so the segments run full → partial; for amounts
    /// a higher value is denser, so they run partial → full.
    private var modeControls: some View {
        let colors = OverlayColors.shared
        let partialSegmentColor = Color.secondary.opacity(0.3)
        let stops = filter.mode.stops
        let lowerValueIsDenser = filter.mode.lowerValueIsDenser
        return TwoThumbStopSlider(
            lowerStopIndex: $filter.activeThumbStopIndices.lower,
            upperStopIndex: $filter.activeThumbStopIndices.upper,
            stopCount: stops.count,
            stopLabel: { stops[$0].label },
            lowerSegmentColor: lowerValueIsDenser ? colors.full : partialSegmentColor,
            middleSegmentColor: colors.dense,
            upperSegmentColor: lowerValueIsDenser ? partialSegmentColor : colors.full
        )
    }
}
