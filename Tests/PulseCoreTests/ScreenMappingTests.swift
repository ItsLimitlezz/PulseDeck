import XCTest
@testable import PulseCore

final class PhysicalSizeTests: XCTestCase {
    func testOnlyCredibleSizesAreUsed() {
        func ok(_ w: Double, _ h: Double, _ pw: Int, _ ph: Int) -> Bool {
            PhysicalSize.plausible(widthMM: w, heightMM: h, pixelWidth: pw, pixelHeight: ph) != nil
        }
        XCTAssertTrue(ok(602, 339, 2560, 1440))        // 27" QHD
        XCTAssertTrue(ok(301, 530, 1080, 1920))        // 24" on its side
        XCTAssertTrue(ok(302, 189, 3024, 1890))        // Retina laptop
        XCTAssertTrue(ok(1210, 680, 1920, 1080))       // 55" TV
        XCTAssertFalse(ok(0, 0, 1920, 1080))           // projector, nothing reported
        XCTAssertFalse(ok(677.33, 381, 1920, 1080))    // macOS's made-up 72 dpi
        XCTAssertFalse(ok(160, 90, 1920, 1080))        // an aspect ratio, not a size
        XCTAssertFalse(ok(1600, 900, 3840, 2160))
        XCTAssertFalse(ok(530, 301, 1080, 1920))       // wrong orientation
        XCTAssertFalse(ok(.nan, 300, 1920, 1080))
    }

    func testSizeSourceRotationAndBlackBars() {
        var d = DisplayInfo(id: 1, name: "Panel", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), pixelWidth: 1920, pixelHeight: 1080,
                            isMain: false, uuid: "P", panelSize: PhysicalSize(widthMM: 960, heightMM: 540))
        var s = ScreenConfig(name: "S", width: 1080, height: 1920)
        XCTAssertNil(s.realWorldSize(displays: [d]))
        s.assign(display: d)
        s.rotation = .r90      // sideways panel: the picture is portrait
        XCTAssertEqual(s.realWorldSize(displays: [d])?.size, PhysicalSize(widthMM: 540, heightMM: 960))
        XCTAssertEqual(s.realWorldSize(displays: [d])?.source, .display)
        s.rotation = .r0       // portrait picture on a landscape panel: black bars left and right
        XCTAssertEqual(s.realWorldSize(displays: [d])!.size.heightMM, 540, accuracy: 1e-9)
        XCTAssertEqual(s.realWorldSize(displays: [d])!.size.widthMM, 303.75, accuracy: 1e-9)
        s.physicalSize = PhysicalSize(widthMM: 2000, heightMM: 3500)
        XCTAssertEqual(s.realWorldSize(displays: [d])?.source, .entered)
        s.physicalSize = PhysicalSize(widthMM: 0, heightMM: 3500)   // nonsense falls back to the display
        XCTAssertEqual(s.realWorldSize(displays: [d])?.source, .display)
        d.panelSize = nil
        XCTAssertNil(s.realWorldSize(displays: [d]))
        s.wall.enabled = true; s.wall.columns = 2; s.wall.rows = 1
        s.wall.panelWidthMM = 600; s.wall.panelHeightMM = 340; s.wall.bezelMM = 10
        XCTAssertEqual(s.realWorldSize(displays: [])?.size, PhysicalSize(widthMM: 1210, heightMM: 340))
    }
}

final class RealWorldLayoutTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    private func item(_ id: UUID, _ w: Int, _ h: Int, _ x: Double, _ y: Double, mm: (Double, Double)?) -> RealWorldLayout.Item {
        .init(id: id, pixelWidth: w, pixelHeight: h, region: StageRegion(x: x, y: y, width: Double(w), height: Double(h)),
              size: mm.map { PhysicalSize(widthMM: $0.0, heightMM: $0.1) })
    }

    func testMixedDensityGetsOneScale() throws {
        // A 4K 600 mm wide monitor next to a Full HD 1200 mm TV, tops aligned.
        let r = try XCTUnwrap(RealWorldLayout.arrange([item(a, 3840, 2160, 0, 0, mm: (600, 337.5)), item(b, 1920, 1080, 3840, 0, mm: (1200, 675))],
                                                      stage: StageSettings(), maxSide: 100_000))
        let ra = r.regions[a]!, rb = r.regions[b]!
        XCTAssertEqual(r.pixelsPerMM, 6.4, accuracy: 1e-9)           // the sharpest screen stays native
        XCTAssertEqual(ra.width, 3840, accuracy: 1e-6)
        XCTAssertEqual(ra.width / 600, rb.width / 1200, accuracy: 1e-9)
        XCTAssertEqual(ra.height / 337.5, rb.height / 675, accuracy: 1e-9)
        XCTAssertEqual(rb.x, ra.x + ra.width, accuracy: 1e-6)
        XCTAssertEqual(ra.y, rb.y, accuracy: 1e-6)
        XCTAssertEqual(r.width, 11520); XCTAssertEqual(r.height, 4320)
        XCTAssertFalse(r.limitedByCanvas); XCTAssertFalse(r.conflicts); XCTAssertEqual(r.assumed, [])
    }

    func testCanvasLimit() throws {
        let r = try XCTUnwrap(RealWorldLayout.arrange([item(a, 3840, 2160, 0, 0, mm: (600, 337.5)), item(b, 1920, 1080, 3840, 0, mm: (1200, 675))],
                                                      stage: StageSettings()))
        XCTAssertTrue(r.limitedByCanvas)
        XCTAssertEqual(r.width, 8192)
        XCTAssertLessThanOrEqual(r.regions.values.map { $0.x + $0.width }.max()!, 8192.001)
        XCTAssertEqual(r.regions[a]!.width / 600, r.regions[b]!.width / 1200, accuracy: 1e-9)
    }

    func testGapsCommonAndPerPair() throws {
        var stage = StageSettings(); stage.gapMM = 50
        let items = [item(a, 1000, 1000, 0, 0, mm: (500, 500)), item(b, 1000, 1000, 1000, 0, mm: (500, 500)), item(c, 1000, 1000, 2000, 0, mm: (500, 500))]
        stage.setGap(between: c, and: b, mm: 200)
        let r = try XCTUnwrap(RealWorldLayout.arrange(items, stage: stage))
        XCTAssertEqual(r.regions[b]!.x, 1100, accuracy: 1e-6)            // 2 px/mm: 500 + 50 mm
        XCTAssertEqual(r.regions[c]!.x, 2500, accuracy: 1e-6)            // + 500 + 200 mm
        XCTAssertEqual(r.width, 3500)
        // Outer screens are not neighbours: the middle one is between them.
        XCTAssertEqual(RealWorldLayout.neighbours(items).count, 2)
        stage.setGap(between: b, and: c, mm: nil)
        XCTAssertEqual(stage.gap(between: b, and: c), 50)
        // Overlapping projectors.
        stage.gapMM = -100; stage.gaps = []
        let o = try XCTUnwrap(RealWorldLayout.arrange(items, stage: stage))
        XCTAssertEqual(o.regions[b]!.x, 800, accuracy: 1e-6)
        XCTAssertFalse(o.conflicts)
    }

    func testRunningItAgainChangesNothing() throws {
        var stage = StageSettings(); stage.gapMM = 80
        var items = [item(a, 2560, 1440, 0, 300, mm: (597, 336)), item(b, 1080, 1920, 2560, 0, mm: (300, 530)), item(c, 1920, 1080, 200, 1740, mm: (1000, 562))]
        let one = try XCTUnwrap(RealWorldLayout.arrange(items, stage: stage))
        for i in items.indices { items[i].region = one.regions[items[i].id]! }
        let two = try XCTUnwrap(RealWorldLayout.arrange(items, stage: stage))
        for (id, r) in one.regions {
            XCTAssertEqual(r.x, two.regions[id]!.x, accuracy: 0.01)
            XCTAssertEqual(r.y, two.regions[id]!.y, accuracy: 0.01)
        }
        XCTAssertEqual(one.width, two.width)
    }

    func testAlignmentIsKept() throws {
        func regions(_ yb: Double) throws -> (StageRegion, StageRegion) {
            let r = try XCTUnwrap(RealWorldLayout.arrange([item(a, 1000, 1000, 0, 500, mm: (500, 500)), item(b, 1000, 500, 1000, yb, mm: (1000, 500 * 1.4))],
                                                          stage: StageSettings()))
            return (r.regions[a]!, r.regions[b]!)
        }
        let top = try regions(500); XCTAssertEqual(top.0.y, top.1.y, accuracy: 1e-6)
        let bottom = try regions(1000); XCTAssertEqual(bottom.0.y + bottom.0.height, bottom.1.y + bottom.1.height, accuracy: 1e-6)
        let centre = try regions(750); XCTAssertEqual(centre.0.center.y, centre.1.center.y, accuracy: 1e-6)
    }

    func testRotatedScreensUseTheirTurnedSize() throws {
        // A landscape panel hung on its side: region at 90°, so it occupies 300 × 600 mm of the wall.
        let turned = RealWorldLayout.Item(id: b, pixelWidth: 1200, pixelHeight: 600,
                                          region: StageRegion(x: 700, y: 300, width: 1200, height: 600, angle: 90),
                                          size: PhysicalSize(widthMM: 600, heightMM: 300))
        let r = try XCTUnwrap(RealWorldLayout.arrange([item(a, 1000, 1200, 0, 0, mm: (500, 600)), turned], stage: StageSettings()))
        let rb = r.regions[b]!
        XCTAssertEqual(rb.angle, 90)
        XCTAssertEqual(rb.width, 1200, accuracy: 1e-6); XCTAssertEqual(rb.height, 600, accuracy: 1e-6)
        XCTAssertEqual(rb.corners.map(\.x).min()!, 1000, accuracy: 1e-6)
        XCTAssertEqual(rb.corners.map(\.x).max()!, 1600, accuracy: 1e-6)
        XCTAssertEqual(rb.corners.map(\.y).min()!, 0, accuracy: 1e-6)
        XCTAssertEqual(r.width, 1600); XCTAssertEqual(r.height, 1200)
    }

    func testMissingSizes() throws {
        let known = item(a, 1000, 1000, 0, 0, mm: (500, 500)), unknown = item(b, 800, 600, 1000, 0, mm: nil)
        let r = try XCTUnwrap(RealWorldLayout.arrange([known, unknown], stage: StageSettings()))
        XCTAssertEqual(r.assumed, [b])
        XCTAssertEqual(r.regions[b]!.width, 800, accuracy: 1e-6)
        XCTAssertNil(RealWorldLayout.arrange([unknown], stage: StageSettings()))
        XCTAssertNil(RealWorldLayout.arrange([], stage: StageSettings()))
        XCTAssertNil(RealWorldLayout.arrange([item(a, 100, 100, 0, 0, mm: (0, 10))], stage: StageSettings()))
    }

    func testTwoByTwoKeepsEveryGap() throws {
        var stage = StageSettings(); stage.gapMM = 20
        let items = [item(a, 1000, 1000, 0, 0, mm: (500, 500)), item(b, 1000, 1000, 1000, 0, mm: (800, 800)),
                     item(c, 1000, 1000, 0, 1000, mm: (700, 700)), item(d, 1000, 1000, 1000, 1000, mm: (500, 500))]
        let r = try XCTUnwrap(RealWorldLayout.arrange(items, stage: stage))
        let k = r.pixelsPerMM, rd = r.regions[d]!, rc = r.regions[c]!, rb = r.regions[b]!
        XCTAssertGreaterThanOrEqual(rd.x - (rc.x + rc.width), 20 * k - 1e-6)
        XCTAssertGreaterThanOrEqual(rd.y - (rb.y + rb.height), 20 * k - 1e-6)
        XCTAssertEqual(RealWorldLayout.neighbours(items).count, 4)
    }
}

final class TestPatternStateTests: XCTestCase {
    func testToggling() {
        let a = UUID(), b = UUID()
        var p = TestPatternState()
        XCTAssertFalse(p.isOn)
        p.toggle(a, of: [a, b])
        XCTAssertTrue(p.shows(a)); XCTAssertFalse(p.shows(b))
        p.setAll(true)
        XCTAssertTrue(p.shows(b)); XCTAssertTrue(p.shows(UUID()))
        p.toggle(a, of: [a, b])
        XCTAssertFalse(p.shows(a)); XCTAssertTrue(p.shows(b))
        p.keep([a])                                          // b was removed
        XCTAssertFalse(p.isOn)
        p.setAll(true); p.keep([a])
        XCTAssertTrue(p.shows(b))
        p.setAll(false)
        XCTAssertFalse(p.isOn)
    }

    func testLabelsTurnUpright() {
        XCTAssertEqual([0.0, 17, 90, -90, 180, -180, 60].map(TestPatternLayout.quarterTurns), [0, 0, 1, 3, 2, 2, 1])
    }
}

final class VenueLayoutTests: XCTestCase {
    private func display(_ id: UInt32, _ name: String, uuid: String) -> DisplayInfo {
        DisplayInfo(id: id, name: name, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), pixelWidth: 1920, pixelHeight: 1080, isMain: id == 1, uuid: uuid)
    }
    private lazy var left = display(1, "Projector", uuid: "L")
    private lazy var right = display(2, "LED", uuid: "R")
    private let ids = (UUID(), UUID())

    /// Two outputs on two displays; `Right` is fullscreen. The same show every time.
    private func club() -> Show {
        var s = Show.makeDefault()
        var a = ScreenConfig(name: "Left", width: 1920, height: 1080), b = ScreenConfig(name: "Right", width: 1080, height: 1920)
        a.id = ids.0; b.id = ids.1
        a.assign(display: left); b.assign(display: right)
        b.rotation = .r90; b.fit = .contain; b.physicalSize = PhysicalSize(widthMM: 1000, heightMM: 1777)
        a.stageRegion = StageRegion(x: 0, y: 0, width: 1920, height: 1080)
        b.stageRegion = StageRegion(x: 2000, y: 0, width: 1080, height: 1920, angle: 5)
        b.fullscreen = true
        s.screens = [a, b]
        s.stage.enabled = true; s.stage.width = 3080; s.stage.height = 1920
        s.stage.setGap(between: a.id, and: b.id, mm: 120)
        return s
    }

    func testFileRoundTripAndTolerance() throws {
        let v = VenueLayout(name: "Club", show: club(), savedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(try VenueLayoutFile.decode(VenueLayoutFile.encode([v])), [v])
        let sparse = try VenueLayoutFile.decode(Data(#"{"version":1,"layouts":[{"name":"Old","screens":[{"name":"S"}],"future":1}]}"#.utf8))
        XCTAssertEqual(sparse.first?.screens.first?.width, 1920)
        XCTAssertThrowsError(try VenueLayoutFile.decode(Data("nope".utf8)))
    }

    func testApplyRestoresTheSetupButNotTheLook() {
        let v = VenueLayout(name: "Club", show: club())
        var s = club()
        s.screens[1].stageRegion = nil; s.screens[1].rotation = .r0; s.screens[1].physicalSize = nil
        s.screens[1].layerMask[0] = false; s.screens[1].led.enabled = true
        s.stage.layerMask[1] = false; s.stage.width = 100
        let r = v.apply(to: s, displays: [left, right])
        XCTAssertTrue(r.report.isExact); XCTAssertEqual(r.report.messages, [])
        XCTAssertEqual(r.show.screens[1].stageRegion, v.screens[1].stageRegion)
        XCTAssertEqual(r.show.screens[1].rotation, .r90)
        XCTAssertEqual(r.show.screens[1].physicalSize?.widthMM, 1000)
        XCTAssertFalse(r.show.screens[1].layerMask[0]); XCTAssertTrue(r.show.screens[1].led.enabled)
        XCTAssertEqual(r.show.stage.width, 3080); XCTAssertFalse(r.show.stage.layerMask[1])
        XCTAssertTrue(r.show.screens[1].fullscreen)          // same connected display: stays
        XCTAssertEqual(r.show.layers, s.layers)
    }

    func testAnotherShowIsMatchedByNameAndMissingOutputsAreAdded() {
        let v = VenueLayout(name: "Club", show: club())
        var s = Show.makeDefault()
        var other = ScreenConfig(name: "right", width: 640, height: 480), extra = ScreenConfig(name: "Lobby", width: 640, height: 480)
        other.fullscreen = true                              // was fullscreen without a display
        extra.stageRegion = StageRegion(x: 0, y: 0, width: 10, height: 10)
        s.screens = [other, extra]
        let r = v.apply(to: s, displays: [left, right])
        XCTAssertEqual(r.show.screens.map(\.name), ["right", "Lobby", "Left"])
        XCTAssertEqual(r.show.screens[0].displayUUID, "R")
        XCTAssertEqual(r.report.leftFullscreen, ["right"])
        XCTAssertEqual(r.report.added, ["Left"]); XCTAssertEqual(r.report.notInLayout, ["Lobby"])
        XCTAssertNil(r.show.screens[1].stageRegion)
        XCTAssertFalse(r.show.screens.contains { $0.fullscreen })
        // The pair's gap now belongs to the show's own outputs.
        XCTAssertEqual(r.show.stage.gap(between: r.show.screens[0].id, and: r.show.screens[2].id), 120)
    }

    func testMissingDisplayIsReportedAndNeverReplaced() {
        let v = VenueLayout(name: "Club", show: club())
        // Its id now belongs to a different monitor.
        let stranger = display(2, "Office", uuid: "X")
        let r = v.apply(to: club(), displays: [left, stranger])
        XCTAssertEqual(r.report.missingDisplays, [.init(screen: "Right", display: "LED")])
        XCTAssertNil(r.show.screens[1].assignedDisplay(in: [left, stranger]))
        XCTAssertFalse(r.show.screens[1].fullscreen)
        XCTAssertEqual(r.show.screens[1].displayUUID, "R")   // comes back with the monitor
        // New outputs without their display are not opened.
        var empty = Show.makeDefault(); empty.screens = []
        let fresh = v.apply(to: empty, displays: [left])
        XCTAssertEqual(fresh.show.screens.map(\.enabled), [true, false])
        XCTAssertEqual(fresh.report.switchedOff, ["Right"])
    }

    func testSameNamedReplacementIsUsedButReported() {
        let v = VenueLayout(name: "Club", show: club())
        let twin = display(7, "LED", uuid: "R2"), third = display(8, "LED", uuid: "R3")
        let r = v.apply(to: club(), displays: [left, twin])
        XCTAssertEqual(r.show.screens[1].displayUUID, "R2")
        XCTAssertEqual(r.report.matchedByName, [.init(screen: "Right", display: "LED")])
        XCTAssertFalse(r.show.screens[1].fullscreen)
        let twins = v.apply(to: club(), displays: [left, twin, third])
        XCTAssertNil(twins.show.screens[1].assignedDisplay(in: [left, twin, third]))   // ambiguous
        XCTAssertEqual(twins.report.missingDisplays.count, 1)
    }

    func testBareWallTileIDsAreNotTrusted() {
        var s = club()
        s.screens = [s.screens[0]]
        s.screens[0].wall.enabled = true
        s.screens[0].wall.tileDisplayIDs = [1, 2]; s.screens[0].wall.tileDisplayUUIDs = ["L", nil]
        s.screens[0].fullscreen = true
        let r = VenueLayout(name: "W", show: s).apply(to: s, displays: [left, right])
        XCTAssertEqual(r.show.screens[0].wall.tileDisplayIDs, [1, nil])
        XCTAssertEqual(r.report.missingDisplays.map(\.screen), ["Left, tile 2"])
        XCTAssertFalse(r.show.screens[0].fullscreen)
    }

    func testNames() {
        let v = [VenueLayout(name: "Club", show: club()), VenueLayout(name: "Club 2", show: club())]
        XCTAssertEqual(v.freeName(" club "), "club 3")
        XCTAssertEqual(v.freeName("Club", except: v[0].id), "Club")
        XCTAssertEqual(v.freeName("  "), "Venue")
    }
}

final class ScreenMappingCompatibilityTests: XCTestCase {
    func testOldShowsLoadAndNewFieldsSurvive() throws {
        var show = Show.makeDefault()
        show.screens[0].physicalSize = PhysicalSize(widthMM: 600, heightMM: 340)
        show.stage.gapMM = 30
        show.stage.setGap(between: show.screens[0].id, and: UUID(), mm: 5)
        XCTAssertEqual(try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(show)), show)

        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(show)) as! [String: Any]
        var stage = json["stage"] as! [String: Any]
        stage["gapMM"] = nil; stage["gaps"] = nil; json["stage"] = stage
        var screens = json["screens"] as! [[String: Any]]
        screens[0]["physicalSize"] = nil; json["screens"] = screens
        let old = try JSONDecoder().decode(Show.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.screens[0].physicalSize)
        XCTAssertEqual(old.stage.gapMM, 0); XCTAssertEqual(old.stage.gaps, [])
    }

    func testWallsKeepTheirShapeOnTheStage() {
        var w = ScreenConfig(name: "W", width: 1920, height: 1080)
        w.wall.enabled = true
        let r = StageLayout.sideBySide([w]).regions[w.id]!
        let c = WallLayout.canvasSize(tileWidth: 1920, tileHeight: 1080, wall: w.wall)
        XCTAssertEqual(r.width, Double(c.width)); XCTAssertEqual(r.height, 1080)
    }
}
