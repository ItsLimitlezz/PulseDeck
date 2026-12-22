import XCTest
import AppKit
import PulseCore
@testable import PulseUI

/// Models here are never bootstrapped, so nothing is read from or written to Application Support.
@MainActor
func makeModel(banks: Int = 1) -> (AppModel, MockRenderEngine) {
    let render = MockRenderEngine()
    let model = AppModel(audio: MockAudioEngine(), render: render)
    model.confirm = { _, _, _ in XCTFail("unexpected dialog"); return false }
    model.randomIndex = { _ in 0 }
    while model.show.banks.count < banks { model.addBank() }
    model.showBank(0)
    return (model, render)
}

@MainActor
final class BankModelTests: XCTestCase {
    func testFlippingBanksChangesNothingButTheView() {
        let (model, render) = makeModel(banks: 3)
        model.setCell(layer: 0, column: 9, clip: .generator(.lasers))
        model.triggerCell(layer: 0, column: 9)
        let before = render.lastShow!
        let effective = model.play.effectiveColumns
        model.showBank(2)
        model.stepBank(1)
        XCTAssertEqual(model.show.visibleBank, 0)
        model.stepBank(-1)
        XCTAssertEqual(model.show.visibleBank, 2)
        var after = render.lastShow!
        after.visibleBank = before.visibleBank
        XCTAssertEqual(after, before)
        XCTAssertEqual(model.play.effectiveColumns, effective)
        XCTAssertEqual(model.playingBank, 1)
    }

    func testNumberKeysActOnTheVisibleBank() {
        let (model, _) = makeModel(banks: 2)
        model.setCell(layer: 0, column: 10, clip: .generator(.lasers))
        model.showBank(1)
        model.perform(.triggerColumn(2))
        XCTAssertEqual(model.show.layers[0].activeColumn, 10)
        model.showBank(0)
        XCTAssertEqual(model.show.layers[0].activeColumn, 10)
        model.perform(.triggerColumn(2))
        XCTAssertEqual(model.show.layers[0].activeColumn, 2)
    }

    /// Delete must never remove a clip in a bank that is not on screen.
    func testSelectionFollowsTheVisibleBank() {
        let (model, _) = makeModel(banks: 2)
        model.select(CellRef(layer: 0, column: 1))
        model.showBank(1)
        XCTAssertEqual(model.selectedCell, CellRef(layer: 0, bank: 1, slot: 1))
        model.removeSelectedClip()
        XCTAssertNotNil(model.show.layers[0].cells[1])
        model.select(CellRef(layer: 1, column: 3))
        XCTAssertEqual(model.show.visibleBank, 0)
        XCTAssertEqual(model.lookTargetColumn, 3)
        model.showBank(1)
        XCTAssertEqual(model.lookTargetColumn, 11)
    }

    func testDeletingABankAsksOnlyWhenItHasContent() {
        let (model, _) = makeModel(banks: 3)
        model.confirmRemoveBank(2)                         // empty: no question
        XCTAssertEqual(model.show.banks.count, 2)
        model.setCell(layer: 0, column: 8, clip: .generator(.lasers))
        model.triggerCell(layer: 0, column: 8)
        var asked = 0
        model.confirm = { _, _, _ in asked += 1; return false }
        model.confirmRemoveBank(1)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(model.show.banks.count, 2)
        model.confirm = { _, _, _ in true }
        model.confirmRemoveBank(1)
        XCTAssertEqual(model.show.banks.count, 1)
        XCTAssertNil(model.show.layers[0].activeColumn)
        XCTAssertEqual(model.playingBank, 0)
        model.confirmRemoveBank(0)
        XCTAssertEqual(model.show.banks.count, 1)
    }

    func testRenameBank() {
        let (model, _) = makeModel()
        model.promptText = { _, current in XCTAssertEqual(current, "Bank 1"); return "  Warm-up " }
        model.promptRenameBank(0)
        XCTAssertEqual(model.show.banks[0].name, "Warm-up")
        model.renameBank(0, to: "   ")
        XCTAssertEqual(model.show.banks[0].name, "Warm-up")
    }

    func testMoveCopyPasteAndDuplicateAcrossBanks() {
        let (model, _) = makeModel(banks: 2)
        model.triggerCell(layer: 0, column: 1)
        let id = model.show.layers[0].cells[1]!.id, serial = model.show.layers[0].triggerSerial
        model.moveCell(from: CellRef(layer: 0, column: 1), to: CellRef(layer: 0, column: 12))
        XCTAssertNil(model.show.layers[0].cells[1])
        XCTAssertEqual(model.show.layers[0].cells[12]?.id, id)
        XCTAssertEqual(model.show.layers[0].activeColumn, 12)
        XCTAssertEqual(model.show.layers[0].triggerSerial, serial, "plays on without restarting")

        model.copyClip(at: CellRef(layer: 0, column: 12))
        model.pasteClip(at: CellRef(layer: 1, column: 15))
        XCTAssertEqual(model.show.layers[1].cells[15]?.content, .generator(.tunnel))
        XCTAssertNotEqual(model.show.layers[1].cells[15]?.id, id)
        model.duplicateClip(at: CellRef(layer: 1, column: 15))
        XCTAssertEqual(model.show.layers[1].cells[8]?.content, .generator(.tunnel), "wraps inside the bank")
    }

    func testDroppedFilesStopAtTheEndOfTheBank() {
        let (model, _) = makeModel(banks: 2)
        let files = (0..<4).map { URL(fileURLWithPath: "/nowhere/\($0).mov") }
        XCTAssertEqual(model.dropFiles(files, at: CellRef(layer: 2, column: 6)), 2)
        XCTAssertNil(model.show.layers[2].cells[8])
    }

    func testGenreBankFillsTheVisibleBank() {
        let (model, _) = makeModel(banks: 2)
        let first = model.show.layers.map { Array($0.cells[0..<8]) }
        model.triggerCell(layer: 0, column: 0)
        let serial = model.show.layers[0].triggerSerial
        model.showBank(1)
        model.applyGenreBank()
        XCTAssertEqual(model.show.layers.map { Array($0.cells[0..<8]) }, first)
        XCTAssertEqual(model.show.columnLooks[8..<16].compactMap { $0 }.count, 8)
        XCTAssertEqual(model.show.layers[0].triggerSerial, serial, "the clip playing in bank 1 is not restarted")
    }

    func testAutoVJStaysInThePlayingBank() {
        let (model, _) = makeModel(banks: 2)
        for c in 8..<11 { model.setCell(layer: 0, column: c, clip: .generator(.lasers)) }
        model.triggerColumn(0)
        model.showBank(1)                                   // looking is not playing
        XCTAssertEqual(model.autoVJColumnCandidates, [0, 1, 2, 3])
        XCTAssertEqual(model.autoVJCellCandidates(layer: 0), [0, 1, 2, 3])
        model.triggerColumn(8)
        XCTAssertEqual(model.autoVJColumnCandidates, [8, 9, 10])
        model.show.autopilot.columnPool[9] = false
        XCTAssertEqual(model.autoVJColumnCandidates, [8, 10])
        model.show.autopilot.bankMode = .all
        XCTAssertEqual(model.autoVJColumnCandidates, [0, 1, 2, 3, 8, 10])
        model.showBank(0)
        model.setAutoPool(.none)                            // only the bank on screen
        XCTAssertEqual(model.autoVJColumnCandidates, [8, 10])
        model.show.autopilot.bankMode = .playing
        model.autopilotStep()
        XCTAssertEqual(model.show.layers[0].activeColumn.map(Bank.index(ofColumn:)), 1)
    }

    func testDropActionStaysInThePlayingBank() {
        let (model, _) = makeModel(banks: 2)
        for c in [8, 13] { model.setCell(layer: 0, column: c, clip: .generator(.lasers)) }
        model.triggerColumn(8)
        model.showBank(0)
        XCTAssertEqual(model.dropColumn(.nextColumn), 13)
        model.triggerColumn(13)
        XCTAssertEqual(model.dropColumn(.nextColumn), 8)
    }

    func testAddAndRemoveLayers() {
        let (model, _) = makeModel(banks: 2)
        XCTAssertFalse(model.canRemoveLayer)
        XCTAssertEqual(model.addLayer(), 4)
        XCTAssertEqual(model.selectedLayer, 4)
        XCTAssertEqual(model.play.effectiveColumns.count, 5)
        model.setCell(layer: 4, column: 9, clip: .generator(.lasers))
        model.triggerCell(layer: 4, column: 9)
        let id = model.show.layers[4].id
        model.select(CellRef(layer: 4, column: 9))
        model.confirmRemoveLayer(3)                         // empty: no question
        XCTAssertEqual(model.show.layers[3].id, id)
        XCTAssertEqual(model.show.layers[3].activeColumn, 9)
        XCTAssertEqual(model.selectedCell, CellRef(layer: 3, column: 9))
        XCTAssertEqual(model.selectedLayer, 3)
        XCTAssertFalse(model.removeLayer(0))

        // The selection sticks to its layer when one below it goes.
        model.addLayer()
        let top = model.show.layers[4].id
        XCTAssertTrue(model.removeLayer(0))
        XCTAssertEqual(model.show.layers[model.selectedLayer].id, top)
        XCTAssertEqual(model.selectedCell?.layer, model.selectedLayer)
    }
}

@MainActor
final class LibraryStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("PulseDeckLibraryStore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("media/sub"), withIntermediateDirectories: true)
        for n in ["media/a.mov", "media/b.png", "media/sub/c.mp4"] { try Data("x".utf8).write(to: dir.appendingPathComponent(n)) }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private var file: URL { dir.appendingPathComponent("MediaLibrary.json") }

    func testAddFolderSaveAndReopen() async {
        let lib = MediaLibrary()
        lib.open(file)
        lib.add([dir.appendingPathComponent("media")])
        await lib.settle()
        XCTAssertEqual(lib.items.map(\.name), ["a", "b", "c"])
        XCTAssertEqual(lib.data.folders.count, 1)
        lib.setTag("fast", on: true, for: [lib.items[0].id])
        lib.saveNow()

        let again = MediaLibrary()
        again.open(file)
        await again.settle()
        XCTAssertEqual(again.data, lib.data)
        XCTAssertEqual(again.allTags, ["fast"])

        try? Data("x".utf8).write(to: dir.appendingPathComponent("media/d.mov"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("media/b.png"))
        again.rescan()
        await again.settle()
        XCTAssertEqual(again.visible.map(\.name), ["a", "b", "c", "d"])
        XCTAssertEqual(again.missing, [again.items[1].id])
    }

    func testUnreadableLibraryIsKeptAside() async throws {
        try Data("not json".utf8).write(to: file)
        let lib = MediaLibrary()
        lib.open(file)
        await lib.settle()
        XCTAssertNotNil(lib.notice)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("MediaLibrary-unreadable") })
    }

    func testShowFromBeforeBanksIsKeptOnce() throws {
        let url = dir.appendingPathComponent("Autosave.pulsedeck"), copy = dir.appendingPathComponent("Autosave-before-banks.pulsedeck")
        let new = try ShowFile.encode(Show.makeDefault())
        try new.write(to: url)
        ShowFile.keepCopyFromBeforeBanks(url, data: new)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))

        let old = Data(#"{"name":"Old"}"#.utf8)
        try old.write(to: url)
        ShowFile.keepCopyFromBeforeBanks(url, data: old)
        XCTAssertEqual(try Data(contentsOf: copy), old)
        let other = Data(#"{"name":"Other"}"#.utf8)
        try other.write(to: url)
        ShowFile.keepCopyFromBeforeBanks(url, data: other)
        XCTAssertEqual(try Data(contentsOf: copy), old, "the first copy is never replaced")
    }

    func testPlacingItemsFillsEmptyCellsOfTheBank() async {
        let (model, _) = makeModel(banks: 2)
        model.library.open(file)
        model.library.add([dir.appendingPathComponent("media")])
        await model.library.settle()
        let ids = model.library.items.map(\.id)
        model.setCell(layer: 3, column: 14, clip: .generator(.plasma))
        XCTAssertEqual(LibraryPanel.ids(fromPayload: LibraryPanel.dragPayload(ids)), ids)
        XCTAssertEqual(model.placeLibraryItems(ids, at: CellRef(layer: 3, column: 13)), 2)
        XCTAssertEqual(model.show.layers[3].cells[13]?.name, "a")
        XCTAssertEqual(model.show.layers[3].cells[14]?.content, .generator(.plasma), "only the target is replaced")
        XCTAssertEqual(model.show.layers[3].cells[15]?.name, "b")
        XCTAssertNotNil(model.library.notice)

        try? FileManager.default.removeItem(at: dir.appendingPathComponent("media/a.mov"))
        XCTAssertEqual(model.placeLibraryItems([ids[0]], at: CellRef(layer: 3, column: 8)), 0)
        XCTAssertTrue(model.library.missing.contains(ids[0]))
    }

    func testThumbnailRequestsAreBoundedAndDroppedWhenCancelled() async {
        let cache = ThumbnailCache()
        let tasks = (0..<200).map { i in
            Task { _ = await cache.thumbnail(for: .image(MediaRef(path: "/nowhere/\(i).png")), size: .small) }
        }
        await Task.yield()
        for t in tasks { t.cancel() }
        for t in tasks { await t.value }
        XCTAssertLessThan(cache.startedCount, 200, "cancelled requests must not all be decoded")
    }
}
