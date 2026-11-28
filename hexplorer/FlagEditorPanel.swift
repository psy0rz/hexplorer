import SwiftUI
import MapKit

struct FlagEditorPanel: View {
    /// The flag to edit. A new flag has the coordinate of the tapped cell and the default values.
    let flag: MapFlag
    /// True when the flag is not stored yet: saving adds it, and there is no delete button.
    let isNewFlag: Bool
    var onSave: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @State private var label: String
    @State private var color: FlagColor
    @State private var priority: FlagPriority
    @State private var showDeleteConfirmation = false
    /// The text of the alert after a failed save or delete, or nil when no alert shows.
    /// The panel stays open after a failure, so the edits are not lost.
    @State private var saveFailureText: String?

    init(flag: MapFlag,
         isNewFlag: Bool,
         onSave: (() -> Void)? = nil,
         onCancel: (() -> Void)? = nil,
         onDelete: (() -> Void)? = nil) {
        self.flag      = flag
        self.isNewFlag = isNewFlag
        self.onSave    = onSave
        self.onCancel  = onCancel
        self.onDelete  = onDelete
        _label    = State(initialValue: flag.label)
        _color    = State(initialValue: flag.color)
        _priority = State(initialValue: flag.priority)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            Divider()
            fieldsSection
            Divider()
            footerRow
        }
        .padding(16)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
        .onTapGesture {}   // prevent tap-through dismissing the underlying cell selection
        .alert(
            "Flag Not Saved",
            isPresented: Binding(
                get: { saveFailureText != nil },
                set: { isPresented in if !isPresented { saveFailureText = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveFailureText ?? "")
        }
    }

    @ViewBuilder
    private var headerRow: some View {
        HStack {
            // Same icon as the map marker; "mappin" matches the marker's default glyph.
            // The icon sits in a circle of the selected colour, like the marker balloon.
            Label {
                Text(isNewFlag ? "New Flag" : "Edit Flag")
            } icon: {
                Image(systemName: priority.symbolName ?? "mappin")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color(color.uiColor), in: Circle())
            }
            .font(.headline)
            Spacer()
            Button { onCancel?() } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.primary)
                    .font(.title3)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var fieldsSection: some View {
        TextField("Label (optional)", text: $label)
            .textFieldStyle(.roundedBorder)
            .font(.subheadline)
            .onTapGesture {}

        // Color swatches
        HStack(spacing: 10) {
            ForEach(FlagColor.allCases) { swatchColor in
                Circle()
                    .fill(Color(swatchColor.uiColor))
                    .frame(width: 26, height: 26)
                    .overlay(Circle().strokeBorder(Color.primary, lineWidth: color == swatchColor ? 2.5 : 0))
                    .onTapGesture { color = swatchColor }
            }
            Spacer()
        }

        // Priority
        Picker("Priority", selection: $priority) {
            ForEach(FlagPriority.allCases) { flagPriority in
                Text(flagPriority.label).tag(flagPriority)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        Text(priority.behaviourDescription)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var footerRow: some View {
        HStack {
            Spacer()

            if !isNewFlag {
                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash").font(.body).padding(8)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .confirmationDialog(
                    "Delete this flag?",
                    isPresented: $showDeleteConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) {
                        do {
                            try FlagStore.shared.removeFlag(id: flag.id)
                            onDelete?()
                        } catch {
                            print("Failed to delete a flag: \(error)")
                            saveFailureText = "The flag was not deleted: \(error.localizedDescription)"
                        }
                    }
                }
            }


            Button {
                saveFlag()
            } label: {
                Label(isNewFlag ? "Add Flag" : "Save",
                      systemImage: isNewFlag ? "flag.badge.plus" : "checkmark")
                    .font(.body)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func saveFlag() {
        var editedFlag = flag
        editedFlag.label    = label
        editedFlag.color    = color
        editedFlag.priority = priority
        do {
            if isNewFlag {
                try FlagStore.shared.addFlag(editedFlag)
            } else {
                try FlagStore.shared.updateFlag(editedFlag)
            }
            onSave?()
        } catch {
            print("Failed to save a flag: \(error)")
            saveFailureText = "The flag was not saved: \(error.localizedDescription)"
        }
    }
}
