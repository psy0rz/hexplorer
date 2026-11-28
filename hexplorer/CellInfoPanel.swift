import SwiftUI
import SwiftyH3

struct CellInfoPanel: View {
    let selectedCellState: SelectedCellState
    var onDelete: (() -> Void)? = nil
    var onAddFlag: (() -> Void)? = nil

    @State private var showDeleteConfirmation = false
    /// The text of the alert after a failed delete, or nil when no alert shows.
    @State private var deleteFailureText: String?

    /// The stored visit data of the selected cell, or nil when the cell is not visited.
    private var visitedCell: VisitedCell? { selectedCellState.selectedVisitedCell }
    private var resolution: Int { selectedCellState.selectedCellResolution }

    /// The average edge length of a cell at the selected resolution, from H3.
    private var edgeLength: String {
        guard let cellResolution = H3Cell.Resolution(rawValue: Int32(resolution)) else { return "—" }
        let edgeLengthMeters = cellResolution.averageHexagonEdgeLength.value
        if edgeLengthMeters >= 1000 { return String(format: "~%.1f km", edgeLengthMeters / 1000) }
        return String(format: "~%.0f m", edgeLengthMeters)
    }

    /// The part of the leaf cells in the selected cell that is visited, from 0 to 1.
    private var leafFraction: Double {
        guard let visitedCell else { return 0 }
        let resolutionStepsToLeaves = CellStore.maxResolution - resolution
        if resolutionStepsToLeaves <= 0 { return 1.0 }
        guard visitedCell.visitedLeaves > 0 else { return 0 }
        let leafCount = pow(7.0, Double(resolutionStepsToLeaves))
        return min(Double(visitedCell.visitedLeaves) / leafCount, 1.0)
    }

    /// The score that the coverage filter uses (see `VisitedHexagonOverlays.explorationScore`).
    private var explorationScore: Double {
        guard let visitedCell, let cellResolution = H3Cell.Resolution(rawValue: Int32(resolution)) else { return 0 }
        return VisitedHexagonOverlays.explorationScore(visitedLeaves: visitedCell.visitedLeaves, resolution: cellResolution)
    }

    private var coverageText: String {
        guard let visitedCell else { return "Not yet visited" }
        let isLeaf = resolution >= CellStore.maxResolution
        let visitedLeafCount = isLeaf ? 1 : visitedCell.visitedLeaves
        return "\(visitedLeafCount) \(visitedLeafCount == 1 ? "cell" : "cells") · \(Int(leafFraction * 100))% · score \(String(format: "%.2f", explorationScore))"
    }

    private var cellIDHex: String {
        guard let selectedCellIndex = selectedCellState.selectedCellIndex else { return "" }
        return String(selectedCellIndex, radix: 16, uppercase: true)
    }

    /// The center of the selected cell, packaged for the share sheet.
    private var sharedCellLocation: SharedCellLocation? {
        guard let selectedCellIndex = selectedCellState.selectedCellIndex,
              let cellCenter = try? H3Cell(selectedCellIndex).center else { return nil }
        return SharedCellLocation(
            name: "Hexplorer cell \(cellIDHex)",
            latitude: cellCenter.latitudeDegs,
            longitude: cellCenter.longitudeDegs
        )
    }

    private var resolutionBinding: Binding<Int> {
        Binding(
            get: { resolution },
            set: { steppedResolution in
                let clampedResolution = min(max(steppedResolution, 0), CellStore.maxResolution)
                if clampedResolution != selectedCellState.selectedCellResolution {
                    selectedCellState.reselect(at: clampedResolution)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            Divider()
            infoRows
            Divider()
            footerRow
        }
        .padding(16)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
        // A tap on the panel does nothing, the same as on the other panels: a tap that misses
        // a button must not close the panel. The close button closes it.
        .onTapGesture {}
        .alert(
            "Delete Failed",
            isPresented: Binding(
                get: { deleteFailureText != nil },
                set: { isPresented in if !isPresented { deleteFailureText = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteFailureText ?? "")
        }
    }

    @ViewBuilder
    private var headerRow: some View {
        HStack {
            Label("Cell", systemImage: "hexagon")
                .font(.headline)
            Text(cellIDHex)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer()
            Button { selectedCellState.clear() } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.title3)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var infoRows: some View {
        Stepper(value: resolutionBinding, in: 0...CellStore.maxResolution) {
            LabeledContent("Level", value: "\(resolution)")
        }
        LabeledContent("Size", value: edgeLength)
        LabeledContent("Discovered", value: visitedCell.map { $0.firstVisitedAt.formatted(.relative(presentation: .named)) } ?? "—")
        LabeledContent("Last visit", value: visitedCell.map { $0.lastVisitedAt.formatted(.relative(presentation: .named)) } ?? "—")
        LabeledContent("Visits", value: visitedCell.map { "\($0.visitCount)" } ?? "—")
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Coverage")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(coverageText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(visitedCell == nil ? .secondary : .primary)
                    .italic(visitedCell == nil)
            }
            GeometryReader { coverageBarGeometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: [.yellow, .orange], startPoint: .leading, endPoint: .trailing))
                        .frame(width: coverageBarGeometry.size.width * CGFloat(leafFraction))
                }
            }
            .frame(height: 8)
        }
    }

    @ViewBuilder
    private var footerRow: some View {
        HStack {
            if let sharedCellLocation {
                Button {
                    sharedCellLocation.openInAppleMaps()
                } label: {
                    Image(systemName: "map")
                        .font(.body)
                        .padding(8)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Open in Apple Maps")

                Button {
                    sharedCellLocation.openDirectionsInAppleMaps()
                } label: {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond")
                        .font(.body)
                        .padding(8)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Directions in Apple Maps")
            }

            Spacer()

            if let sharedCellLocation {
                Button {
                    sharedCellLocation.presentShareSheet()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body)
                        .padding(8)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Share location")
            }

            Button(role: .destructive) { showDeleteConfirmation = true } label: {
                Image(systemName: "trash").font(.body).padding(8)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(visitedCell == nil)
            .accessibilityLabel("Delete visits in this cell")
            .confirmationDialog(
                "Delete all visited leaves in this cell?",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    guard let selectedCellIndex = selectedCellState.selectedCellIndex else { return }
                    do {
                        try CellStore.shared.deleteLeavesInCell(h3Index: selectedCellIndex)
                    } catch {
                        print("Failed to delete the visits in a cell: \(error)")
                        deleteFailureText = "The visits in this cell were not deleted: \(error.localizedDescription)"
                    }
                    selectedCellState.reselect(at: resolution)
                    onDelete?()
                }
            }
            Button {
                onAddFlag?()
            } label: {
                Image(systemName: "flag")
                    .font(.body)
                    .padding(8)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Add flag")

        }
    }
}
