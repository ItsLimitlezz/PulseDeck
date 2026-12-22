import XCTest
@testable import PulseCore

/// A show saved before banks and extra layers existed (written by the 4 × 8 version of the app).
enum OldShow {
    static func data() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "show-v1-4x8", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    static func load() throws -> Show { try JSONDecoder().decode(Show.self, from: data()).normalized() }
}

final class BankCompatibilityTests: XCTestCase {
    func testOldShowLoadsAsOneBankWithNothingLost() throws {
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: OldShow.data()) as? [String: Any])
        XCTAssertNil(raw["banks"])
        XCTAssertNil(raw["visibleBank"])

        let s = try OldShow.load()
        XCTAssertEqual(s.banks.map(\.name), ["Bank 1"])
        XCTAssertEqual(s.visibleBank, 0)
        XCTAssertEqual(s.layers.count, 4)
        XCTAssertTrue(s.layers.allSatisfy { $0.cells.count == 8 })
        XCTAssertEqual(s.name, "Friday Night")

        let videos = s.layers[2]
        XCTAssertEqual(videos.name, "Videos")
        XCTAssertEqual(videos.activeColumn, 4)
        XCTAssertEqual(videos.triggerSerial, 12)
        XCTAssertEqual(videos.triggerBar, 96.25)
        XCTAssertEqual(videos.advanceMode, .random)
        let clip = try XCTUnwrap(videos.cells[4])
        XCTAssertEqual(clip.content, .video(MediaRef(path: "/Volumes/Clips/loop a.mov", bookmark: Data("not-a-real-bookmark".utf8))))
        XCTAssertEqual(clip.speed, 1.5)
        XCTAssertEqual(clip.beatJumpBeats, 4)
        XCTAssertEqual(clip.fitOverride, .contain)
        XCTAssertTrue(s.layers[3].bypass)
        XCTAssertEqual(s.layers[3].cells[7]?.name, "Logo")

        XCTAssertEqual(s.columnLooks[5], "Dubstep")
        XCTAssertEqual(s.columnLooks[7], "Techno")
        XCTAssertEqual(s.columnFX[5], GenreLook.named("Dubstep")?.fx)
        XCTAssertEqual(s.fx.trails, 0.4)
        XCTAssertEqual(s.screens[1].layerMask, [true, false, true, false])
        XCTAssertEqual(s.stage.layerMask, [false, true, true, true])
        XCTAssertEqual(s.autopilot.columnPool, [true, false, true, true, false, true, true, true])
        XCTAssertEqual(s.autopilot.cellPool[2][4], false)
        XCTAssertEqual(s.autopilot.layerPool, [true, true, false, true])
        XCTAssertEqual(s.autopilot.bankMode, .playing)
    }

    /// Everything the old file says is still there, unchanged, after loading and saving.
    func testSavingAnOldShowOnlyAddsKeys() throws {
        let before = try XCTUnwrap(JSONSerialization.jsonObject(with: OldShow.data()) as? [String: Any])
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(OldShow.load())) as? [String: Any])
        func check(_ a: Any, _ b: Any?, _ path: String) {
            if let a = a as? [String: Any] {
                for (k, v) in a { check(v, (b as? [String: Any])?[k], "\(path).\(k)") }
            } else if let a = a as? [Any] {
                let b = b as? [Any]
                XCTAssertEqual(a.count, b?.count, path)
                for (i, v) in a.enumerated() where i < (b?.count ?? 0) { check(v, b?[i], "\(path)[\(i)]") }
            } else {
                XCTAssertEqual(a as? NSObject, b as? NSObject, path)
            }
        }
        check(before, after, "show")
    }

    func testRoundTripWithBanksAndLayers() throws {
        var s = try OldShow.load()
        s.addBank(name: "Peak time")
        s.addLayer()
        s.layers[4].cells[12] = .generator(.tunnel)
        s.layers[4].activeColumn = 12
        s.applyLook(GenreLook.named("House")!, toColumn: 9)
        s.visibleBank = 1
        s.autopilot.bankMode = .all
        s.autopilot.columnPool[10] = false
        let back = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.normalized(), s)
    }

    func testNormalizeRepairsSizesWithoutDroppingClips() {
        var s = Show.makeDefault()
        s.layers[1].cells = [Clip?](repeating: nil, count: 20)   // 20 cells, one bank
        s.layers[1].cells[19] = .generator(.lasers)
        s.columnFX = []
        s.columnLooks = Array(repeating: "x", count: 99)
        s.autopilot.columnPool = [false]
        s.autopilot.cellPool = []
        s.stage.layerMask = []
        s.screens[0].layerMask = [false]
        s.visibleBank = 50
        s.layers[0].activeColumn = 400
        let n = s.normalized()
        XCTAssertEqual(n.banks.count, 3)
        XCTAssertEqual(n.layers[1].cells[19]?.content.generator, .lasers)
        XCTAssertTrue(n.layers.allSatisfy { $0.cells.count == 24 })
        XCTAssertEqual(n.columnFX.count, 24)
        XCTAssertEqual(n.columnLooks.count, 24)
        XCTAssertEqual(n.autopilot.columnPool, [false] + Array(repeating: true, count: 23))
        XCTAssertEqual(n.autopilot.cellPool, Array(repeating: Array(repeating: true, count: 24), count: 4))
        XCTAssertEqual(n.stage.layerMask, [true, true, true, true])
        XCTAssertEqual(n.screens[0].layerMask, [false, true, true, true])
        XCTAssertEqual(n.visibleBank, 2)
        XCTAssertNil(n.layers[0].activeColumn)
        XCTAssertEqual(n.normalized(), n)
    }

    func testNormalizeGivesDuplicateLayersTheirOwnID() {
        var s = Show.makeDefault()
        s.layers[1].id = s.layers[0].id
        let n = s.normalized()
        XCTAssertEqual(Set(n.layers.map(\.id)).count, 4)
        XCTAssertEqual(n.layers[0].id, s.layers[0].id)
    }
}

final class BankEditingTests: XCTestCase {
    private func threeBanks() -> Show {
        var s = Show.makeDefault()
        s.addBank()
        s.addBank()
        for b in 0..<3 { for c in Bank.columns(b) { s.layers[0].cells[c] = Clip(name: "\(b)-\(Bank.slot(ofColumn: c))", content: .generator(.plasma)) } }
        return s
    }

    func testAddBank() {
        var s = Show.makeDefault()
        XCTAssertEqual(s.addBank(), 1)
        XCTAssertEqual(s.totalColumns, 16)
        XCTAssertEqual(s.banks[1].name, "Bank 2")
        XCTAssertFalse(s.bankHasContent(1))
        XCTAssertTrue(s.bankHasContent(0))
        while s.addBank() != nil {}
        XCTAssertEqual(s.banks.count, Show.maxBankCount)
        XCTAssertEqual(Set(s.banks.map(\.name)).count, Show.maxBankCount)
    }

    func testRemoveBankShiftsLaterBanksWithoutRestarting() {
        var s = threeBanks()
        s.layers[0].activeColumn = 18          // bank 2, slot 2
        s.layers[1].cells[9] = .generator(.lasers)
        s.layers[1].activeColumn = 9           // bank 1, slot 1: goes away
        s.columnLooks[17] = "House"
        s.autopilot.columnPool[20] = false
        s.visibleBank = 2
        let serials = s.layers.map(\.triggerSerial)
        XCTAssertTrue(s.removeBank(at: 1))
        XCTAssertEqual(s.banks.count, 2)
        XCTAssertEqual(s.layers[0].activeColumn, 10)
        XCTAssertEqual(s.layers[0].cells[10]?.name, "2-2")
        XCTAssertEqual(s.layers[0].triggerSerial, serials[0])
        XCTAssertNil(s.layers[1].activeColumn)
        XCTAssertEqual(s.columnLooks[9], "House")
        XCTAssertEqual(s.autopilot.columnPool.firstIndex(of: false), 12)
        XCTAssertEqual(s.visibleBank, 1)
        XCTAssertTrue(s.removeBank(at: 0))
        XCTAssertFalse(s.removeBank(at: 0), "the last bank stays")
    }

    func testAutoAdvanceStaysInItsBank() {
        var l = Layer(name: "L")
        l.cells = Array(repeating: nil, count: 24)
        for c in [0, 1, 8, 11, 15, 16, 20] { l.cells[c] = .generator(.plasma) }
        l.activeColumn = 11
        l.autoAdvanceBars = 1
        let next = (0..<6).map { Playback.effectiveColumn(layer: l, layerIndex: 0, bar: Double($0)) }
        XCTAssertEqual(next, [11, 15, 8, 11, 15, 8])
        l.advanceMode = .random
        let random = (0..<200).compactMap { Playback.effectiveColumn(layer: l, layerIndex: 0, bar: Double($0)) }
        XCTAssertEqual(Set(random), [8, 11, 15])
    }

    /// Clips in other banks must not change what a layer already plays.
    func testOtherBanksDoNotAffectPlayback() {
        var l = Layer(name: "L")
        for c in [0, 3, 6] { l.cells[c] = .generator(.plasma) }
        l.activeColumn = 0; l.autoAdvanceBars = 2; l.advanceMode = .random; l.triggerSerial = 7
        let alone = (0..<64).map { Playback.effectiveColumn(layer: l, layerIndex: 2, bar: Double($0)) }
        l.cells += Array(repeating: Clip.generator(.tunnel), count: 24)
        XCTAssertEqual((0..<64).map { Playback.effectiveColumn(layer: l, layerIndex: 2, bar: Double($0)) }, alone)
    }

    func testAddAndRemoveLayerKeepsMasksAndPoolsAligned() {
        var s = Show.makeDefault()
        XCTAssertFalse(s.removeLayer(at: 0, bar: 0), "four is the minimum")
        XCTAssertEqual(s.addLayer(), 4)
        XCTAssertEqual(s.addLayer(), 5)
        XCTAssertEqual(s.layers[5].cells.count, 8)
        XCTAssertEqual(s.screens[0].layerMask.count, 6)
        s.screens[0].layerMask = [true, true, false, true, false, true]
        s.stage.layerMask = [true, false, true, true, true, false]
        s.autopilot.layerPool = [true, true, true, false, true, false]
        s.autopilot.cellPool[4][3] = false
        let kept = s.layers[4].id
        XCTAssertTrue(s.removeLayer(at: 2, bar: 0))
        XCTAssertEqual(s.layers[3].id, kept)
        XCTAssertEqual(s.screens[0].layerMask, [true, true, true, false, true])
        XCTAssertEqual(s.stage.layerMask, [true, false, true, true, false])
        XCTAssertEqual(s.autopilot.layerPool, [true, true, false, true, false])
        XCTAssertEqual(s.autopilot.cellPool[3][3], false)
        while s.addLayer() != nil {}
        XCTAssertEqual(s.layers.count, Show.maxLayerCount)
    }

    func testRemovingALayerDoesNotChangeWhatTheOthersPlay() {
        var s = Show.makeDefault()
        s.addLayer()
        for c in 0..<8 { s.layers[4].cells[c] = Clip(name: "\(c)", content: .generator(.plasma)) }
        s.layers[4].activeColumn = 0
        s.layers[4].autoAdvanceBars = 4
        s.layers[4].advanceMode = .random
        s.layers[4].triggerBar = 2.5
        let bar = 31.2
        let before = Playback.effectiveColumn(layer: s.layers[4], layerIndex: 4, bar: bar)
        let serial = s.layers[4].triggerSerial
        s.removeLayer(at: 1, bar: bar)
        XCTAssertEqual(Playback.effectiveColumn(layer: s.layers[3], layerIndex: 3, bar: bar), before)
        XCTAssertEqual(s.layers[3].triggerSerial, serial)
        // Advances still land on the same bar lines: 2 + 4k.
        XCTAssertEqual(Playback.effectiveColumn(layer: s.layers[3], layerIndex: 3, bar: 33.9), before)
        XCTAssertNotEqual(Playback.effectiveColumn(layer: s.layers[3], layerIndex: 3, bar: 34), before)
    }

    func testLooksFillTheChosenBankOnly() {
        var s = threeBanks()
        let other = s.layers.map { Array($0.cells[0..<8]) }
        s.applyGenreBank(toBank: 1)
        XCTAssertEqual(s.layers.map { Array($0.cells[0..<8]) }, other)
        XCTAssertEqual(s.columnLooks[8..<16].compactMap { $0 }.count, 8)
        XCTAssertEqual(s.columnLooks.compactMap { $0 }.count, 8)
        XCTAssertEqual(s.fxForTriggeredColumn(8)?.trails, GenreLook.all[0].fx.trails)
    }
}

final class MediaLibraryDataTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("PulseDeckLibrary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    private func touch(_ path: String) throws -> URL {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func item(_ path: String, tags: [String] = []) -> MediaItem { MediaItem(ref: MediaRef(path: path), tags: tags) }

    func testScanIsRecursiveAndOnlyFindsMedia() throws {
        for p in ["a.mov", "deep/er/b.PNG", "deep/notes.txt", ".hidden.mov", "deep/c.mp4"] { try touch(p) }
        let names = LibraryScanner.mediaFiles(in: [dir]).map(\.lastPathComponent)
        XCTAssertEqual(Set(names), ["a.mov", "b.PNG", "c.mp4"])
        XCTAssertEqual(names.count, 3)
    }

    func testInsertSkipsKnownFilesAndStaysSorted() {
        var lib = LibraryData()
        let sorted = { (l: [MediaItem]) in l.sorted(by: MediaItem.precedes) }
        XCTAssertEqual(lib.insert(sorted([item("/v/clip 10.mov"), item("/v/clip 2.mov")])), 2)
        XCTAssertEqual(lib.insert(sorted([item("/v/clip 2.mov"), item("/v/clip 3.mov"), item("/v/a.png")])), 2)
        XCTAssertEqual(lib.items.map(\.name), ["a", "clip 2", "clip 3", "clip 10"])
    }

    func testTagsAndFilter() {
        var lib = LibraryData()
        lib.insert([item("/v/Álbum/fire.mov"), item("/v/water/loop.mov"), item("/v/water/still.png")].sorted(by: MediaItem.precedes))
        let loop = lib.items.first { $0.name == "loop" }!.id
        lib.setTag(" Slow ", on: true, for: [loop])
        lib.setTag("Slow", on: true, for: [loop])
        XCTAssertEqual(lib.allTags, ["Slow"])

        func names(_ change: (inout LibraryFilter) -> Void) -> [String] {
            var f = LibraryFilter()
            change(&f)
            return f.apply(to: lib.items, missing: [loop]).map(\.name)
        }
        XCTAssertEqual(names { _ in }, ["fire", "loop", "still"])
        XCTAssertEqual(names { $0.text = "album" }, ["fire"])
        XCTAssertEqual(names { $0.text = "WATER slow" }, ["loop"])
        XCTAssertEqual(names { $0.kind = .images }, ["still"])
        XCTAssertEqual(names { $0.tag = "Slow" }, ["loop"])
        XCTAssertEqual(names { $0.missingOnly = true }, ["loop"])
        lib.setTag("Slow", on: false, for: [loop])
        XCTAssertEqual(lib.allTags, [])
    }

    func testMovedFileIsFollowedAndDeletedFileIsMissing() throws {
        let a = try touch("a.mov"), b = try touch("b.mov"), c = try touch("c.mov")
        let items = LibraryScanner.items(for: [a, b, c], known: [])
        let moved = dir.appendingPathComponent("sub/renamed.mov")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: a, to: moved)
        try FileManager.default.removeItem(at: b)
        let result = LibraryScanner.check(items)
        XCTAssertEqual(result.missing, [items[1].id])
        XCTAssertEqual(result.moved.count, 1)
        XCTAssertEqual(result.moved[items[0].id]?.fileName, "renamed.mov")
    }

    func testRelinkMergesDoubles() {
        var lib = LibraryData()
        lib.insert([item("/v/a.mov", tags: ["x"]), item("/v/b.mov", tags: ["y", "x"])])
        let b = lib.items[1].id
        lib.relink([b: MediaRef(path: "/v/a.mov")])
        XCTAssertEqual(lib.items.count, 1)
        XCTAssertEqual(Set(lib.items[0].tags), ["x", "y"])
        XCTAssertEqual(lib.items[0].tags.count, 2)
        XCTAssertEqual(lib.items[0].id, b)
    }

    func testTwoThousandItemsFilterQuicklyAndRoundTrip() throws {
        var lib = LibraryData()
        lib.insert((0..<2000).map { item("/Volumes/Clips/set \($0 % 20)/loop \($0).mov", tags: $0 % 7 == 0 ? ["seven"] : []) }
            .sorted(by: MediaItem.precedes))
        XCTAssertEqual(lib.items.count, 2000)
        var f = LibraryFilter()
        f.text = "loop seven 14"
        let start = Date()
        let hits = f.apply(to: lib.items, missing: [])
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.25)   // about 10 ms in practice; generous for a busy machine
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(lib)), lib)
    }
}
