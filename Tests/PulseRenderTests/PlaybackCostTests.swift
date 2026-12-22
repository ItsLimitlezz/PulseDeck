import XCTest
import Metal
import PulseCore
@testable import PulseRender

@MainActor
final class PlaybackCostTests: XCTestCase {
    private func fullShow(banks: Int) -> Show {
        var s = Show.makeDefault()
        s.screens = []                                    // no output windows
        while s.banks.count < banks { s.addBank() }
        while s.addLayer() != nil {}
        for l in s.layers.indices {
            for c in 0..<s.totalColumns {
                s.layers[l].cells[c] = Clip(name: "\(l)-\(c)", content: .video(MediaRef(path: "/nowhere/\(l)-\(c).mov")))
            }
            s.layers[l].activeColumn = nil
        }
        return s
    }

    func testDecodersExistOnlyForTriggeredClips() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let core = try EngineCore(frames: AudioFrameBus())
        let engine = RenderEngine(core: core)
        var show = fullShow(banks: Show.maxBankCount)     // 2,048 stored videos
        engine.apply(show: show)
        XCTAssertEqual(core.media.decoderCount, 0)

        for l in 0..<3 { show.layers[l].activeColumn = 100 + l; show.layers[l].triggerSerial += 1 }
        engine.apply(show: show)
        XCTAssertEqual(core.media.decoderCount, 3)

        // Flipping banks and other edits create nothing new.
        for b in show.banks.indices { show.visibleBank = b; show.fx.trails = Float(b) / 64; engine.apply(show: show) }
        XCTAssertLessThanOrEqual(core.media.decoderCount, 3)
    }

    /// A clip whose bank or layer index shifts keeps its playhead; a new trigger restarts it.
    func testPlayheadIsKeyedByLayerAndClip() {
        let heads = Playheads()
        let layer = UUID(), other = UUID(), clip = UUID()
        let a = heads.resolve(layer: layer, key: .init(serial: 1, clip: clip), t: 10)
        let b = heads.resolve(layer: layer, key: .init(serial: 1, clip: clip), t: 11)
        XCTAssertEqual(a.start, b.start)
        XCTAssertEqual(a.generation, b.generation)
        let c = heads.resolve(layer: layer, key: .init(serial: 2, clip: clip), t: 12)
        XCTAssertEqual(c.start, 12)
        XCTAssertNotEqual(c.generation, b.generation)
        heads.keep([other])
        XCTAssertEqual(heads.resolve(layer: layer, key: .init(serial: 2, clip: clip), t: 13).start, 13)
    }
}
