import SwiftUI

extension View {
    /// The look of the panels at the bottom of the map: a rounded material card with a margin
    /// to the screen edges.
    func bottomPanelStyle() -> some View {
        padding(16)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
    }
}

/// The close button at the top right of a bottom panel.
struct PanelCloseButton: View {
    let onClose: () -> Void

    var body: some View {
        Button(action: onClose) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
                .font(.title3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }
}
