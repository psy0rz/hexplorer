import SwiftUI
import MapKit
import SwiftyH3
import UniformTypeIdentifiers

private enum ActivePanel: Equatable {
    /// A new flag gets its coordinate when the panel opens, so a later change of the selected cell does not change it.
    case flagEditor(MapFlag, isNewFlag: Bool)
    case filterOptions
    case mapLayers
}

extension UTType {
    /// A `.sqlite` file. iOS has no built-in type for it, so `Info.plist` declares it as an imported type.
    static let sqliteDatabase = UTType(importedAs: "org.sqlite.sqlite3", conformingTo: .database)
}

/// The kind of file that the file importer opens.
private enum FileImportKind {
    case database
    case googleTimeline

    var allowedContentTypes: [UTType] {
        switch self {
        case .database: [.sqliteDatabase]
        case .googleTimeline: [.json]
        }
    }

    /// The title of the alert with the result of the import.
    var resultTitle: String {
        switch self {
        case .database: "Database Import"
        case .googleTimeline: "Google Timeline Import"
        }
    }
}

/// A destructive action that runs only after the user types "yes".
private struct YesConfirmedAction {
    let title: String
    let warningMessage: String
    let confirmButtonTitle: String
    let run: () -> Void
}

/// The result of an import, or the failure of a database action, shown to the user in an alert.
private struct ResultMessage {
    let title: String
    let text: String
}

struct ContentView: View {
    @State private var mapView: MKMapView?
    @State private var showImportPicker = false
    @State private var fileImportKind: FileImportKind = .database
    @State private var resultMessage: ResultMessage?
    /// True while a database import runs.
    @State private var databaseImportIsRunning = false
    @State private var showExportPicker = false
    @State private var exportDocument: DatabaseDocument?
    @State private var pendingYesConfirmedAction: YesConfirmedAction?
    @State private var yesConfirmationInput = ""
    @State private var activePanel: ActivePanel? = nil
    @State private var trackingToastIsShown = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    /// The icon frame of the round buttons at the bottom, so all three buttons have the same size.
    private static let bottomButtonIconSize: CGFloat = 22

    /// The icon color of the display mode button and the menu button. The app tint color, the same as
    /// the icons of the map controls in MapView, but white in dark mode: there the tint color is too
    /// dark on the dark glass.
    private var bottomButtonIconStyle: AnyShapeStyle {
        colorScheme == .dark ? AnyShapeStyle(.white) : AnyShapeStyle(.black)
    }

    private var tracker = LocationTracker.shared
    private var selectedCell = SelectedCellState.shared
    private var filterState = FilterState.shared
    private var mapLayerSettings = MapLayerSettings.shared
    private var googleTimelineImporter = GoogleTimelineImporter.shared

    /// True while a database import or a Google Timeline import runs. Then no other import or clear can start.
    private var importIsRunning: Bool {
        databaseImportIsRunning || googleTimelineImporter.isImporting
    }

    var body: some View {
        ZStack {
            MapView(
                onMapViewCreated: { createdMapView in
                    self.mapView = createdMapView
                    createdMapView.syncFlagAnnotations()
                },
                onMapLayersButtonTap: {
                    activePanel = activePanel == .mapLayers ? nil : .mapLayers
                },
                onFlagTap: { tappedFlag in
                    activePanel = .flagEditor(tappedFlag, isNewFlag: false)
                    // Deselect cell so only the flag panel shows.
                    selectedCell.clear()
                }
            )
            .edgesIgnoringSafeArea(.all)

            if let mapView {
                HexagonHighlightView(mapView: mapView)
                    .edgesIgnoringSafeArea(.all)
            }

            bottomButtonBar
            bottomPanel
            trackingPill
            timelineImportPill
            trackingToast
        }
        .onChange(of: selectedCell.selectedCellIndex) { _, newSelectedCellIndex in
            // A tap on a cell closes the open panel, so the cell panel shows.
            if newSelectedCellIndex != nil { activePanel = nil }
            updateRepeatedFlashing(restartsForNewSelection: true)
        }
        // Each tap changes isTracking and so restarts this task: the message stays 2 s after the last tap.
        // A restart cancels the old sleep; the guard then stops the old task before it hides the message.
        .task(id: tracker.isTracking) {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            withAnimation { trackingToastIsShown = false }
        }
        .onChange(of: tracker.flushCount) {
            // New visits can change the data of the selected cell. Its panel shows it also after a background flush.
            selectedCell.reloadSelectedVisitedCell()
            // When the app is not active, nobody sees the map. The reload on activation shows the new cells.
            guard scenePhase == .active else { return }
            if let mapView {
                VisitedHexagonOverlays.shared.reloadHexagons(on: mapView, ifLoadedAreaContainsAnyOf: tracker.lastFlushedCoordinates)
            }
            // New visits can change the trail.
            updateRepeatedFlashing()
        }
        .onChange(of: scenePhase, initial: true) { _, newScenePhase in
            let isAppActive = newScenePhase == .active
            tracker.isAppActive = isAppActive
            // The app has the location background mode, so the map would keep the GPS on for the
            // blue dot in the background. When tracking is on, LocationTracker keeps its own updates.
            mapView?.showsUserLocation = newScenePhase != .background
            // Setting isAppActive flushes the buffer, so the reload includes all visits.
            if isAppActive { reloadHexagonOverlays() }
            updateRepeatedFlashing()
        }
        .onChange(of: mapView)                                { updateRepeatedFlashing() }
        .onChange(of: selectedCell.currentZoomResolution)     { updateRepeatedFlashing() }
        .onChange(of: mapLayerSettings.mapStyle)              { applyMapLayerSettings() }
        .onChange(of: mapLayerSettings.showsSatelliteLabels)  { applyMapLayerSettings() }
        .onChange(of: mapLayerSettings.showsPointsOfInterest) { applyMapLayerSettings() }
        .onChange(of: filterState.mode)                       { reloadHexagonOverlays() }
        .onChange(of: filterState.thumbStopIndicesByMode)     { reloadHexagonOverlays() }
        .fileExporter(
            isPresented: $showExportPicker,
            document: exportDocument,
            contentType: .sqliteDatabase,
            defaultFilename: "hexplorer.sqlite"
        ) { _ in
            exportDocument = nil
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: fileImportKind.allowedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            let pickedFileURL: URL
            do {
                guard let firstPickedFileURL = try result.get().first else { return }
                pickedFileURL = firstPickedFileURL
            } catch {
                print("The file picker failed: \(error)")
                resultMessage = ResultMessage(
                    title: fileImportKind.resultTitle,
                    text: "The import failed: \(error.localizedDescription)")
                return
            }
            switch fileImportKind {
            case .database:
                requestYesConfirmation(for: YesConfirmedAction(
                    title: "Import Database",
                    warningMessage: "This replaces all visited cells and all flags with the contents of \"\(pickedFileURL.lastPathComponent)\". You cannot undo this. Type \"yes\" to confirm.",
                    confirmButtonTitle: "Import",
                    run: { importDatabase(from: pickedFileURL) }))
            case .googleTimeline:
                importGoogleTimeline(from: pickedFileURL)
            }
        }
        // The result of an import, or the failure of a database action.
        .alert(resultMessage?.title ?? "", item: $resultMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { shownResultMessage in
            Text(shownResultMessage.text)
        }
        // The confirmation of a destructive action: the user must type "yes".
        .alert(pendingYesConfirmedAction?.title ?? "", item: $pendingYesConfirmedAction) { confirmedAction in
            TextField("Type yes", text: $yesConfirmationInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(confirmedAction.confirmButtonTitle, role: .destructive) {
                confirmedAction.run()
            }
            .disabled(yesConfirmationInput.trimmingCharacters(in: .whitespaces).lowercased() != "yes")
            Button("Cancel", role: .cancel) {}
        } message: { confirmedAction in
            Text(confirmedAction.warningMessage)
        }
    }

    /// The three round buttons at the bottom: tracking, display mode, and the menu.
    @ViewBuilder
    private var bottomButtonBar: some View {
        VStack {
            Spacer()
            // One container, so SwiftUI renders the glass of the three buttons together.
            GlassEffectContainer {
                HStack(spacing: 16) {
                    Button(action: toggleTracking) {
                        // The icon shows the state: a location arrow while tracking, a crossed-out one when not.
                        Image(systemName: tracker.isTracking ? "location.fill" : "location.slash.fill")
                            .contentTransition(.symbolEffect(.replace))
                            .font(.headline)
                            .frame(width: Self.bottomButtonIconSize, height: Self.bottomButtonIconSize)
                            .padding()
                            .foregroundStyle(.white)
                            .glassEffect(.regular.tint(tracker.isTracking ? .red : .green).interactive(), in: .circle)
                    }
                    .accessibilityLabel(tracker.isTracking ? "Stop tracking" : "Start tracking")
                    .sensoryFeedback(trigger: tracker.isTracking) { _, isTrackingNow in
                        isTrackingNow ? .start : .stop
                    }
                    Button(action: { activePanel = activePanel == .filterOptions ? nil : .filterOptions }) {
                        // The active display mode, so it is clear what the map colors mean.
                        Image(systemName: filterState.mode.systemImage)
                            .font(.headline)
                            // Same size for each icon, so the button does not change width with the mode.
                            .frame(width: Self.bottomButtonIconSize, height: Self.bottomButtonIconSize)
                            .padding()
                            .foregroundStyle(bottomButtonIconStyle)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .accessibilityLabel("Display mode: \(filterState.mode.rawValue)")
                    Menu {
                        Button(action: exportDatabase) {
                            Label("Export Database", systemImage: "square.and.arrow.up")
                        }
                        Button(action: {
                            fileImportKind = .database
                            showImportPicker = true
                        }) {
                            Label("Import Database", systemImage: "square.and.arrow.down")
                        }
                        .disabled(importIsRunning)
                        Button(action: {
                            fileImportKind = .googleTimeline
                            showImportPicker = true
                        }) {
                            Label("Import Google Timeline", systemImage: "clock.arrow.circlepath")
                        }
                        .disabled(importIsRunning)
                        Button(role: .destructive, action: {
                            requestYesConfirmation(for: YesConfirmedAction(
                                title: "Clear Database",
                                warningMessage: "This deletes all visited cells and all flags. You cannot undo this. Type \"yes\" to confirm.",
                                confirmButtonTitle: "Clear",
                                run: clearDatabase))
                        }) {
                            Label("Clear Database", systemImage: "trash")
                        }
                        .disabled(importIsRunning)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.headline)
                            .frame(width: Self.bottomButtonIconSize, height: Self.bottomButtonIconSize)
                            .padding()
                            .foregroundStyle(bottomButtonIconStyle)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                }
            }
            .padding(.bottom, 40)
        }
    }

    /// The panel at the bottom: cell info, flag editor, display mode or map layers. Only one shows at a time.
    @ViewBuilder
    private var bottomPanel: some View {
        VStack {
            Spacer()
            if selectedCell.selectedCellIndex != nil, activePanel == nil {
                CellInfoPanel(
                    selectedCellState: selectedCell,
                    onDelete: {
                        reloadHexagonOverlays()
                        // The selected cell stays the same, so the change of the selection does not
                        // update the flash pattern: the deleted cells would keep flashing.
                        updateRepeatedFlashing()
                    },
                    onAddFlag: {
                        guard let tappedCoordinate = selectedCell.tappedCoordinate else { return }
                        activePanel = .flagEditor(MapFlag(coordinate: tappedCoordinate), isNewFlag: true)
                    }
                )
            } else if case .flagEditor(let editedFlag, let isNewFlag) = activePanel {
                FlagEditorPanel(
                    flag: editedFlag,
                    isNewFlag: isNewFlag,
                    onSave: {
                        mapView?.syncFlagAnnotations()
                        activePanel = nil
                        // A new flag is made from the cell panel. After the save, the map shows
                        // the flag, not the cell panel again.
                        selectedCell.clear()
                    },
                    onCancel: {
                        activePanel = nil
                    },
                    onDelete: {
                        mapView?.syncFlagAnnotations()
                        activePanel = nil
                    }
                )
                .id(editedFlag.id)
            } else if activePanel == .filterOptions {
                FilterOptionsPanel(filter: filterState, onClose: { activePanel = nil })
            } else if activePanel == .mapLayers {
                MapLayersPanel(settings: mapLayerSettings, onClose: { activePanel = nil })
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: selectedCell.selectedCellIndex != nil)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: activePanel != nil)
        .allowsHitTesting(selectedCell.selectedCellIndex != nil || activePanel != nil)
    }

    /// While tracking, a pill at the top left with the number of new cells in this session.
    @ViewBuilder
    private var trackingPill: some View {
        if tracker.isTracking {
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                Text("Tracking · \(tracker.sessionNewCellCount) new cells")
                    .contentTransition(.numericText())
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .animation(.default, value: tracker.sessionNewCellCount)
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // The same height as the map controls at the top right of MapView.
            .padding(.top, 60)
            .padding(.leading, 10)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    /// While a Google Timeline import runs, a pill at the top with the progress.
    @ViewBuilder
    private var timelineImportPill: some View {
        if googleTimelineImporter.isImporting {
            HStack(spacing: 8) {
                ProgressView()
                if googleTimelineImporter.totalLocationCount == 0 {
                    Text("Reading Google Timeline…")
                } else {
                    Text("Importing \(googleTimelineImporter.recordedLocationCount) of \(googleTimelineImporter.totalLocationCount) locations")
                        .contentTransition(.numericText())
                }
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 8)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    /// A short message at the top after the user turns tracking on or off.
    @ViewBuilder
    private var trackingToast: some View {
        if trackingToastIsShown {
            Label(tracker.isTracking ? "Tracking On" : "Tracking Off",
                  systemImage: tracker.isTracking ? "location.fill" : "location.slash.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    /// Sends the pattern that must repeat now to the flasher:
    /// - with a selected cell: that cell with the 5 cells visited just before and just after it, in white.
    ///   An unvisited cell has no visit time, so nothing flashes.
    /// - without a selected cell: the trail of the 5 cells visited last, at the resolution the map shows now, in blue.
    /// The flasher ignores a pattern that did not change, so this can run at each change of the data.
    /// When `restartsForNewSelection` is true and a cell is selected, the pattern of that cell starts at once,
    /// so a tap on a cell shows its pattern directly. In all other cases, the new pattern waits for the current run.
    private func updateRepeatedFlashing(restartsForNewSelection: Bool = false) {
        // When the app is not active, nobody sees the map.
        guard scenePhase == .active else {
            CellFlasher.shared.stopRepeatedFlashing()
            return
        }
        if selectedCell.selectedCellIndex != nil {
            let cellsInVisitOrder = selectedCell.selectedVisitedCell.map {
                CellStore.shared.cellsVisitedAround($0, count: 5)
            } ?? []
            CellFlasher.shared.repeatFlashing(cells: cellsInVisitOrder.map { H3Cell($0.h3Index) },
                                              color: .white,
                                              restartsCurrentRun: restartsForNewSelection)
        } else {
            let trailCellsInVisitOrder = CellStore.shared.cellsVisitedLast(atResolution: selectedCell.currentZoomResolution, count: 5)
            CellFlasher.shared.repeatFlashing(cells: trailCellsInVisitOrder.map { H3Cell($0.h3Index) },
                                              color: .systemBlue)
        }
    }

    private func applyMapLayerSettings() {
        mapView?.preferredConfiguration = mapLayerSettings.makeMapConfiguration()
    }

    private func toggleTracking() {
        if tracker.isTracking {
            tracker.stopTracking()
        } else {
            tracker.startTracking()
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            trackingToastIsShown = true
        }
    }

    private func exportDatabase() {
        do {
            let exportFileURL = try CellStore.shared.exportDatabase()
            exportDocument = try DatabaseDocument(url: exportFileURL)
            showExportPicker = true
        } catch {
            print("Failed to export database: \(error)")
            resultMessage = ResultMessage(
                title: "Database Export",
                text: "The export failed: \(error.localizedDescription)")
        }
    }

    private func requestYesConfirmation(for action: YesConfirmedAction) {
        yesConfirmationInput = ""
        pendingYesConfirmedAction = action
    }

    private func importDatabase(from sourceURL: URL) {
        let cellStore = CellStore.shared
        runFileImport(from: sourceURL, kind: .database) {
            databaseImportIsRunning = true
            defer { databaseImportIsRunning = false }
            // Off the main thread: the copy of a large file takes a long time.
            let importedLeafCellCount = try await Task.detached(priority: .userInitiated) {
                try cellStore.importDatabase(from: sourceURL)
            }.value
            FlagStore.shared.reloadFromDatabase()
            return "Imported \(importedLeafCellCount) visited cells and \(FlagStore.shared.flags.count) flags."
        } afterImport: {
            showReplacedCellsAndFlags()
        }
    }

    private func clearDatabase() {
        do {
            try CellStore.shared.deleteAllCellsAndFlags()
        } catch {
            print("Failed to clear database: \(error)")
            resultMessage = ResultMessage(
                title: "Clear Database",
                text: "The clear failed: \(error.localizedDescription)")
        }
        FlagStore.shared.reloadFromDatabase()
        showReplacedCellsAndFlags()
    }

    /// Updates the map after an import or a clear replaced all cells and flags.
    /// `FlagStore` must already have the new flags.
    private func showReplacedCellsAndFlags() {
        // The selected cell can be gone, or have other visit data.
        selectedCell.clear()
        // The edited flag can be gone: a save would then fail.
        if case .flagEditor = activePanel { activePanel = nil }
        reloadHexagonOverlays()
        mapView?.syncFlagAnnotations()
        updateRepeatedFlashing()
    }

    /// Loads the visited cells of the viewport again, after a change of the data or of the filter.
    private func reloadHexagonOverlays() {
        if let mapView { VisitedHexagonOverlays.shared.reloadHexagons(on: mapView) }
    }

    private func importGoogleTimeline(from timelineFileURL: URL) {
        runFileImport(from: timelineFileURL, kind: .googleTimeline) {
            let newLeafCellCount = try await googleTimelineImporter.importTimeline(from: timelineFileURL)
            return "Imported \(googleTimelineImporter.totalLocationCount) locations with \(newLeafCellCount) new cells."
        } afterImport: {
            selectedCell.reloadSelectedVisitedCell()
            reloadHexagonOverlays()
            updateRepeatedFlashing()
        }
    }

    /// Runs an import of a file from the file picker, and shows the result in an alert.
    /// The app can read the picked file only while it has security-scoped access to it,
    /// so the access starts before `importFile` and stops after it.
    /// - `importFile` does the import and returns the text of the result alert.
    /// - `afterImport` updates the map; it also runs after a failed import.
    private func runFileImport(
        from pickedFileURL: URL,
        kind: FileImportKind,
        importFile: @escaping () async throws -> String,
        afterImport: @escaping () -> Void
    ) {
        guard pickedFileURL.startAccessingSecurityScopedResource() else {
            resultMessage = ResultMessage(
                title: kind.resultTitle,
                text: "The import failed: the app cannot read \"\(pickedFileURL.lastPathComponent)\".")
            return
        }
        Task {
            defer { pickedFileURL.stopAccessingSecurityScopedResource() }
            do {
                let resultText = try await importFile()
                resultMessage = ResultMessage(title: kind.resultTitle, text: resultText)
            } catch {
                print("\(kind.resultTitle) failed: \(error)")
                resultMessage = ResultMessage(
                    title: kind.resultTitle,
                    text: "The import failed: \(error.localizedDescription)")
            }
            afterImport()
        }
    }
}

/// The SQLite database file for the file exporter.
struct DatabaseDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.sqliteDatabase] }

    /// The exported copy of the database. The exporter reads it only when it writes the file,
    /// so a large database is not loaded into memory first.
    let databaseFileURL: URL

    /// Throws when the file does not exist, so the export does not write an empty file.
    init(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
        databaseFileURL = url
    }

    /// The app only exports this document; it never opens one.
    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: databaseFileURL)
    }
}

#Preview {
    ContentView()
}
