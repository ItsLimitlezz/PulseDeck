import XCTest
import PulseCore
@testable import PulseRemote
@testable import PulseUI

/// What phones can do to the show. No server, no file: commands go straight to the model.
@MainActor
final class PhoneControlTests: XCTestCase {
    private let a = UUID(), b = UUID()

    private func make(banks: Int = 1) -> (PhoneControl, AppModel, MockRenderEngine) {
        let (model, render) = makeModel(banks: banks)
        let phone = PhoneControl()
        phone.attach(model, phones: [info(a), info(b)])
        return (phone, model, render)
    }

    private func info(_ id: UUID, connected: Bool = true) -> PhoneInfo {
        PhoneInfo(id: id, name: "Phone", paired: Date(), lastSeen: Date(), connected: connected)
    }

    func testCommandsReachTheShowAndTheStateShowsThem() throws {
        let (phone, model, render) = make(banks: 2)
        model.setCell(layer: 0, column: 9, clip: .generator(.lasers))
        let g = try XCTUnwrap(phone.layout()).g
        phone.apply(.bank(1, layout: g), from: a, now: 0)
        XCTAssertEqual(model.show.visibleBank, 1)
        phone.apply(.column(9, layout: g), from: a, now: 1)
        XCTAssertEqual(model.show.layers[0].activeColumn, 9)
        phone.apply(.fx(.glitch, 0.5), from: b, now: 2)
        phone.apply(.autoVJ(true), from: b, now: 2)
        phone.apply(.flash, from: b, now: 3)
        XCTAssertEqual(render.flashCount, 1)

        // Both phones are sent this one state, so they always agree with the Mac.
        let live = try XCTUnwrap(phone.live()), layout = try XCTUnwrap(phone.layout())
        XCTAssertEqual(live.play[0], 9)
        XCTAssertEqual(live.fx["glitch"], 0.5)
        XCTAssertTrue(live.auto)
        XCTAssertEqual(layout.bank, 1)
        XCTAssertEqual(layout.cells[0][1]?.n, model.show.layers[0].cells[9]?.name)
    }

    /// A tap made just before a bank was deleted must not land on another clip.
    func testTapsOnAnOldGridAreIgnored() throws {
        let (phone, model, _) = make(banks: 3)
        for c in 0..<24 { model.setCell(layer: 0, column: c, clip: .generator(.lasers)) }
        let old = try XCTUnwrap(phone.layout()).g
        model.removeBank(0)
        phone.apply(.column(8, layout: old), from: a, now: 0)
        phone.apply(.cell(layer: 0, column: 8, layout: old), from: a, now: 0)
        XCTAssertNil(model.show.layers[0].activeColumn)
        phone.apply(.column(8, layout: try XCTUnwrap(phone.layout()).g), from: a, now: 0)
        XCTAssertEqual(model.show.layers[0].activeColumn, 8)
    }

    func testOutOfRangeAndEmptyTargetsDoNothing() throws {
        let (phone, model, _) = make()
        let g = try XCTUnwrap(phone.layout()).g
        model.setCell(layer: 0, column: 0, clip: .generator(.lasers))
        model.triggerColumn(0)
        let before = model.show
        for c: RemoteCommand in [.column(200, layout: g), .column(7, layout: g), .cell(layer: 7, column: 0, layout: g), .cell(layer: 0, column: 7, layout: g),
                                 .clear(layer: 7, layout: g), .bank(9, layout: g), .look("nope"), .preset("nope"), .fx(.glitch, 7)] {
            phone.apply(c, from: a, now: 0)
        }
        XCTAssertEqual(model.show, before)
    }

    func testLooksNeverReplaceClips() throws {
        let (phone, model, _) = make()
        for c in 0..<7 { model.setCell(layer: 0, column: c, clip: .generator(.lasers)) }
        model.select(CellRef(layer: 0, column: 2))
        XCTAssertNil(phone.apply(.look("Techno"), from: a, now: 0))
        XCTAssertEqual(model.show.columnLooks[7], "Techno")
        XCTAssertEqual(model.show.layers[0].activeColumn, 7)
        XCTAssertEqual(model.selectedCell, CellRef(layer: 0, column: 2))   // Delete on the Mac still means what it did
        // Again: plays the one that is there. Another: no room.
        XCTAssertNil(phone.apply(.look("Techno"), from: a, now: 2))
        let before = model.show
        XCTAssertNotNil(phone.apply(.look("House"), from: a, now: 4))
        XCTAssertEqual(model.show, before)
    }

    // MARK: Safety

    func testNoCommandTouchesTheLimiter() throws {
        let (phone, model, _) = make(banks: 2)
        model.show.safety.maxFlashesPerSecond = 2
        let safety = model.show.safety, g = try XCTUnwrap(phone.layout()).g
        var all: [RemoteCommand] = [.column(0, layout: g), .bank(1, layout: g), .clear(layer: 0, layout: g), .flash, .tap, .autoVJ(true), .blackout(true), .blackout(false)]
        all += GenreLook.all.map { .look($0.name) } + FXPreset.all.map { .preset($0.name) }
        all += RemoteFX.allCases.map { .fx($0, $0.range.upperBound) }
        for (i, c) in all.enumerated() { phone.apply(c, from: a, now: Double(i) * 2) }
        XCTAssertEqual(model.show.safety, safety)
    }

    func testFlashingByHandStaysUnderTheLimiter() throws {
        let (phone, model, render) = make()
        model.setCell(layer: 0, column: 0, clip: .generator(.lasers))
        // Flash from two phones at once, 50 times in a second.
        for i in 0..<50 { phone.apply(.flash, from: i % 2 == 0 ? a : b, now: Double(i) * 0.02) }
        XCTAssertEqual(render.flashCount, 3)
        // Blackout on and off as fast as it goes.
        var returns = 0
        for i in 0..<50 {
            phone.apply(.blackout(true), from: a, now: 10 + Double(i) * 0.02)
            phone.apply(.blackout(false), from: b, now: 10.01 + Double(i) * 0.02)
            if !model.show.fx.blackout { returns += 1 }
        }
        XCTAssertLessThanOrEqual(returns, 3)
        // Brightness thrown from end to end.
        var swings = 0
        for i in 0..<50 {
            let before = model.show.fx.brightness
            phone.apply(.fx(.brightness, before > 1 ? 0 : 2), from: a, now: 20 + Double(i) * 0.02)
            if model.show.fx.brightness != before { swings += 1 }
        }
        XCTAssertLessThanOrEqual(swings, 7)
    }

    func testBlackoutIsNeverRefused() {
        let (phone, model, _) = make()
        for i in 0..<10 { phone.apply(.flash, from: a, now: Double(i) * 0.01) }
        phone.apply(.blackout(true), from: a, now: 0.2)
        XCTAssertTrue(model.show.fx.blackout)
    }

    func testBlackoutIsLiftedWhenItsPhoneIsGone() {
        let (phone, model, _) = make()
        phone.apply(.blackout(true), from: a, now: 0)
        phone.checkBlackout(now: 100)
        XCTAssertTrue(model.show.fx.blackout)
        // Gone for a moment and back: nothing happens.
        phone.attach(model, phones: [info(a, connected: false), info(b)])
        phone.checkBlackout(now: 101)
        phone.checkBlackout(now: 104)
        phone.attach(model, phones: [info(a), info(b)])
        phone.checkBlackout(now: 105)
        phone.checkBlackout(now: 120)
        XCTAssertTrue(model.show.fx.blackout)
        // Gone for good.
        phone.attach(model, phones: [info(a, connected: false), info(b)])
        phone.checkBlackout(now: 121)
        phone.checkBlackout(now: 121 + PhoneControl.blackoutGrace)
        XCTAssertFalse(model.show.fx.blackout)
    }

    func testTheMacsOwnBlackoutStays() {
        let (phone, model, _) = make()
        phone.apply(.blackout(true), from: a, now: 0)
        model.toggleBlackout()
        phone.checkBlackout(now: 0.1)
        model.toggleBlackout()             // now it is the Mac's
        phone.attach(model, phones: [])
        phone.checkBlackout(now: 1)
        phone.checkBlackout(now: 60)
        phone.setOn(false)
        XCTAssertTrue(model.show.fx.blackout)
    }

    func testSwitchingOffOrRemovingThePhoneLiftsItsBlackout() {
        let (phone, model, _) = make()
        phone.apply(.blackout(true), from: a, now: 0)
        phone.revoke(b)
        XCTAssertTrue(model.show.fx.blackout)
        phone.revoke(a)
        XCTAssertFalse(model.show.fx.blackout)
        phone.apply(.blackout(true), from: b, now: 10)
        phone.setOn(false)
        XCTAssertFalse(model.show.fx.blackout)
    }

    func testQRCodeRenders() throws {
        let image = try XCTUnwrap(QRCode.image("http://192.168.1.20:7853/#p=AAAAAAAAAAAAAAAAAAAAAA"))
        XCTAssertGreaterThan(image.size.width, 29)
        XCTAssertEqual(image.size.width, image.size.height)
    }
}
