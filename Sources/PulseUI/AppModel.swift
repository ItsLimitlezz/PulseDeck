import Foundation
import AppKit
import Observation
import PulseCore
import UniformTypeIdentifiers

/// A cell in the clip grid. `layer` is the `Show.layers` index (0 = bottom); `column` counts across all banks.
public struct CellRef: Hashable, Sendable {
    public var layer: Int
    public var column: Int
    public init(layer: Int, column: Int) {
        self.layer = layer
        self.column = column
    }
}

public enum RightPanelTab: String, CaseIterable, Sendable, Identifiable {
    case fx, looks, library, autoVJ, screens, phone, system
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fx: "FX"
        case .looks: "Looks"
        case .library: "Library"
        case .autoVJ: "Auto VJ"
        case .screens: "Screens"
        case .phone: "Phone"
        case .system: "Safety"
        }
    }
}

/// Fast-changing audio state (≈30 Hz). Kept separate from `AppModel` so the
/// grid and panels never re-render at meter rate; only small leaf views read it.
@MainActor @Observable public final class MeterModel {
    public internal(set) var status = AudioStatus()
    public internal(set) var locked = false
    public internal(set) var hasSignal = false
    public internal(set) var hasTempo = false
    public internal(set) var renderStats = RenderStats()
    public internal(set) var tempoSource = TempoSourceStatus()
    public init() {}
}

/// Slow-changing playback state: changes only on bar lines / triggers.
@MainActor @Observable public final class PlayState {
    /// Effective (auto-advanced) column per layer index.
    public internal(set) var effectiveColumns: [Int?] = Array(repeating: nil, count: Show.layerCount)
    /// Integer bar index from the beat clock.
    public internal(set) var barIndex: Int = 0
    public init() {}
}

/// Central state store for the control UI.
@MainActor @Observable public final class AppModel {
    // MARK: Engines
    @ObservationIgnored public let audio: any AudioEngineProtocol
    @ObservationIgnored public let render: any RenderEngineProtocol

    // MARK: Show state
    public var show: Show {
        didSet {
            guard show != oldValue else { return }
            render.apply(show: show)
            if show.audio != oldValue.audio { audio.updateSettings(show.audio) }
            if show.screens.map(\.id) != oldValue.screens.map(\.id) {
                reconcilePreviewScreen()
                testPattern.keep(show.screens.map(\.id))
            }
            if show.screens != oldValue.screens || show.stage != oldValue.stage { stageUndo = nil }
            if show.screens != oldValue.screens { reconcileMappingEditor() }
            if show.visibleBank != oldValue.visibleBank || show.layers.count != oldValue.layers.count { reconcileSelection() }
            if show.autopilot != oldValue.autopilot { autoVJSettingsChanged(from: oldValue.autopilot) }
            refreshPlayState()
            scheduleAutosave()
        }
    }

    // MARK: UI state
    public var selectedCell: CellRef? = CellRef(layer: 0, column: 0)
    public var selectedLayer: Int = 0
    public var previewScreenID: UUID? {
        didSet {
            if let id = previewScreenID, id != Self.stagePreviewID, !show.screens.contains(where: { $0.id == id }) {
                // Unknown screen: fall back to the first one (observer is not re-entered).
                previewScreenID = show.screens.first?.id
            }
            if previewScreenID != oldValue { render.setPreviewScreen(previewScreenID) }
        }
    }
    public private(set) var displays: [DisplayInfo] = []
    public private(set) var inputDevices: [AudioDeviceInfo] = []
    /// File the show was last opened from / saved to (nil = untitled).
    public private(set) var documentURL: URL?
    /// User-visible error (shown as an alert).
    public var lastError: String?
    /// Expanded screen card in the Screens panel.
    public var expandedScreenID: UUID?
    /// Which tab of the right column is showing.
    public var rightTab: RightPanelTab = .fx
    /// Collapsed FX panel groups (by `FXGroup.rawValue`).
    public var fxCollapsedGroups: Set<String> = []
    /// Filter text for the FX preset grid.
    public var fxPresetFilter: String = ""
    /// The big Stage map editor replaces the centre + right columns while open.
    public var stageEditorOpen: Bool = false {
        didSet {
            guard stageEditorOpen != oldValue else { return }
            if stageEditorOpen {
                previewBeforeStageEditor = previewScreenID
                previewScreenID = Self.stagePreviewID
                if selectedStageScreenID == nil { selectedStageScreenID = show.screens.first { $0.stageRegion != nil }?.id }
            } else {
                stageOpenBeforeMapping = false
                closeMappingEditor()
                if previewScreenID == Self.stagePreviewID, let prev = previewBeforeStageEditor { previewScreenID = prev }
            }
        }
    }
    /// Screen whose stage region is selected in the Stage editor.
    public var selectedStageScreenID: UUID?
    @ObservationIgnored private var previewBeforeStageEditor: UUID?

    /// The media library (its own file, shared by every show).
    public let library = MediaLibrary()

    /// Phones that run the show over the local network (off until switched on; not part of the show).
    public let phone = PhoneControl()

    // Screen setup (see ScreenSetup.swift). None of this is part of the show.
    /// Outputs showing the identification pattern.
    public internal(set) var testPattern = TestPatternState() {
        didSet { if testPattern != oldValue { render.setTestPattern(testPattern) } }
    }
    /// The projection mapping editor and its alignment aids (see MappingEditor.swift), nil = closed.
    public internal(set) var mappingEditor: MappingAlignment? {
        didSet { if mappingEditor != oldValue { render.setMappingAlignment(mappingEditor) } }
    }
    var mappingHistory = MappingHistory()
    @ObservationIgnored var stageOpenBeforeMapping = false
    /// Saved venue layouts, sorted by name.
    public internal(set) var venueLayouts: [VenueLayout] = []
    /// The layout last applied or saved in this session.
    public internal(set) var currentVenueID: UUID?
    /// Result of the last "match real-world size" or layout change.
    public internal(set) var stageNotice: StageNotice?
    /// Screens and stage before that change; dropped as soon as either is edited again.
    var stageUndo: StageSnapshot?

    /// 30 Hz meter state (separate observable).
    public let meter = MeterModel()
    /// Bar-rate playback state (separate observable).
    public let play = PlayState()

    // MARK: Persistence
    /// Where the autosave lives. Override before `bootstrap()` (e.g. in tests).
    @ObservationIgnored public var autosaveURL: URL = AppModel.defaultAutosaveURL
    /// Debounce interval for autosave.
    @ObservationIgnored public var autosaveDelay: Duration = .seconds(1)
    @ObservationIgnored public var autosaveEnabled = true
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    /// Encodes and writes autosaves in order, off the main actor (big shows take a while to encode).
    @ObservationIgnored private let autosaveQueue = DispatchQueue(label: "PulseUI.autosave", qos: .utility)
    /// Set when `bootstrap()` had to move away an unreadable autosave.
    public private(set) var autosaveRecoveryNote: String?

    // MARK: Internals
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    // Auto VJ engine state (see AutoVJ.swift)
    @ObservationIgnored var autoClipAnchorBar: Int?
    @ObservationIgnored var autoFXAnchorBar: Int?
    @ObservationIgnored var autoShuffleAnchorBar: Int?
    @ObservationIgnored var autoLastBar: Int?
    @ObservationIgnored var lastAutopilotColumn: Int?
    @ObservationIgnored var autoFXIndex: Int = -1
    @ObservationIgnored var autoBypassOriginal: [Int: Bool] = [:]
    @ObservationIgnored var autoVJTriggering = false
    @ObservationIgnored var lastAutoClipColumn: Int?
    /// Bank of the last trigger that put a clip on screen (see `playingBank`).
    var lastTriggeredBank: Int?
    /// Clip on PulseDeck's own clipboard.
    public internal(set) var copiedClip: Clip?
    /// Bars until the next Auto VJ clip change (nil when off). Changes once per bar.
    public internal(set) var autoVJBarsToNextChange: Int?
    /// Pool editing on the grid (while the Auto VJ tab is showing).
    public var autoVJEditPool: Bool = true
    public var isEditingAutoVJPool: Bool { rightTab == .autoVJ && autoVJEditPool && !stageEditorOpen }
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var bootstrapped = false
    @ObservationIgnored private var previewView: NSView?
    /// Optional random source (tests may make it deterministic).
    @ObservationIgnored public var randomIndex: (Int) -> Int = { Int.random(in: 0..<max($0, 1)) }

    /// Dialogs: (title, details, button) → confirmed, and (title, current text) → new text. Replaced in tests.
    @ObservationIgnored public var confirm: @MainActor (String, String, String) -> Bool = { AppModel.runConfirm(title: $0, info: $1, button: $2) }
    @ObservationIgnored public var promptText: @MainActor (String, String) -> String? = { AppModel.runPrompt(title: $0, value: $1) }

    public static var defaultAutosaveURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PulseDeck", isDirectory: true).appendingPathComponent("Autosave.pulsedeck")
    }

    public static let fileExtension = "pulsedeck"
    public static var showContentType: UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .json) ?? .json
    }

    public init(audio: any AudioEngineProtocol, render: any RenderEngineProtocol) {
        self.audio = audio
        self.render = render
        self.show = Show.makeDefault()
        self.previewScreenID = show.screens.first?.id
        render.onEvent = { [weak self] event in self?.handle(event) }
    }

    // MARK: - Lifecycle

    /// Restores the autosave, pushes the show to the renderer, starts audio if
    /// configured, installs the keyboard monitor and starts the 30 Hz UI timer.
    public func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true

        refreshDisplays()
        refreshInputDevices()

        let restored = restoreAutosave()
        loadVenueLayouts()
        // Restored trigger bars belong to a previous session's clock.
        var s = restored
        let bar = currentBar()
        for i in s.layers.indices { s.layers[i].triggerBar = bar }
        s.screens = DisplayMatching.relink(s.screens, displays: displays)
        withoutAutosave { show = s }
        render.apply(show: show)
        reconcilePreviewScreen()
        render.setPreviewScreen(previewScreenID)

        library.open(autosaveURL.deletingLastPathComponent().appendingPathComponent("MediaLibrary.json"))
        phone.open(autosaveURL.deletingLastPathComponent().appendingPathComponent("Phones.json"), model: self)

        if show.audio.autoStart { startAudio() }
        installKeyboardMonitor()
        installObservers()
        startTimer()
        refreshPlayState()
    }

    /// Stops timers/monitors and writes the autosave synchronously.
    public func shutdown() {
        timer?.invalidate(); timer = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        phone.shutdown()   // before the autosave, so a phone's blackout is not saved
        autosaveNow()
        library.saveNow()
    }

    // MARK: - Triggering

    /// Current continuous bar position from the beat clock.
    public func currentBar() -> Double {
        audio.frames.latest().clock.bar(at: HostClock.now())
    }

    /// Triggers one cell. An empty cell clears the layer.
    public func triggerCell(layer: Int, column: Int) {
        guard show.layers.indices.contains(layer), (0..<show.totalColumns).contains(column) else { return }
        let bar = currentBar()
        var s = show
        let filled = s.layers[layer].clip(at: column) != nil
        trigger(&s.layers[layer], column: filled ? column : nil, bar: bar)
        if filled { lastTriggeredBank = Bank.index(ofColumn: column) }
        show = s
        noteManualTrigger()
    }

    /// Triggers a column (counted across all banks) on every layer: each layer plays its cell in that column, or is cleared if empty.
    public func triggerColumn(_ column: Int) {
        triggerColumn(column, applyScene: true)
        noteManualTrigger()
    }

    /// Triggers a column; `applyScene` switches to its Genre-Look FX scene if it has one.
    func triggerColumn(_ column: Int, applyScene: Bool) {
        guard (0..<show.totalColumns).contains(column) else { return }
        let bar = currentBar()
        var s = show
        for i in s.layers.indices {
            trigger(&s.layers[i], column: s.layers[i].clip(at: column) != nil ? column : nil, bar: bar)
        }
        if s.columnHasContent(column) { lastTriggeredBank = Bank.index(ofColumn: column) }
        // Column scene (Genre Look): switch the master FX, keeping brightness + blackout.
        if applyScene, let fx = s.fxForTriggeredColumn(column) { s.fx = fx }
        show = s
        lastTriggeredColumn = column
    }

    /// Removes a column's Genre Look name and FX scene (its clips stay).
    public func clearColumnScene(_ column: Int) {
        guard show.columnFX.indices.contains(column) else { return }
        var s = show
        s.columnFX[column] = nil
        if s.columnLooks.indices.contains(column) { s.columnLooks[column] = nil }
        show = s
    }

    /// True if any layer has a clip in `column`.
    public func columnHasContent(_ column: Int) -> Bool { show.columnHasContent(column) }

    // MARK: - Genre looks

    /// Position in the visible bank the Looks browser applies to (nil = follow the selected cell).
    public var lookTargetSlot: Int?
    /// The column (across all banks) the Looks browser applies to; always in the visible bank.
    public var lookTargetColumn: Int {
        get { show.visibleBank * Show.columnCount + (lookTargetSlot ?? selectedCell?.slot ?? 0) }
        set { lookTargetSlot = Bank.slot(ofColumn: newValue) }
    }

    /// Applies a Genre Look to a column (cells, layer blend/opacity/mod, FX scene).
    public func applyLook(_ look: GenreLook, toColumn column: Int) {
        guard (0..<show.totalColumns).contains(column) else { return }
        var s = show
        s.applyLook(look, toColumn: column)
        // If that column is playing on some layer, restart it with the new clips.
        for i in s.layers.indices where s.layers[i].activeColumn == column { s.layers[i].triggerSerial &+= 1 }
        show = s
        select(CellRef(layer: 0, column: column))
    }

    /// Column used by "Apply & Play": the target column if empty, else the first
    /// empty column of the visible bank, else the target column.
    public func playColumn(for look: GenreLook) -> Int {
        let target = lookTargetColumn
        if !columnHasContent(target) { return target }
        return show.columns(inBank: show.visibleBank).first { !columnHasContent($0) } ?? target
    }

    /// Applies a look (see `playColumn(for:)`) and triggers that column.
    @discardableResult
    public func applyLookAndPlay(_ look: GenreLook) -> Int {
        let c = playColumn(for: look)
        applyLook(look, toColumn: c)
        triggerColumn(c)
        return c
    }

    /// Sets the tempo tracker's search range from a look.
    public func useBPMRange(of look: GenreLook) {
        var a = show.audio
        a.bpmMin = look.bpmMin
        a.bpmMax = look.bpmMax
        show.audio = a
    }

    /// Fills the visible bank with the genre looks (no confirmation).
    public func applyGenreBank() {
        var s = show
        let columns = s.columns(inBank: s.visibleBank)
        s.applyGenreBank(toBank: s.visibleBank)
        for i in s.layers.indices where s.layers[i].activeColumn.map(columns.contains) == true { s.layers[i].triggerSerial &+= 1 }
        show = s
    }

    /// Asks before overwriting non-empty cells, then loads the genre bank.
    public func confirmApplyGenreBank() {
        let filled = show.clipCount(inBank: show.visibleBank)
        if filled > 0 {
            let alert = NSAlert()
            alert.messageText = "Load the genre bank?"
            alert.informativeText = "Columns 1–8 of “\(show.banks[show.visibleBank].name)” will be filled with \(min(GenreLook.all.count, Show.columnCount)) Genre Looks. "
                + "\(filled) existing clip\(filled == 1 ? "" : "s") in this bank will be replaced or cleared."
            alert.addButton(withTitle: "Load Bank")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        applyGenreBank()
    }

    /// Clears a layer (nothing playing).
    public func clearLayer(_ layer: Int) {
        guard show.layers.indices.contains(layer) else { return }
        var s = show
        trigger(&s.layers[layer], column: nil, bar: currentBar())
        show = s
    }

    private func trigger(_ layer: inout Layer, column: Int?, bar: Double) {
        layer.activeColumn = column
        layer.triggerSerial &+= 1
        layer.triggerBar = bar
    }

    // MARK: - Cell editing

    public func clip(at ref: CellRef) -> Clip? {
        guard show.layers.indices.contains(ref.layer), show.layers[ref.layer].cells.indices.contains(ref.column) else { return nil }
        return show.layers[ref.layer].cells[ref.column]
    }

    public func setCell(layer: Int, column: Int, clip: Clip?) {
        guard show.layers.indices.contains(layer), show.layers[layer].cells.indices.contains(column) else { return }
        var s = show
        s.layers[layer].cells[column] = clip
        if clip == nil, s.layers[layer].activeColumn == column {
            s.layers[layer].activeColumn = nil
            s.layers[layer].triggerSerial &+= 1
        } else if s.layers[layer].activeColumn == column {
            // Content replaced under the playhead: restart it.
            s.layers[layer].triggerSerial &+= 1
        }
        show = s
    }

    /// Moves (or swaps) a clip between cells. Playing state follows the clip.
    public func moveCell(from src: CellRef, to dst: CellRef) {
        guard src != dst, clip(at: src) != nil, show.layers.indices.contains(dst.layer),
              (0..<show.totalColumns).contains(dst.column) else { return }
        var s = show
        let moving = s.layers[src.layer].cells[src.column]
        let displaced = s.layers[dst.layer].cells[dst.column]
        s.layers[src.layer].cells[src.column] = displaced
        s.layers[dst.layer].cells[dst.column] = moving
        let srcWasActive = s.layers[src.layer].activeColumn == src.column
        if src.layer == dst.layer {
            if srcWasActive { s.layers[src.layer].activeColumn = dst.column }
            else if s.layers[src.layer].activeColumn == dst.column { s.layers[src.layer].activeColumn = src.column }
        } else {
            if srcWasActive {
                s.layers[src.layer].activeColumn = displaced != nil ? src.column : nil
                s.layers[src.layer].triggerSerial &+= 1
            }
            if s.layers[dst.layer].activeColumn == dst.column { s.layers[dst.layer].triggerSerial &+= 1 }
        }
        show = s
        if selectedCell == src { select(dst) }
    }

    /// Adds clips for dropped files starting at `ref`, filling to the right up to the end of the bank.
    @discardableResult
    public func dropFiles(_ urls: [URL], at ref: CellRef) -> Int {
        var column = ref.column
        var added = 0
        for url in urls {
            guard show.columns(inBank: ref.bank).contains(column), let clip = Clip.fromFile(url) else { continue }
            setCell(layer: ref.layer, column: column, clip: clip)
            column += 1
            added += 1
        }
        if added > 0 { select(ref) }
        return added
    }

    /// Removes the clip in the selected cell (Delete key, inspector button).
    public func removeSelectedClip() {
        guard let ref = selectedCell, show.layers.indices.contains(ref.layer),
              show.layers[ref.layer].cells.indices.contains(ref.column),
              show.layers[ref.layer].cells[ref.column] != nil else { return }
        setCell(layer: ref.layer, column: ref.column, clip: nil)
    }

    /// Selects a cell, showing its bank if another one is on screen.
    public func select(_ ref: CellRef) {
        showBank(ref.bank)
        selectedCell = ref
        selectedLayer = ref.layer
    }

    // MARK: - Screens

    @discardableResult
    public func addScreen(preset: ResolutionPreset) -> UUID {
        var screen = ScreenConfig(name: "Screen \(show.screens.count + 1)", width: preset.width, height: preset.height)
        screen.enabled = true
        show.screens.append(screen)
        expandedScreenID = screen.id
        if previewScreenID == nil { previewScreenID = screen.id }
        return screen.id
    }

    public func removeScreen(id: UUID) {
        show.screens.removeAll { $0.id == id }
    }

    public func updateScreen(id: UUID, _ change: (inout ScreenConfig) -> Void) {
        guard let i = show.screens.firstIndex(where: { $0.id == id }) else { return }
        var s = show
        change(&s.screens[i])
        s.screens[i] = Self.normalizedWall(s.screens[i])
        show = s
    }

    static func normalizedWall(_ screen: ScreenConfig) -> ScreenConfig {
        var sc = screen
        sc.width = min(max(sc.width, 16), 16384)
        sc.height = min(max(sc.height, 16), 16384)
        sc.wall.columns = min(max(sc.wall.columns, 1), 8)
        sc.wall.rows = min(max(sc.wall.rows, 1), 8)
        sc.wall.fitTiles()
        return sc
    }

    private func reconcilePreviewScreen() {
        if let id = previewScreenID, id == Self.stagePreviewID || show.screens.contains(where: { $0.id == id }) { return }
        previewScreenID = show.screens.first?.id
    }

    /// The live preview NSView from the render engine, created exactly once.
    public func sharedPreviewView() -> NSView {
        if let previewView { return previewView }
        let v = render.makePreviewView()
        previewView = v
        return v
    }

    public func refreshDisplays() {
        let d = DisplayInfo.current()
        if d != displays { displays = d }
        // Ids move between monitors after a reboot or re-plug: point every output at its own display again.
        let linked = DisplayMatching.relink(show.screens, displays: d)
        if linked != show.screens { show.screens = linked }
    }

    public func refreshInputDevices() {
        let d = audio.availableInputDevices()
        if d != inputDevices { inputDevices = d }
    }

    // MARK: - Stage

    /// Pass to `render.setPreviewScreen` (via `previewScreenID`) to preview the whole stage.
    public static let stagePreviewID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    public enum StageArrangeMode: String, CaseIterable, Sendable, Identifiable {
        /// Keep current regions (unmapped enabled screens are appended on the right),
        /// move everything to the origin and size the stage to the bounding box.
        case fitToScreens
        /// Enabled screens left → right, bottom-aligned, at native pixel size.
        case sideBySide
        /// Like System Settings → Displays (screens need a target display).
        case displayArrangement
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .fitToScreens: "Fit to screens"
            case .sideBySide: "Side by side"
            case .displayArrangement: "Match macOS display arrangement"
            }
        }
    }

    /// Lays screens out like System Settings → Displays with ONE common pixels-per-point
    /// scale (the largest of the assigned screens), so neighbouring displays touch
    /// exactly and never overlap. Each region keeps its screen's aspect, fitted
    /// (contain) inside its display's rect. Unassigned screens go to the right at native size.
    public static func displayArrangement(_ screens: [ScreenConfig], displays: [DisplayInfo]) -> [UUID: StageRegion] {
        let assigned: [(ScreenConfig, DisplayInfo)] = screens.compactMap { s in
            s.assignedDisplay(in: displays).map { (s, $0) }
        }
        let ppp = assigned.map { Double($0.0.width) / Double(max($0.1.frame.width, 1)) }.max() ?? 1
        var regions: [UUID: StageRegion] = [:]
        var bounds = CGRect.null
        for (s, d) in assigned {
            // Display frames are bottom-left origin; flip to top-left.
            let cell = CGRect(x: d.frame.minX * ppp, y: -d.frame.maxY * ppp, width: d.frame.width * ppp, height: d.frame.height * ppp)
            let k = min(cell.width / Double(max(s.width, 1)), cell.height / Double(max(s.height, 1)))
            let w = Double(s.width) * k, h = Double(s.height) * k
            regions[s.id] = StageRegion(x: cell.midX - w / 2, y: cell.midY - h / 2, width: w, height: h)
            bounds = bounds.union(cell)
        }
        if bounds.isNull { bounds = .zero }
        var x = bounds.maxX
        for s in screens where regions[s.id] == nil {
            let r = StageLayout.defaultRegion(for: s, at: CGPoint(x: x, y: bounds.minY))
            regions[s.id] = r
            x += r.width
        }
        return regions
    }

    /// True when the screen shows a patch of the stage (its own fit/pan/zoom/layer mask are ignored).
    public func isMappedToStage(_ screen: ScreenConfig) -> Bool {
        show.stage.enabled && screen.stageRegion != nil
    }

    /// Assigns regions to all enabled screens and sizes the stage; also enables the stage.
    public func autoArrangeStage(_ mode: StageArrangeMode, displays: [DisplayInfo]? = nil) {
        var s = show
        let enabled = s.screens.filter(\.enabled)
        guard !enabled.isEmpty else { return }
        var regions: [UUID: StageRegion]
        switch mode {
        case .sideBySide:
            let r = StageLayout.sideBySide(enabled)
            regions = r.regions
        case .displayArrangement:
            // PulseCore's StageLayout.fromDisplayArrangement scales each screen by its own
            // pixels-per-point, which overlaps mixed Retina/non-Retina setups; use one scale.
            regions = Self.displayArrangement(enabled, displays: displays ?? DisplayInfo.current())
        case .fitToScreens:
            regions = [:]
            var right = enabled.compactMap(\.stageRegion).flatMap(\.corners).map(\.x).max() ?? 0
            for sc in enabled {
                if let r = sc.stageRegion {
                    regions[sc.id] = r
                } else {
                    let r = StageLayout.defaultRegion(for: sc, at: CGPoint(x: right, y: 0))
                    regions[sc.id] = r
                    right += r.width
                }
            }
        }
        // Normalize to the origin and fit the stage to the (rotated) bounding box.
        let pts = regions.values.flatMap(\.corners)
        let minX = pts.map(\.x).min() ?? 0, minY = pts.map(\.y).min() ?? 0
        for (id, var r) in regions {
            r.x -= minX; r.y -= minY
            regions[id] = r
        }
        let size = StageLayout.boundingSize(of: Array(regions.values))
        for i in s.screens.indices {
            if let r = regions[s.screens[i].id] { s.screens[i].stageRegion = r }
        }
        s.stage.width = max(16, size.width)
        s.stage.height = max(16, size.height)
        s.stage.enabled = true
        show = s
        if selectedStageScreenID == nil || regions[selectedStageScreenID!] == nil {
            selectedStageScreenID = enabled.first?.id
        }
    }

    /// Sets (or with nil removes) a screen's stage region.
    public func setStageRegion(screenID: UUID, _ region: StageRegion?) {
        guard let i = show.screens.firstIndex(where: { $0.id == screenID }) else { return }
        guard show.screens[i].stageRegion != region else { return }
        show.screens[i].stageRegion = region
    }

    /// Puts a screen on the stage to the right of the existing regions at native
    /// pixel size, growing the stage if needed.
    public func addToStage(screenID: UUID) {
        guard let i = show.screens.firstIndex(where: { $0.id == screenID }), show.screens[i].stageRegion == nil else { return }
        var s = show
        let others = s.screens.compactMap(\.stageRegion)
        let right = others.flatMap(\.corners).map(\.x).max() ?? 0
        let region = StageLayout.defaultRegion(for: s.screens[i], at: CGPoint(x: max(0, right), y: 0))
        s.screens[i].stageRegion = region
        s.stage.width = max(s.stage.width, Int((region.x + region.width).rounded(.up)))
        s.stage.height = max(s.stage.height, Int((region.y + region.height).rounded(.up)))
        show = s
        selectedStageScreenID = screenID
    }

    public func removeFromStage(screenID: UUID) {
        setStageRegion(screenID: screenID, nil)
        if selectedStageScreenID == screenID { selectedStageScreenID = show.screens.first { $0.stageRegion != nil }?.id }
    }

    /// Moves a region by whole stage pixels (×10 when `large`).
    public func nudgeStageRegion(screenID: UUID, dx: Double, dy: Double, large: Bool = false) {
        guard var r = show.screens.first(where: { $0.id == screenID })?.stageRegion else { return }
        let k = large ? 10.0 : 1.0
        r.x += dx * k
        r.y += dy * k
        setStageRegion(screenID: screenID, r)
    }

    /// Sizes the stage to the bounding box of all regions (without moving them).
    public func fitStageToRegions() {
        let regions = show.screens.compactMap(\.stageRegion)
        guard !regions.isEmpty else { return }
        let size = StageLayout.boundingSize(of: regions)
        show.stage.width = max(16, size.width)
        show.stage.height = max(16, size.height)
    }

    // MARK: - Fullscreen

    /// The control window (set by MainView) so fullscreen outputs avoid its display.
    @ObservationIgnored public weak var controlWindow: NSWindow?

    /// CGDirectDisplayID of the display showing the control window.
    public var controlDisplayID: UInt32? {
        guard let screen = controlWindow?.screen ?? NSApp.mainWindow?.screen else { return nil }
        return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Best display for a fullscreen output: one that is not showing the control
    /// window (preferring the non-main one), or nil when there is only one display.
    public static func pickOutputDisplay(displays: [DisplayInfo], controlDisplayID: UInt32?) -> DisplayInfo? {
        let others = displays.filter { $0.id != controlDisplayID }
        guard displays.count > 1, !others.isEmpty else { return nil }
        return others.first { !$0.isMain } ?? others.first
    }

    /// The display a screen goes fullscreen on (its assigned one, else the auto pick).
    public func fullscreenTarget(for screen: ScreenConfig) -> DisplayInfo? {
        if screen.hasDisplay { return screen.assignedDisplay(in: displays) }
        return Self.pickOutputDisplay(displays: displays, controlDisplayID: controlDisplayID)
    }

    /// Toggles fullscreen. Going fullscreen also enables the output and, when it has
    /// no display yet, assigns one that is not showing the control window.
    public func toggleFullscreen(screenID: UUID) {
        guard let screen = show.screens.first(where: { $0.id == screenID }) else { return }
        setFullscreen(screenID: screenID, !screen.fullscreen)
    }

    public func setFullscreen(screenID: UUID, _ on: Bool, displays override: [DisplayInfo]? = nil, controlDisplayID controlOverride: UInt32? = nil) {
        if on && override == nil { refreshDisplays() }
        let list = override ?? displays
        let control = controlOverride ?? controlDisplayID
        if on, let sc = show.screens.first(where: { $0.id == screenID }), !sc.fullscreen {
            let target = sc.hasDisplay ? sc.assignedDisplay(in: list) : Self.pickOutputDisplay(displays: list, controlDisplayID: control)
            showFullscreenHintIfNeeded(displayID: target?.id ?? sc.displayID,
                                       controlDisplayID: control)
        }
        updateScreen(id: screenID) { s in
            s.fullscreen = on
            guard on else { return }
            s.enabled = true
            if !s.hasDisplay, let d = Self.pickOutputDisplay(displays: list, controlDisplayID: control) {
                s.assign(display: d)
                // Match the panel's orientation (e.g. a portrait monitor) unless the screen is mapped on the stage.
                if s.stageRegion == nil { s.matchOrientation(of: d) }
            }
        }
    }

    /// True while any output is fullscreen.
    public var anyFullscreen: Bool { show.screens.contains(where: \.fullscreen) }

    /// Leaves fullscreen on every output (Esc in any PulseDeck window, ⌘., top-bar button).
    public func exitAllFullscreen() {
        guard anyFullscreen else { return }
        var s = show
        for i in s.screens.indices { s.screens[i].fullscreen = false }
        show = s
    }

    /// Fullscreen on a specific display (assigns it to the screen first).
    public func goFullscreen(screenID: UUID, on display: DisplayInfo) {
        assignDisplay(display, toScreen: screenID)
        setFullscreen(screenID: screenID, true)
    }

    /// Points an output at a display (nil = normal window) and turns its resolution to the display's
    /// orientation, so a portrait output moved to a landscape monitor does not stay portrait.
    public func assignDisplay(_ display: DisplayInfo?, toScreen screenID: UUID) {
        let stageOn = show.stage.enabled
        updateScreen(id: screenID) { s in
            s.assign(display: display)
            if let display, !s.wall.enabled, !(stageOn && s.stageRegion != nil) { s.matchOrientation(of: display) }
        }
    }

    /// Shows the one-time "Press Esc or ⌘. to exit" hint. Replace (e.g. with a no-op in tests).
    @ObservationIgnored public var presentFullscreenHint: @MainActor () -> Void = {
        let alert = NSAlert()
        alert.messageText = "This output will cover the PulseDeck window"
        alert.informativeText = "It is going fullscreen on the display that shows the controls. Press Esc or ⌘. (command-period) to exit fullscreen — keyboard shortcuts keep working while the output is in front."
        alert.addButton(withTitle: "Go Fullscreen")
        alert.runModal()
    }
    @ObservationIgnored public var fullscreenHintDefaultsKey = "PulseDeck.fullscreenHintShown"

    private func showFullscreenHintIfNeeded(displayID: UInt32?, controlDisplayID: UInt32?) {
        // nil = no other display available → it lands on the control window's display.
        let coversControl = displayID == nil || displayID == controlDisplayID
        guard coversControl, !UserDefaults.standard.bool(forKey: fullscreenHintDefaultsKey) else { return }
        UserDefaults.standard.set(true, forKey: fullscreenHintDefaultsKey)
        presentFullscreenHint()
    }

    // MARK: - Song dynamics

    @ObservationIgnored private var lastSeenDropTime: Double = 0
    @ObservationIgnored var lastAutopilotSwitchBar: Double?
    /// Column most recently triggered as a whole (drop "next column" steps from here).
    public internal(set) var lastTriggeredColumn: Int?

    /// Watches for a new drop in `frame` and performs `show.dynamics.dropAction`.
    /// Returns the column it triggered, if any. Called by the 30 Hz timer (public for tests).
    @discardableResult
    public func dynamicsTick(frame: AudioFrame, now: Double) -> Int? {
        let drop = frame.lastDropTime
        guard drop > 0, drop != lastSeenDropTime else { return nil }
        lastSeenDropTime = drop
        guard now - drop < 2.0 else { return nil }
        let bar = frame.clock.bar(at: now)
        if let last = lastAutopilotSwitchBar, bar - last < 1 { return nil }   // Auto VJ just switched
        if show.autopilot.enabled && show.autopilot.changeOnDrop {
            // Auto VJ owns the drop (replaces dynamics.dropAction → no double trigger).
            autoVJStep(frame: frame)
            return lastAutoClipColumn
        }
        let d = show.dynamics
        guard d.enabled, d.dropAction != .none else { return nil }
        guard let col = dropColumn(d.dropAction) else { return nil }
        triggerColumn(col)
        return col
    }

    /// The column a drop switches to: columns of the playing bank with content (preferring Genre Look
    /// columns), never the one already playing.
    public func dropColumn(_ action: DropAction) -> Int? {
        let content = show.columns(inBank: playingBank).filter { columnHasContent($0) }
        let looks = content.filter {
            (show.columnLooks.indices.contains($0) && show.columnLooks[$0] != nil)
                || (show.columnFX.indices.contains($0) && show.columnFX[$0] != nil)
        }
        let current = lastTriggeredColumn
        var pool = looks.contains { $0 != current } ? looks : content
        switch action {
        case .none:
            return nil
        case .nextColumn:
            guard !pool.isEmpty else { return nil }
            let start = current ?? -1
            return pool.first { $0 > start } ?? pool.first
        case .randomColumn:
            if pool.count > 1, let current { pool.removeAll { $0 == current } }
            guard !pool.isEmpty else { return nil }
            return pool[min(max(randomIndex(pool.count), 0), pool.count - 1)]
        }
    }

    // MARK: - Render events

    public func handle(_ event: RenderEvent) {
        switch event {
        case .fullscreenExited(let id):
            updateScreen(id: id) { $0.fullscreen = false }
        case .outputWindowClosed(let id):
            updateScreen(id: id) { $0.enabled = false }
        case .displaysChanged:
            refreshDisplays()
        case .fullscreenToggleRequested(let id):
            toggleFullscreen(screenID: id)
        }
    }

    // MARK: - Audio / tempo

    public func startAudio() {
        refreshInputDevices()
        audio.start(show.audio)
        pollAudio()
    }

    public func stopAudio() {
        audio.stop()
        pollAudio()
    }

    public var isAudioRunning: Bool {
        meter.status.state == .running || meter.status.state == .starting
    }

    public func tapTempo() { audio.tapTempo() }
    public func doubleTempo() { audio.doubleTempo() }
    public func halveTempo() { audio.halveTempo() }
    public func nudge(beats: Double) { audio.nudge(beats: beats) }
    public func toggleLock() {
        let locked = !audio.frames.latest().locked
        audio.setLocked(locked)
        meter.locked = locked
    }
    public func resyncDownbeat() { audio.resyncDownbeat() }

    // MARK: - FX

    public func flash() { render.flash() }

    public func toggleBlackout() { show.fx.blackout.toggle() }

    /// Applies an FX preset, keeping the operator's master brightness and blackout state.
    public func applyFXPreset(_ preset: FXPreset) {
        var fx = preset.fx
        fx.brightness = show.fx.brightness
        fx.blackout = show.fx.blackout
        show.fx = fx
    }

    /// The preset whose settings match the current FX (ignoring brightness/blackout).
    public var matchingFXPresetName: String? {
        var cur = show.fx
        cur.brightness = 1; cur.blackout = false
        return FXPreset.all.first { p in
            var f = p.fx; f.brightness = 1; f.blackout = false
            return f == cur
        }?.name
    }

    // MARK: - Autopilot (Auto VJ, see AutoVJ.swift)

    /// "Step now": an immediate Auto VJ clip + FX change.
    public func autopilotStep() { autoVJStep(frame: audio.frames.latest()) }

    /// Feeds a bar index to Auto VJ (the timer does this every tick). Public for tests.
    public func autopilotTick(barIndex: Int) { autoVJTick(barIndex: barIndex, frame: audio.frames.latest()) }

    // MARK: - Timer

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        tickCount &+= 1
        pollAudio()
        if tickCount % 15 == 0 {
            let stats = render.stats
            if stats != meter.renderStats { meter.renderStats = stats }
        }
        let frame = audio.frames.latest()
        let barIdx = Int(frame.clock.bar(at: HostClock.now()).rounded(.down))
        if barIdx != play.barIndex {
            play.barIndex = barIdx
            refreshPlayState()
        }
        dynamicsTick(frame: frame, now: HostClock.now())
        autoVJTick(barIndex: barIdx, frame: frame)
    }

    private func pollAudio() {
        let st = audio.status
        if st != meter.status { meter.status = st }
        let f = audio.frames.latest()
        var ts = audio.tempoSourceStatus
        // LOCK set while the audio drove: the source is ignored just the same, but its clock still says searching.
        if f.locked, ts.kind != .audio, ts.clock == .searching { ts.clock = .locked }
        if ts != meter.tempoSource { meter.tempoSource = ts }
        if f.locked != meter.locked { meter.locked = f.locked }
        if f.hasSignal != meter.hasSignal { meter.hasSignal = f.hasSignal }
        if f.hasTempo != meter.hasTempo { meter.hasTempo = f.hasTempo }
    }

    func refreshPlayState() {
        let bar = currentBar()
        let cols = show.layers.enumerated().map { Playback.effectiveColumn(layer: $1, layerIndex: $0, bar: bar) }
        if cols != play.effectiveColumns { play.effectiveColumns = cols }
    }

    // MARK: - Keyboard

    private func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let ev = event
            let consumed = MainActor.assumeIsolated { self?.handleKeyDown(ev) ?? false }
            return consumed ? nil : event
        }
    }

    /// Returns true if the event was consumed.
    public func handleKeyDown(_ event: NSEvent) -> Bool {
        // Never steal keys from text editing, modal dialogs or open/save panels.
        if NSApp.modalWindow != nil || event.window is NSPanel { return false }
        let responder = event.window?.firstResponder ?? NSApp.keyWindow?.firstResponder
        if responder is NSText { return false }
        // Esc while any output is fullscreen: exit them all (works from the control window too).
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option]).isEmpty, anyFullscreen {
            exitAllFullscreen()
            return true
        }
        if handleMappingKey(event) { return true }
        if stageEditorOpen, mappingEditor == nil, let id = selectedStageScreenID,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let dir = StageNudge(keyCode: event.keyCode) {
            nudgeStageRegion(screenID: id, dx: dir.dx, dy: dir.dy, large: event.modifierFlags.contains(.shift))
            return true
        }
        guard let cmd = KeyCommand.map(characters: event.charactersIgnoringModifiers,
                                       keyCode: event.keyCode,
                                       modifiers: event.modifierFlags) else { return false }
        if event.isARepeat { return true }   // swallow auto-repeat (no machine-gun flashes)
        perform(cmd)
        return true
    }

    public func perform(_ cmd: KeyCommand) {
        switch cmd {
        case .triggerColumn(let slot): triggerColumn(bank: show.visibleBank, slot: slot)
        case .tap: tapTempo()
        case .flash: flash()
        case .toggleBlackout: toggleBlackout()
        case .resync: resyncDownbeat()
        case .removeSelectedClip: removeSelectedClip()
        }
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisplays() }
        })
        observers.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.phone.shutdown(); self?.autosaveNow(); self?.library.saveNow(); self?.audio.shutdown() }
        })
    }

    // MARK: - Files

    public func newShow() {
        var s = Show.makeDefault()
        s.audio = show.audio        // keep the audio routing of this machine
        s.safety = show.safety
        resetScreenSetup()
        replaceShow(s)
        documentURL = nil
    }

    public func saveShow(to url: URL) throws {
        // The show takes the file's name.
        var s = show
        s.name = url.deletingPathExtension().lastPathComponent
        let data = try ShowFile.encode(s)
        try data.write(to: url, options: .atomic)
        documentURL = url
        if show.name != s.name { show.name = s.name }
    }

    public func loadShow(from url: URL) throws {
        let data = try Data(contentsOf: url)
        var s = try ShowFile.decode(data)
        let bar = currentBar()
        for i in s.layers.indices { s.layers[i].triggerBar = bar; s.layers[i].triggerSerial &+= 1 }
        resetScreenSetup()
        replaceShow(s)
        documentURL = url
        refreshDisplays()
    }

    /// Swaps in another show and forgets what the old one was playing.
    private func replaceShow(_ s: Show) {
        lastTriggeredBank = nil
        lastTriggeredColumn = nil
        lastAutoClipColumn = nil
        lastAutopilotColumn = nil
        autoBypassOriginal = [:]
        show = s
        selectedLayer = 0
        selectedCell = CellRef(layer: 0, bank: s.visibleBank, slot: 0)
    }

    public var windowTitle: String { "PulseDeck — \(showTitle)" }

    /// The open document's name, or the show's own name before it is saved.
    var showTitle: String { documentURL?.deletingPathExtension().lastPathComponent ?? show.name }

    // MARK: Panels (UI)

    public func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.showContentType, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Open a PulseDeck show"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try loadShow(from: url) } catch { lastError = "Could not open “\(url.lastPathComponent)”: \(error.localizedDescription)" }
    }

    public func save() {
        if let documentURL { saveCatching(to: documentURL) } else { presentSavePanel() }
    }

    public func presentSavePanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.showContentType]
        panel.nameFieldStringValue = (documentURL?.deletingPathExtension().lastPathComponent ?? show.name) + ".\(Self.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != Self.fileExtension { url.appendPathExtension(Self.fileExtension) }
        saveCatching(to: url)
    }

    private func saveCatching(to url: URL) {
        do { try saveShow(to: url) } catch { lastError = "Could not save “\(url.lastPathComponent)”: \(error.localizedDescription)" }
    }

    public func confirmNewShow() {
        let alert = NSAlert()
        alert.messageText = "Start a new show?"
        alert.informativeText = "The current grid, FX and screens will be replaced. Save first if you want to keep them."
        alert.addButton(withTitle: "New Show")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { newShow() }
    }

    public func chooseAudioFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an audio file to analyse"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        show.audio.file = MediaRef(url: url)
        show.audio.source = .file
    }

    public func chooseMediaFiles(for ref: CellRef) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose videos or images"
        guard panel.runModal() == .OK else { return }
        dropFiles(panel.urls, at: ref)
    }

    // MARK: - Autosave

    func scheduleAutosave() {
        guard autosaveEnabled, bootstrapped, !suppressAutosave else { return }
        autosaveTask?.cancel()
        let delay = autosaveDelay
        autosaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.writeAutosaveInBackground()
        }
    }

    @ObservationIgnored private var suppressAutosave = false
    private func withoutAutosave(_ body: () -> Void) {
        suppressAutosave = true
        body()
        suppressAutosave = false
    }

    private func writeAutosaveInBackground() {
        let url = autosaveURL, show = self.show
        autosaveQueue.async {
            if let data = try? ShowFile.encode(show) { try? ShowFile.writeAtomically(data, to: url) }
        }
    }

    /// Synchronous autosave (app termination).
    public func autosaveNow() {
        guard autosaveEnabled, bootstrapped else { return }
        autosaveTask?.cancel()
        let url = autosaveURL, show = self.show
        autosaveQueue.sync {
            if let data = try? ShowFile.encode(show) { try? ShowFile.writeAtomically(data, to: url) }
        }
    }

    private func restoreAutosave() -> Show {
        let url = autosaveURL
        guard FileManager.default.fileExists(atPath: url.path) else { return Show.makeDefault() }
        do {
            let data = try Data(contentsOf: url)
            let show = try ShowFile.decode(data)
            ShowFile.keepCopyFromBeforeBanks(url, data: data)
            return show
        } catch {
            let backup = ShowFile.backupUnreadable(url)
            autosaveRecoveryNote = "The autosaved show could not be read (\(error.localizedDescription)). "
                + (backup.map { "A copy was kept at \($0.path). " } ?? "") + "Starting from the default show."
            lastError = autosaveRecoveryNote
            return Show.makeDefault()
        }
    }
}

// MARK: - Show file format

public enum ShowFile {
    public static func encode(_ show: Show) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(show)
    }

    /// Decodes and normalizes a show; refreshes media paths from bookmarks.
    public static func decode(_ data: Data) throws -> Show {
        var show = try JSONDecoder().decode(Show.self, from: data).normalized()
        for l in show.layers.indices {
            for c in show.layers[l].cells.indices {
                guard var clip = show.layers[l].cells[c] else { continue }
                switch clip.content {
                case .video(let ref): clip.content = .video(refreshed(ref))
                case .image(let ref): clip.content = .image(refreshed(ref))
                case .generator: break
                }
                show.layers[l].cells[c] = clip
            }
        }
        if let f = show.audio.file { show.audio.file = refreshed(f) }
        return show
    }

    /// If the bookmark resolves somewhere else (file moved/renamed), update the path.
    static func refreshed(_ ref: MediaRef) -> MediaRef {
        guard ref.bookmark != nil else { return ref }
        let url = ref.resolveURL()
        guard url.path != ref.path else { return ref }
        var r = ref
        r.path = url.path
        return r
    }

    public static func writeAtomically(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// A show saved before PulseDeck had banks: keeps the original once, because older versions
    /// read only the first bank of what this version saves.
    static func keepCopyFromBeforeBanks(_ url: URL, data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["banks"] == nil else { return }
        let name = url.deletingPathExtension().lastPathComponent + "-before-banks.\(url.pathExtension)"
        try? FileManager.default.copyItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
    }

    /// Copies an unreadable file aside so it is never silently overwritten.
    @discardableResult
    static func backupUnreadable(_ url: URL) -> URL? {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let name = url.deletingPathExtension().lastPathComponent + "-unreadable-\(fmt.string(from: Date())).\(url.pathExtension)"
        let dst = url.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.copyItem(at: url, to: dst)
            return dst
        } catch {
            return nil
        }
    }
}

// MARK: - Keyboard mapping

public enum KeyCommand: Equatable, Sendable {
    /// Position in the visible bank, 0...7.
    case triggerColumn(Int)
    case tap
    case flash
    case toggleBlackout
    case resync
    /// Delete / ⌦: remove the clip in the selected cell.
    case removeSelectedClip

    /// Pure key → command mapping. Returns nil for keys PulseDeck does not
    /// handle (Esc and anything with ⌘/⌃/⌥ pass through).
    public static func map(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyCommand? {
        let mods = modifiers.intersection([.command, .control, .option])
        guard mods.isEmpty else { return nil }
        if keyCode == 53 { return nil }        // Esc
        if keyCode == 49 { return .resync }    // Space
        if keyCode == 51 || keyCode == 117 { return .removeSelectedClip }   // Delete, forward delete
        guard let ch = characters?.lowercased(), ch.count == 1 else { return nil }
        switch ch {
        case "1", "2", "3", "4", "5", "6", "7", "8":
            return .triggerColumn(Int(ch)! - 1)
        case "t": return .tap
        case "f": return .flash
        case "b": return .toggleBlackout
        case " ": return .resync
        default: return nil
        }
    }
}

/// Arrow-key directions for nudging stage regions.
struct StageNudge {
    let dx: Double, dy: Double
    init?(keyCode: UInt16) {
        switch keyCode {
        case 123: (dx, dy) = (-1, 0)
        case 124: (dx, dy) = (1, 0)
        case 125: (dx, dy) = (0, 1)
        case 126: (dx, dy) = (0, -1)
        default: return nil
        }
    }
}
