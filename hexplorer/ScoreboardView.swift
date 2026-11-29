import SwiftUI

/// A scoreboard: the number of all visited cells and, while tracking,
/// the new cells and the duration of this session.
struct ScoreboardView: View {
    /// The number of all visited res-13 cells.
    let totalLeafCellCount: Int

    private var tracker = LocationTracker.shared

    init(totalLeafCellCount: Int) {
        self.totalLeafCellCount = totalLeafCellCount
    }

    var body: some View {
        HStack(spacing: 14) {
            scoreboardColumn(title: "Total") {
                Text(totalLeafCellCount, format: .number)
                    .contentTransition(.numericText(value: Double(totalLeafCellCount)))
            }
            if tracker.isTracking {
                Divider()
                    .frame(height: 30)
                scoreboardColumn(title: "Session", showsRecordingDot: true) {
                    Text("+\(tracker.sessionNewCellCount)")
                        .foregroundStyle(.green)
                        .contentTransition(.numericText(value: Double(tracker.sessionNewCellCount)))
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
                if let trackingStartDate = tracker.trackingStartDate {
                    Divider()
                        .frame(height: 30)
                    // The system updates the timer text by itself.
                    scoreboardColumn(title: "Time") {
                        Text(timerInterval: trackingStartDate...Date.distantFuture, countsDown: false)
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .animation(.default, value: totalLeafCellCount)
        .animation(.default, value: tracker.sessionNewCellCount)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: tracker.isTracking)
        .accessibilityElement(children: .combine)
    }

    /// One column of the scoreboard: a small title above a large number.
    private func scoreboardColumn(
        title: String,
        showsRecordingDot: Bool = false,
        @ViewBuilder value: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if showsRecordingDot {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 6))
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                }
                Text(title)
            }
            .font(.caption2.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            value()
                .font(.title3.weight(.bold).monospacedDigit())
        }
    }
}
