import XCTest
import SwiftUI
import AppKit
@testable import PulseUI
@testable import PulseCore

/// Uses the mock engines and a temporary folder; `bootstrap()` is never called, so the user's files stay untouched.
@MainActor
final class ScreenSetupTests: XCTestCase {
    // MARK: Helpers

    private func makeModel(folder: URL? = nil) throws -> (AppModel, MockRenderEngine) {
        let dir = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("PulseDeckTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if folder == nil { addTeardownBlock { try? FileManager.default.removeItem(at: dir) } }
        let render = MockRenderEngine()
        let model = AppModel(audio: MockAudioEngine(), render: render)
        model.autosaveURL = dir.appendingPathComponent("autosave.json")
        return (model, render)
    }

    private func display(_ id: UInt32, _ name: String, uuid: String, x: Double = 0, mm: (Double, Double)? = nil) -> DisplayInfo {
        DisplayInfo(id: id, name: name, frame: CGRect(x: x, y: 0, width: 1920, height: 1080), pixelWidth: 1920, pixelHeight: 1080,
                    isMain: id == 1, uuid: uuid, panelSize: mm.map { PhysicalSize(widthMM: $0.0, heightMM: $0.1) })
    }

    private func useTwoScreens(_ model: AppModel, _ displays: [DisplayInfo]) {
        var a = ScreenConfig(name: "Left", width: 1920, height: 1080), b = ScreenConfig(name: "Right", width: 1920, height: 1080)
        if displays.count > 0 { a.assign(display: displays[0]) }
        if displays.count > 1 { b.assign(display: displays[1]) }
        model.show.screens = [a, b]
    }

    // MARK: Identify

    func testIdentifyReachesTheRendererButNotTheShowFile() throws {
        let (model, render) = try makeModel()
        useTwoScreens(model, [])
        let ids = model.show.screens.map(\.id), before = try ShowFile.encode(model.show)
        model.setIdentifyAll(true)
        XCTAssertTrue(render.testPattern.all)
        XCTAssertEqual(try ShowFile.encode(model.show), before)
        model.toggleIdentify(screenID: ids[0])
        XCTAssertEqual(render.testPattern.screens, [ids[1]])
        model.removeScreen(id: ids[1])
        XCTAssertFalse(render.testPattern.isOn)
        XCTAssertEqual(model.screenNumber(ids[0]), 1)
        XCTAssertNil(model.screenNumber(ids[1]))
    }

    func testNewAndOpenedShowsStartWithoutThePattern() throws {
        let (model, render) = try makeModel()
        model.setIdentifyAll(true)
        model.newShow()
        XCTAssertFalse(render.testPattern.isOn)
        let url = model.autosaveURL.deletingLastPathComponent().appendingPathComponent("a.\(AppModel.fileExtension)")
        model.setIdentifyAll(true)
        try model.saveShow(to: url)
        try model.loadShow(from: url)
        XCTAssertFalse(render.testPattern.isOn)
    }

    // MARK: Real-world size

    func testMatchUsesReportedAndTypedSizes() throws {
        let (model, _) = try makeModel()
        // Same resolution, the right one twice as large.
        let displays = [display(1, "Small", uuid: "S", mm: (600, 337.5)), display(2, "Big", uuid: "B", x: 1920)]
        useTwoScreens(model, displays)
        let right = model.show.screens[1].id
        model.setPhysicalSize(screenID: right, PhysicalSize(widthMM: 1200, heightMM: 675))
        model.show.stage.gapMM = 100
        model.matchRealWorldSize(displays: displays)
        let a = try XCTUnwrap(model.show.screens[0].stageRegion), b = try XCTUnwrap(model.show.screens[1].stageRegion)
        XCTAssertTrue(model.show.stage.enabled)
        XCTAssertEqual(a.width, 1920, accuracy: 1e-6); XCTAssertEqual(b.width, 3840, accuracy: 1e-6)
        XCTAssertEqual(b.x - (a.x + a.width), 320, accuracy: 1e-6)          // 100 mm at 3.2 px/mm
        XCTAssertEqual(model.stageNotice?.isWarning, false)
        XCTAssertTrue(model.canUndoStageChange)
        model.undoStageChange()
        XCTAssertNil(model.show.screens[0].stageRegion)
        XCTAssertFalse(model.show.stage.enabled)
        XCTAssertNil(model.stageNotice)
    }

    func testMatchWithoutAnySizeExplainsAndChangesNothing() throws {
        let (model, _) = try makeModel()
        useTwoScreens(model, [])
        let before = model.show
        model.matchRealWorldSize(displays: [])
        XCTAssertEqual(model.show, before)
        XCTAssertEqual(model.stageNotice?.isWarning, true)
        XCTAssertFalse(model.canUndoStageChange)
    }

    func testMissingSizeIsNamed() throws {
        let (model, _) = try makeModel()
        useTwoScreens(model, [])
        model.setPhysicalSize(screenID: model.show.screens[0].id, PhysicalSize(widthMM: 600, heightMM: 337.5))
        model.matchRealWorldSize(displays: [])
        XCTAssertEqual(model.stageNotice?.isWarning, true)
        XCTAssertTrue(model.stageNotice?.lines.contains { $0.contains("“Right”") } ?? false)
    }

    func testTypingOneSideFillsTheOther() throws {
        let (model, _) = try makeModel()
        useTwoScreens(model, [])
        let id = model.show.screens[0].id
        model.setPhysicalSide(screenID: id, width: true, mm: 1600)
        XCTAssertEqual(try XCTUnwrap(model.show.screens[0].physicalSize).heightMM, 900, accuracy: 1e-6)
        model.setPhysicalSide(screenID: id, width: false, mm: 950)
        XCTAssertEqual(model.show.screens[0].physicalSize, PhysicalSize(widthMM: 1600, heightMM: 950))
        model.setPhysicalSide(screenID: id, width: false, mm: 0)
        XCTAssertNil(model.show.screens[0].physicalSize)
    }

    func testUndoIsDroppedAfterAnotherEdit() throws {
        let (model, _) = try makeModel()
        useTwoScreens(model, [])
        model.setPhysicalSize(screenID: model.show.screens[0].id, PhysicalSize(widthMM: 600, heightMM: 337.5))
        model.matchRealWorldSize(displays: [])
        XCTAssertTrue(model.canUndoStageChange)
        model.show.fx.blackout = true                                       // unrelated: undo stays
        XCTAssertTrue(model.canUndoStageChange)
        model.show.stage.width += 1
        XCTAssertFalse(model.canUndoStageChange)
    }

    // MARK: Venue layouts

    func testVenueLayoutsAreSavedNextToTheAutosaveAndReloaded() throws {
        let (model, _) = try makeModel()
        let folder = model.autosaveURL.deletingLastPathComponent()
        let first = try XCTUnwrap(model.saveVenueLayout(name: "Club")), second = try XCTUnwrap(model.saveVenueLayout(name: "club"))
        XCTAssertEqual(model.venueLayouts.map(\.name), ["Club", "club 2"])
        XCTAssertEqual(model.currentVenueID, second)
        model.renameVenueLayout(id: second, to: " Arena ")
        model.renameVenueLayout(id: first, to: "  ")                         // ignored
        XCTAssertEqual(model.venueLayouts.map(\.name), ["Arena", "Club"])
        model.show.stage.width = 1234
        model.overwriteVenueLayout(id: first)
        model.deleteVenueLayout(id: second)

        let (other, _) = try makeModel(folder: folder)
        other.loadVenueLayouts()
        XCTAssertEqual(other.venueLayouts.map(\.name), ["Club"])
        XCTAssertEqual(other.venueLayouts.first?.id, first)
        XCTAssertEqual(other.venueLayouts.first?.stage.width, 1234)
        XCTAssertNil(other.lastError)
    }

    func testUnreadableLayoutsAreKeptAside() throws {
        let (model, _) = try makeModel()
        let folder = model.autosaveURL.deletingLastPathComponent()
        try Data("broken".utf8).write(to: model.venueLayoutsURL)
        model.loadVenueLayouts()
        XCTAssertEqual(model.venueLayouts, [])
        XCTAssertNotNil(model.lastError)
        XCTAssertNotNil(model.saveVenueLayout(name: "New"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("unreadable") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(kept[0]), encoding: .utf8), "broken")
    }

    func testFailedSaveKeepsTheList() throws {
        let (model, _) = try makeModel()
        let blocker = model.autosaveURL.deletingLastPathComponent().appendingPathComponent("file")
        try Data().write(to: blocker)
        model.autosaveURL = blocker.appendingPathComponent("autosave.json")   // a file where the folder should be
        XCTAssertNil(model.saveVenueLayout(name: "Club"))
        XCTAssertEqual(model.venueLayouts, [])
        XCTAssertNotNil(model.lastError)
    }

    func testApplyMovesOutputsNeverFullscreensAndCanBeUndone() throws {
        let (model, _) = try makeModel()
        let left = display(1, "Projector", uuid: "L"), right = display(2, "LED", uuid: "R", x: 1920), stranger = display(2, "Office", uuid: "X")
        useTwoScreens(model, [left, right])
        model.show.screens[1].fullscreen = true
        model.show.screens[1].stageRegion = StageRegion(x: 5, y: 6, width: 1920, height: 1080)
        let id = try XCTUnwrap(model.saveVenueLayout(name: "Club"))
        model.show.screens[1].stageRegion = nil
        let before = model.show

        // Everything there: position back, still fullscreen on its own display.
        XCTAssertEqual(model.applyVenueLayout(id: id, displays: [left, right])?.isExact, true)
        XCTAssertEqual(model.show.screens[1].stageRegion?.x, 5)
        XCTAssertTrue(model.show.screens[1].fullscreen)
        XCTAssertEqual(model.selectedStageScreenID, model.show.screens[1].id)
        model.undoStageChange()
        XCTAssertEqual(model.show, before)

        // The LED's id now belongs to another monitor.
        let report = try XCTUnwrap(model.applyVenueLayout(id: id, displays: [left, stranger]))
        XCTAssertEqual(report.missingDisplays.map(\.screen), ["Right"])
        XCTAssertFalse(model.show.screens[1].fullscreen)
        XCTAssertEqual(model.stageNotice?.isWarning, true)
        model.undoStageChange()
        XCTAssertFalse(model.show.screens[1].fullscreen)                     // undo does not open it either
    }

    // MARK: PNGs to look at

    /// Lays the views out in a window that is never shown. Needs an existing folder in `PULSE_RENDER_OUT`.
    func testWritePNGs() throws {
        guard let path = ProcessInfo.processInfo.environment["PULSE_RENDER_OUT"], !path.isEmpty else {
            throw XCTSkip("Set PULSE_RENDER_OUT to a folder to write PNGs")
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (model, _) = try makeModel()
        useTwoScreens(model, [])
        model.setPhysicalSize(screenID: model.show.screens[0].id, PhysicalSize(widthMM: 600, heightMM: 337.5))
        model.show.stage.setGap(between: model.show.screens[0].id, and: model.show.screens[1].id, mm: 80)
        model.saveVenueLayout(name: "Warehouse main room")
        model.saveVenueLayout(name: "Rooftop")
        model.matchRealWorldSize(displays: [])
        model.setIdentifyAll(true)
        model.expandedScreenID = model.show.screens[0].id
        try write(StageEditorView(model: model), CGSize(width: 1500, height: 1300), "ui-stage-editor", dir)
        try write(StageEditorView(model: model), CGSize(width: 1000, height: 700), "ui-stage-editor-narrow", dir)
        try write(ScreensPanel(model: model).padding(12), CGSize(width: 380, height: 1300), "ui-screens-panel", dir)
        try write(VenueLayoutsPanel(model: model).padding(12), CGSize(width: 364, height: 260), "ui-venue-layouts", dir)
    }

    private func write(_ view: some View, _ size: CGSize, _ name: String, _ dir: URL) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top)
            .background(Theme.background).environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }
}
