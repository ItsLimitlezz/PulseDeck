import Foundation
import PulseCore

/// Outcome of a screen-setup action, shown until dismissed or replaced.
public struct StageNotice: Equatable, Sendable {
    public var title: String
    public var lines: [String]
    public var isWarning: Bool
}

/// Screens and stage as they were, for one step of undo.
struct StageSnapshot: Equatable {
    var screens: [ScreenConfig]
    var stage: StageSettings
    var venueID: UUID?
}

// MARK: - Identify

extension AppModel {
    public func setIdentifyAll(_ on: Bool) { testPattern.setAll(on) }
    public func toggleIdentify(screenID: UUID) { testPattern.toggle(screenID, of: show.screens.map(\.id)) }

    /// 1-based number of an output, the one its test pattern shows.
    public func screenNumber(_ id: UUID) -> Int? { show.screens.firstIndex { $0.id == id }.map { $0 + 1 } }

    /// A new or opened show starts without pattern, mapping editor, notice or undo.
    func resetScreenSetup() {
        closeMappingEditor()
        testPattern.setAll(false)
        stageNotice = nil
        stageUndo = nil
        currentVenueID = nil
    }

    public var canUndoStageChange: Bool { stageUndo != nil }

    public func undoStageChange() {
        guard let old = stageUndo else { return }
        var s = show
        // Never bring back a fullscreen output that has been closed since.
        let full = Set(s.screens.filter(\.fullscreen).map(\.id))
        s.screens = old.screens
        for i in s.screens.indices where !full.contains(s.screens[i].id) { s.screens[i].fullscreen = false }
        s.stage = old.stage
        show = s
        stageUndo = nil
        stageNotice = nil
        currentVenueID = old.venueID
    }

    public func dismissStageNotice() { stageNotice = nil }

    private func changeStage(to new: Show, notice: StageNotice) {
        let old = StageSnapshot(screens: show.screens, stage: show.stage, venueID: currentVenueID)
        show = new
        stageUndo = show.screens == old.screens && show.stage == old.stage ? nil : old   // after `show`: its didSet clears it
        stageNotice = notice
        if let sel = selectedStageScreenID, show.screens.contains(where: { $0.id == sel && $0.stageRegion != nil }) { return }
        selectedStageScreenID = show.screens.first { $0.stageRegion != nil }?.id
    }
}

// MARK: - Real-world size

extension AppModel {
    /// Sets an output's picture size (nil or nonsense = use what the display reports).
    public func setPhysicalSize(screenID: UUID, _ size: PhysicalSize?) {
        updateScreen(id: screenID) { $0.physicalSize = size?.isValid == true ? size : nil }
    }

    /// Changes one side. An unknown other side follows from the resolution.
    public func setPhysicalSide(screenID: UUID, width: Bool, mm: Double?) {
        guard let screen = show.screens.first(where: { $0.id == screenID }) else { return }
        guard let mm, mm.isFinite, mm > 0 else { return setPhysicalSize(screenID: screenID, nil) }
        let value = min(mm, 1_000_000)
        var size = screen.realWorldSize(displays: displays)?.size
            ?? (width ? PhysicalSize(widthMM: value, heightMM: value / screen.aspect) : PhysicalSize(widthMM: value * screen.aspect, heightMM: value))
        // The field also reports its unchanged (rounded) value when it loses focus.
        if screen.physicalSize == nil, screen.realWorldSize(displays: displays) != nil,
           abs((width ? size.widthMM : size.heightMM) - value) < 0.06 { return }
        if width { size.widthMM = value } else { size.heightMM = value }
        setPhysicalSize(screenID: screenID, size)
    }

    /// Screens on the stage plus outputs that are on but not mapped yet, in their current arrangement: the stage
    /// regions, or the macOS display arrangement when nothing is mapped.
    func realWorldItems(displays list: [DisplayInfo]) -> [RealWorldLayout.Item] {
        let screens = show.screens.filter { $0.enabled || $0.stageRegion != nil }
        var regions: [UUID: StageRegion] = [:]
        for s in screens { regions[s.id] = s.stageRegion }
        if regions.isEmpty {
            regions = Self.displayArrangement(screens, displays: list)
        } else {
            var right = regions.values.flatMap(\.corners).map(\.x).max() ?? 0
            for s in screens where regions[s.id] == nil {
                let r = StageLayout.defaultRegion(for: s, at: CGPoint(x: right, y: 0))
                regions[s.id] = r
                right += r.width
            }
        }
        return screens.compactMap { s in
            guard let region = regions[s.id] else { return nil }
            let px = s.contentPixelSize
            return RealWorldLayout.Item(id: s.id, pixelWidth: px.width, pixelHeight: px.height, region: region,
                                        size: s.realWorldSize(displays: list)?.size)
        }
    }

    /// Lays the stage out so things keep their physical size from screen to screen (see `RealWorldLayout`).
    public func matchRealWorldSize(displays override: [DisplayInfo]? = nil) {
        let list = override ?? displays
        let items = realWorldItems(displays: list)
        guard !items.isEmpty else { return }
        guard let r = RealWorldLayout.arrange(items, stage: show.stage) else {
            stageNotice = StageNotice(title: "No screen has a size yet",
                                      lines: ["None of these displays reports one. Measure the picture and type its width and height in for at least one screen."],
                                      isWarning: true)
            return
        }
        var s = show
        for i in s.screens.indices { if let region = r.regions[s.screens[i].id] { s.screens[i].stageRegion = region } }
        s.stage.width = r.width
        s.stage.height = r.height
        s.stage.enabled = true

        var lines = ["One metre is \(Int((r.pixelsPerMM * 1000).rounded())) stage pixels on every screen."]
        if !r.assumed.isEmpty {
            let names = r.assumed.compactMap { id in show.screens.first { $0.id == id }.map { "“\($0.name)”" } }.joined(separator: ", ")
            lines.append("No size for \(names): assumed the same pixel density as the others. Type the real size in and match again.")
        }
        if r.limitedByCanvas { lines.append("The canvas is at its \(StageSettings.maxSide) px limit, so the sharpest screens run below their full resolution.") }
        if r.conflicts { lines.append("Some screens end up closer than their gap. Check the sizes and gaps, or move them by hand.") }
        changeStage(to: s, notice: StageNotice(title: "Matched to real-world size", lines: lines,
                                               isWarning: !r.assumed.isEmpty || r.conflicts))
    }

    /// Width / height a region keeps while it is resized: its own shape once it follows the real size, else the screen's.
    func lockedAspect(of screen: ScreenConfig, region: StageRegion) -> Double {
        let px = screen.contentPixelSize, shape = region.width / max(region.height, 1)
        if let s = screen.realWorldSize(displays: displays)?.size, abs(shape / (s.widthMM / s.heightMM) - 1) < 0.005 { return shape }
        return Double(px.width) / Double(max(px.height, 1))
    }
}

// MARK: - Venue layouts

extension AppModel {
    /// Next to the autosave, so tests and acceptance runs that move it never touch the user's layouts.
    public var venueLayoutsURL: URL { autosaveURL.deletingLastPathComponent().appendingPathComponent(VenueLayoutFile.fileName) }

    func loadVenueLayouts() {
        let url = venueLayoutsURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            venueLayouts = Self.sorted(try VenueLayoutFile.decode(Data(contentsOf: url)))
        } catch {
            let backup = ShowFile.backupUnreadable(url)
            let text = "The saved venue layouts could not be read (\(error.localizedDescription))."
                + (backup.map { " A copy was kept at \($0.path)." } ?? "")
            lastError = [lastError, text].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    /// Saves the current screens and stage under `name` (made unique).
    @discardableResult
    public func saveVenueLayout(name: String) -> UUID? {
        let v = VenueLayout(name: venueLayouts.freeName(name), show: show)
        guard store(venueLayouts + [v]) else { return nil }
        currentVenueID = v.id
        return v.id
    }

    /// Replaces a layout's contents with the current setup, keeping its name.
    public func overwriteVenueLayout(id: UUID) {
        guard let old = venueLayouts.first(where: { $0.id == id }) else { return }
        let new = VenueLayout(name: old.name, show: show, id: id)
        if store(venueLayouts.map { $0.id == id ? new : $0 }) { currentVenueID = id }
    }

    public func renameVenueLayout(id: UUID, to name: String) {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let free = venueLayouts.freeName(name, except: id)
        store(venueLayouts.map { v in
            var v = v
            if v.id == id { v.name = free }
            return v
        })
    }

    public func deleteVenueLayout(id: UUID) {
        if store(venueLayouts.filter { $0.id != id }), currentVenueID == id { currentVenueID = nil }
    }

    /// Puts the outputs where the layout has them and reports what did not match. Never makes anything fullscreen.
    @discardableResult
    public func applyVenueLayout(id: UUID, displays override: [DisplayInfo]? = nil) -> VenueApplyReport? {
        guard let v = venueLayouts.first(where: { $0.id == id }) else { return nil }
        if override == nil { refreshDisplays() }
        let (new, report) = v.apply(to: show, displays: override ?? displays)
        changeStage(to: new, notice: StageNotice(title: "Applied “\(v.name)”",
                                                 lines: report.messages.isEmpty ? ["Every screen and display was found."] : report.messages,
                                                 isWarning: !report.isExact))
        currentVenueID = id
        return report
    }

    /// Writes the file first; the list only changes when that worked.
    @discardableResult
    private func store(_ layouts: [VenueLayout]) -> Bool {
        let list = Self.sorted(layouts)
        do {
            try ShowFile.writeAtomically(VenueLayoutFile.encode(list), to: venueLayoutsURL)
            venueLayouts = list
            return true
        } catch {
            lastError = "Could not save the venue layouts: \(error.localizedDescription)"
            return false
        }
    }

    private static func sorted(_ layouts: [VenueLayout]) -> [VenueLayout] {
        layouts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
