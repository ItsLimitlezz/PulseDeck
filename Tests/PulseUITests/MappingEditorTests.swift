import XCTest
import AppKit
@testable import PulseUI
@testable import PulseCore

/// Uses the mock engines and a temporary folder; `bootstrap()` is never called, so the user's files stay untouched.
@MainActor
final class MappingEditorTests: XCTestCase {
    private func makeModel() throws -> (AppModel, MockRenderEngine, UUID) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PulseDeckTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let render = MockRenderEngine(), model = AppModel(audio: MockAudioEngine(), render: render)
        model.autosaveURL = dir.appendingPathComponent("autosave.json")
        model.show.screens = [ScreenConfig(name: "A", width: 1000, height: 500), ScreenConfig(name: "B", width: 800, height: 600)]
        return (model, render, model.show.screens[0].id)
    }

    private func surface(_ m: AppModel, _ i: Int = 0) throws -> MappingSurface { try XCTUnwrap(m.show.screens[0].projection?.surfaces[i]) }

    private func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    func testOpeningShowsNothingAndClosingEndsEveryAid() throws {
        let (model, render, id) = try makeModel()
        let before = model.show
        model.previewScreenID = model.show.screens[1].id
        model.openMappingEditor(screenID: id)
        XCTAssertEqual(render.alignment?.screen, id)
        XCTAssertEqual(render.alignment?.isVisible, false)
        XCTAssertEqual(render.previewScreenID, id)
        XCTAssertEqual(model.show, before)
        model.mappingEditor?.showsOutline = true
        model.mappingEditor?.showsPattern = true
        XCTAssertEqual(render.alignment?.isVisible, true)
        XCTAssertEqual(model.show, before, "aids are never part of the show")
        model.closeMappingEditor()
        XCTAssertNil(render.alignment)
        XCTAssertFalse(model.stageEditorOpen)
        XCTAssertEqual(model.previewScreenID, model.show.screens[1].id)
    }

    func testEveryWayOutEndsTheAids() throws {
        let (model, render, id) = try makeModel()
        func open() { model.openMappingEditor(screenID: id); model.mappingEditor?.helper = .gray }
        open()
        model.stageEditorOpen = false                       // the menu's Stage Editor item
        XCTAssertNil(render.alignment); XCTAssertNotEqual(model.previewScreenID, AppModel.stagePreviewID)
        open()
        model.newShow()
        XCTAssertNil(render.alignment); XCTAssertNil(model.mappingEditor)
        model.show.screens = [ScreenConfig(name: "A", width: 100, height: 100), ScreenConfig(name: "B", width: 100, height: 100)]
        let gone = model.show.screens[0].id
        model.openMappingEditor(screenID: gone)
        model.mappingEditor?.showsPattern = true
        model.removeScreen(id: gone)
        XCTAssertNil(render.alignment)
        XCTAssertEqual(model.previewScreenID, model.show.screens[0].id)
    }

    func testFromTheStageEditorItGoesBackThere() throws {
        let (model, _, id) = try makeModel()
        model.stageEditorOpen = true
        model.openMappingEditor(screenID: id)
        model.openMappingEditor(screenID: model.show.screens[1].id)
        model.closeMappingEditor()
        XCTAssertTrue(model.stageEditorOpen)
        XCTAssertEqual(model.previewScreenID, AppModel.stagePreviewID)
    }

    func testAddSelectDuplicateRemoveAndUndo() throws {
        let (model, _, id) = try makeModel()
        model.openMappingEditor(screenID: id)
        model.addMappingSurface()
        let first = try surface(model)
        XCTAssertEqual(first.corners, PinQuad.full)
        XCTAssertEqual(model.mappingEditor?.surface, first.id)
        model.duplicateMappingSurface(first.id)
        XCTAssertEqual(model.show.screens[0].projection?.surfaces.count, 2)
        XCTAssertNotEqual(try surface(model, 1).id, first.id)
        XCTAssertEqual(model.mappingEditor?.surface, try surface(model, 1).id)
        model.moveMappingSurface(first.id, by: 1)
        XCTAssertEqual(try surface(model, 1).id, first.id)
        model.removeMappingSurface(first.id)
        model.removeMappingSurface(try surface(model).id)
        XCTAssertNil(model.show.screens[0].projection, "no surfaces = no mapping at all")
        XCTAssertNil(model.mappingEditor?.surface)
        for _ in 0..<5 { model.undoMapping() }
        XCTAssertNil(model.show.screens[0].projection)
        XCTAssertFalse(model.canUndoMapping)
        model.redoMapping()
        XCTAssertEqual(try surface(model), first)
        model.addMappingSurface()
        XCTAssertFalse(model.canRedoMapping)
    }

    func testNudgingMovesByPixelsAndIsOneUndoStep() throws {
        let (model, _, id) = try makeModel()
        model.openMappingEditor(screenID: id)
        model.addMappingSurface()
        let s = try surface(model)
        model.selectMapping(surface: s.id, handle: .corner(2))
        XCTAssertTrue(model.handleMappingKey(try key(123)))                      // left
        XCTAssertTrue(model.handleMappingKey(try key(126, "", .shift)))          // up, 10 px
        XCTAssertEqual(Double(try surface(model).corners[2].x), 0.999, accuracy: 1e-9)
        XCTAssertEqual(Double(try surface(model).corners[2].y), 0.98, accuracy: 1e-9)
        XCTAssertTrue(model.handleMappingKey(try key(6, "z", .command)))
        XCTAssertEqual(try surface(model).corners, PinQuad.full)
        XCTAssertTrue(model.handleMappingKey(try key(6, "Z", [.command, .shift])))
        XCTAssertEqual(Double(try surface(model).corners[2].x), 0.999, accuracy: 1e-9)
        model.selectMapping(surface: s.id)
        model.nudgeMapping(dx: 1, dy: 0)                                          // no point: the whole surface
        XCTAssertEqual(Double(try surface(model).corners[0].x), 0.001, accuracy: 1e-9)
    }

    func testKeysTabDeleteAndTheRest() throws {
        let (model, _, id) = try makeModel()
        XCTAssertFalse(model.handleMappingKey(try key(51)))                      // closed: not ours
        model.openMappingEditor(screenID: id)
        model.addMappingSurface()
        XCTAssertTrue(model.handleMappingKey(try key(48)))
        XCTAssertEqual(model.mappingEditor?.handle, .corner(0))
        XCTAssertTrue(model.handleMappingKey(try key(48, "", .shift)))
        XCTAssertEqual(model.mappingEditor?.handle, .corner(3))
        let show = model.show
        XCTAssertTrue(model.handleMappingKey(try key(51)))                       // never deletes a clip or a corner
        XCTAssertEqual(model.show, show)
        model.addMappingMask(ellipse: false)
        let mask = try XCTUnwrap(model.mappingMask)
        model.editSurface { _ = $0.insertMaskPoint(mask: mask.id, near: CGPoint(x: 0.75, y: 0.5)) }
        model.selectMapping(surface: try surface(model).id, mask: mask.id, handle: .mask(mask.id, 2))
        XCTAssertTrue(model.handleMappingKey(try key(51)))
        XCTAssertEqual(try surface(model).masks[0].points, mask.points)
        model.handleMappingKeyTwice(try key(51))
        XCTAssertEqual(try surface(model).masks[0].points.count, 3, "a mask keeps three points")
        XCTAssertFalse(model.handleMappingKey(try key(49, " ")))                 // tap tempo still works
    }

    func testChangesFromElsewhereDropUndoAndStaleSelections() throws {
        let (model, _, id) = try makeModel()
        model.openMappingEditor(screenID: id)
        model.addMappingSurface()
        model.editSurface { $0.mesh = WarpMesh(columns: 4, rows: 4) }
        model.selectMapping(surface: try surface(model).id, handle: .mesh(column: 3, row: 1))
        model.editSurface { $0.mesh = WarpMesh(columns: 3, rows: 3) }
        XCTAssertNil(model.mappingEditor?.handle)
        XCTAssertTrue(model.canUndoMapping)
        model.show.fx.brightness = 0.5                                            // unrelated
        model.updateScreen(id: id) { $0.name = "Renamed" }
        XCTAssertTrue(model.canUndoMapping)
        model.updateScreen(id: id) { $0.projection = nil }                        // for example a venue layout
        XCTAssertFalse(model.canUndoMapping)
        XCTAssertNil(model.mappingEditor?.surface)
    }

    func testBlendFromTheStage() throws {
        let (model, _, id) = try makeModel()
        model.show.screens[0].stageRegion = StageRegion(x: 0, y: 0, width: 1000, height: 500)
        model.show.screens[1].stageRegion = StageRegion(x: 900, y: 0, width: 1000, height: 500)
        model.show.stage.enabled = true
        model.openMappingEditor(screenID: id)
        model.addMappingSurface()
        model.matchStageOverlap()
        XCTAssertEqual(try surface(model).blend.right, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try surface(model).blend.left, 0)
    }

    func testSnapping() {
        var a = MappingSurface(name: "A"), b = MappingSurface(name: "B")
        a.corners = PinQuad.full.map { CGPoint(x: 0.1 + $0.x * 0.3, y: 0.2 + $0.y * 0.3) }
        b.corners = PinQuad.full.map { CGPoint(x: 0.6 + $0.x * 0.3, y: 0.2 + $0.y * 0.3) }
        var m = ProjectionMapping()
        m.surfaces = [a, b]
        let t = MappingSnap.targets(m, surface: a.id, corner: nil)
        XCTAssertEqual(t.xs.count, 6)
        XCTAssertEqual(MappingSnap.targets(m, surface: a.id, corner: 1).xs.count, 9)
        let hit = MappingSnap.best([0.11, 0.595], t.xs, threshold: 0.01)
        XCTAssertEqual(hit?.target ?? 0, 0.6, accuracy: 1e-9); XCTAssertEqual(hit?.delta ?? 0, 0.005, accuracy: 1e-9)
        XCTAssertNil(MappingSnap.best([0.5], t.xs, threshold: 0.01))
    }
}

private extension AppModel {
    func handleMappingKeyTwice(_ event: NSEvent) { _ = handleMappingKey(event); _ = handleMappingKey(event) }
}
