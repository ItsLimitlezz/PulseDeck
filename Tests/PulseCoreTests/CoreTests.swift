import XCTest
import CoreAudio
@testable import PulseCore

final class CoreTests: XCTestCase {
    func testRingBufferRoundTrip() {
        let ring = SPSCFloatRing(capacity: 2048)
        var src = (0..<1500).map { Float($0) }
        XCTAssertEqual(src.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: $0.count) }, 1500)
        var dst = [Float](repeating: 0, count: 1000)
        XCTAssertEqual(dst.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: 1000) }, 1000)
        XCTAssertEqual(dst[999], 999)
        src = (0..<1500).map { Float($0 + 10_000) }
        // 500 left + capacity 2048 → only 1548 free
        let written = src.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(written, 1500)
        XCTAssertEqual(ring.available, 2000)
        XCTAssertEqual(ring.totalWritten, 3000)
    }

    func testDownmixInterleaved() {
        let ring = SPSCFloatRing(capacity: 1024)
        let stereo: [Float] = [1, 0, 0.5, 0.5, -1, 1]
        stereo.withUnsafeBufferPointer { _ = ring.writeDownmix(interleaved: $0.baseAddress!, frames: 3, channels: 2) }
        var out = [Float](repeating: 9, count: 3)
        _ = out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: 3) }
        XCTAssertEqual(out, [0.5, 0.5, 0])
    }

    func testSeqLockFrame() {
        let bus = AudioFrameBus()
        var f = AudioFrame()
        f.clock.bpm = 126
        f.spectrum[63] = 0.5
        bus.publish(f)
        let r = bus.latest()
        XCTAssertEqual(r.bpm, 126)
        XCTAssertEqual(r.spectrum[63], 0.5)
    }

    func testBeatClock() {
        let c = BeatClock(bpm: 120, t0: 10, offset: 0, barOffset: 1)
        XCTAssertEqual(c.beat(at: 11), 2, accuracy: 1e-9)
        XCTAssertEqual(c.beatInBar(at: 10.5), 0)  // beat 1 = downbeat
        XCTAssertEqual(c.bar(at: 10.5), 0, accuracy: 1e-9)
    }

    func testStrobeLimiter() {
        let s = SafetySettings()
        XCTAssertEqual(Playback.limitedFlashesPerBeat(requested: 4, bpm: 128, safety: s), 1)
        XCTAssertEqual(Playback.limitedFlashesPerBeat(requested: 1, bpm: 190, safety: s), 0.5)
    }

    func testAutoAdvance() {
        var l = Layer(name: "L")
        l.cells[0] = .generator(.plasma); l.cells[2] = .generator(.tunnel); l.cells[5] = .generator(.lasers)
        l.activeColumn = 0; l.autoAdvanceBars = 2; l.triggerBar = 10.3
        XCTAssertEqual(Playback.effectiveColumn(layer: l, layerIndex: 0, bar: 11.9), 0)
        XCTAssertEqual(Playback.effectiveColumn(layer: l, layerIndex: 0, bar: 12.0), 2)
        XCTAssertEqual(Playback.effectiveColumn(layer: l, layerIndex: 0, bar: 14.0), 5)
        XCTAssertEqual(Playback.effectiveColumn(layer: l, layerIndex: 0, bar: 16.0), 0)
    }

    func testWallLayout() {
        var w = WallSettings(); w.columns = 2; w.rows = 1; w.bezelMM = 20; w.panelWidthMM = 600
        let size = WallLayout.canvasSize(tileWidth: 1920, tileHeight: 1080, wall: w)
        XCTAssertEqual(size.width, 3904)  // 2*1920 + 64
        let r = WallLayout.tileRect(column: 1, row: 0, tileWidth: 1920, tileHeight: 1080, wall: w)
        XCTAssertEqual(r.minX, 1984.0 / 3904.0, accuracy: 1e-9)
    }

    func testShowCodableRoundTrip() throws {
        let s = Show.makeDefault()
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(Show.self, from: data)
        XCTAssertEqual(s, back)
    }
}

final class StageTests: XCTestCase {
    func testUVTransformMatchesStageUV() {
        var stage = StageSettings(); stage.width = 3640; stage.height = 1920
        let r = StageRegion(x: 2560, y: 0, width: 1080, height: 1920, angle: 17)
        let m = StageLayout.uvTransform(region: r, stage: stage)
        for (u, v) in [(0.0, 0.0), (1.0, 0.0), (0.3, 0.8), (1.0, 1.0)] {
            let p = StageLayout.stageUV(local: u, v, region: r, stage: stage)
            let x = Double(m[0]) * u + Double(m[2]) * v + Double(m[4])
            let y = Double(m[1]) * u + Double(m[3]) * v + Double(m[5])
            XCTAssertEqual(x, p.x, accuracy: 1e-5)
            XCTAssertEqual(y, p.y, accuracy: 1e-5)
        }
    }

    func testSideBySide() {
        let a = ScreenConfig(name: "A", width: 2560, height: 1440)
        let b = ScreenConfig(name: "B", width: 1080, height: 1920)
        let l = StageLayout.sideBySide([a, b])
        XCTAssertEqual(l.width, 3640); XCTAssertEqual(l.height, 1920)
        XCTAssertEqual(l.regions[a.id]?.y, 480)
        XCTAssertEqual(l.regions[b.id]?.x, 2560)
    }

    func testOldShowJSONStillDecodes() throws {
        // A show without the `stage` / `stageRegion` keys must still load.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Show.makeDefault())) as! [String: Any]
        json.removeValue(forKey: "stage")
        var screens = json["screens"] as! [[String: Any]]
        screens[0].removeValue(forKey: "stageRegion")
        json["screens"] = screens
        let data = try JSONSerialization.data(withJSONObject: json)
        let show = try JSONDecoder().decode(Show.self, from: data)
        XCTAssertFalse(show.stage.enabled)
        XCTAssertNil(show.screens[0].stageRegion)
    }
}

final class StageArrangementTests: XCTestCase {
    func testMixedScaleDisplaysDoNotOverlap() {
        // Retina 1280-pt-wide display (2560 px) left of a non-Retina vertical 1080×1920.
        let d1 = DisplayInfo(id: 1, name: "A", frame: CGRect(x: 0, y: 0, width: 1280, height: 720), pixelWidth: 2560, pixelHeight: 1440, isMain: true)
        let d2 = DisplayInfo(id: 2, name: "B", frame: CGRect(x: 1280, y: -1200, width: 1080, height: 1920), pixelWidth: 1080, pixelHeight: 1920, isMain: false)
        var a = ScreenConfig(name: "A", width: 2560, height: 1440); a.displayID = 1
        var b = ScreenConfig(name: "B", width: 1080, height: 1920); b.displayID = 2
        let l = StageLayout.fromDisplayArrangement([a, b], displays: [d1, d2])
        let ra = l.regions[a.id]!.rect, rb = l.regions[b.id]!.rect
        XCTAssertFalse(ra.insetBy(dx: 0.5, dy: 0.5).intersects(rb.insetBy(dx: 0.5, dy: 0.5)))
        XCTAssertEqual(ra.maxX, rb.minX, accuracy: 0.5)   // they touch, like in macOS
        XCTAssertEqual(ra.width / ra.height, 2560.0 / 1440.0, accuracy: 0.01)
        XCTAssertEqual(rb.width / rb.height, 1080.0 / 1920.0, accuracy: 0.01)
    }
}

final class DisplayMatchingTests: XCTestCase {
    private func display(_ id: UInt32, _ name: String, _ w: Int, _ h: Int, uuid: String?) -> DisplayInfo {
        DisplayInfo(id: id, name: name, frame: CGRect(x: 0, y: 0, width: w, height: h), pixelWidth: w, pixelHeight: h, isMain: false, uuid: uuid)
    }
    private lazy var wide = display(3, "Wide 27", 2560, 1440, uuid: "WIDE")
    private lazy var tall = display(2, "Tall 24", 1080, 1920, uuid: "TALL")

    private func output(_ id: UInt32?, _ name: String?, uuid: String? = nil) -> ScreenConfig {
        var s = ScreenConfig(name: "Main", width: 1080, height: 1920)
        s.displayID = id; s.displayName = name; s.displayUUID = uuid
        return s
    }

    /// The reported bug: saved as "id 3 = Tall", but id 3 is now the Wide one.
    func testOldShowWithReusedIDGoesToTheNamedDisplay() {
        let s = output(3, "Tall 24")
        XCTAssertEqual(s.assignedDisplay(in: [wide, tall])?.name, "Tall 24")
        let fixed = DisplayMatching.relink([s], displays: [wide, tall])[0]
        XCTAssertEqual(fixed.displayID, 2)
        XCTAssertEqual(fixed.displayUUID, "TALL")
        let l = StageLayout.fromDisplayArrangement([s], displays: [wide, tall])
        XCTAssertEqual(l.regions[s.id]!.rect.width, 1080, accuracy: 0.5)
    }

    func testUUIDWinsOverIDAndName() {
        let twin = display(5, "Tall 24", 1080, 1920, uuid: "TALL-2")
        XCTAssertEqual(output(2, "Tall 24", uuid: "TALL-2").assignedDisplay(in: [wide, tall, twin])?.id, 5)
    }

    func testDisconnectedDisplayNeverUsesAnotherMonitor() {
        XCTAssertNil(output(3, "Tall 24").assignedDisplay(in: [wide]))
        let s = output(3, "Tall 24", uuid: "TALL")
        XCTAssertNil(s.assignedDisplay(in: [wide]))
        XCTAssertEqual(DisplayMatching.relink([s], displays: [wide]), [s])   // comes back with the monitor
        XCTAssertNil(output(nil, nil).assignedDisplay(in: [wide, tall]))
    }

    func testNewUUIDOnAnotherPortIsAcceptedOnlyIfUnused() {
        let moved = output(9, "Tall 24", uuid: "OLD")
        XCTAssertEqual(DisplayMatching.relink([moved], displays: [wide, tall])[0].displayUUID, "TALL")
        let other = output(2, "Tall 24", uuid: "TALL")
        XCTAssertEqual(DisplayMatching.relink([moved, other], displays: [wide, tall])[0].displayUUID, "OLD")
    }

    func testWallTilesFollowTheirMonitors() throws {
        var s = output(nil, nil)
        s.wall.enabled = true
        s.wall.assign(display: tall, toTile: 1)
        let swapped = [display(2, "Wide 27", 2560, 1440, uuid: "WIDE"), display(3, "Tall 24", 1080, 1920, uuid: "TALL")]
        XCTAssertEqual(s.wall.tileDisplay(1, in: swapped)?.name, "Tall 24")
        XCTAssertEqual(DisplayMatching.relink([s], displays: swapped)[0].wall.tileDisplayIDs, [nil, 3])
    }

    func testOldWallSettingsWithoutUUIDsStillLoad() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(output(3, "Tall 24"))) as! [String: Any]
        var wall = json["wall"] as! [String: Any]
        wall["tileDisplayUUIDs"] = nil; wall["columns"] = 3
        json["wall"] = wall
        let s = try JSONDecoder().decode(ScreenConfig.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(s.wall.columns, 3)
        XCTAssertEqual(s.displayName, "Tall 24")
    }

    func testOrientationFollowsTheDisplay() {
        var s = output(nil, nil)
        s.matchOrientation(of: tall); XCTAssertEqual(s.width, 1080)
        s.matchOrientation(of: wide); XCTAssertEqual(s.width, 1920)
        s.matchOrientation(of: wide); XCTAssertEqual(s.width, 1920)
        s.rotation = .r90   // already portrait once rotated
        s.matchOrientation(of: tall); XCTAssertEqual(s.width, 1920)
    }
}

final class GenreLookTests: XCTestCase {
    func testApplyLookFillsColumnAndFX() {
        var s = Show.makeDefault()
        let look = GenreLook.named("Dubstep")!
        s.applyLook(look, toColumn: 5)
        XCTAssertEqual(s.layers[0].cells[5]?.content.generator, .wobble)
        XCTAssertEqual(s.layers[1].cells[5]?.content.generator, .glitchBlocks)
        XCTAssertNil(s.layers[2].cells[5])
        XCTAssertEqual(s.columnLooks[5], "Dubstep")
        s.fx.brightness = 1.4
        XCTAssertEqual(s.fxForTriggeredColumn(5)?.brightness, 1.4)
        XCTAssertEqual(s.fxForTriggeredColumn(5)?.glitch, look.fx.glitch)
        XCTAssertNil(s.fxForTriggeredColumn(4))
    }

    func testBankAndCodable() throws {
        var s = Show.makeDefault()
        s.applyGenreBank()
        XCTAssertEqual(s.columnLooks.compactMap { $0 }.count, 8)
        let back = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testOldGeneratorParamsDecode() throws {
        let json = #"{"hue1":0.1,"hue2":0.2,"speed":1,"intensity":1}"#.data(using: .utf8)!
        let p = try JSONDecoder().decode(GeneratorParams.self, from: json)
        XCTAssertEqual(p.saturation, 1)
        XCTAssertEqual(p.hue1, 0.1)
    }
}

final class DynamicsTests: XCTestCase {
    /// `loud`: host time the music was last loud (default: far future = playing right now).
    func frame(_ s: SongSection, buildup: Float = 0, level: Float = 0.5, drop: Double = 0,
               signal: Bool = true, loud: Double = 1e9) -> AudioFrame {
        var f = AudioFrame()
        f.clock = BeatClock(bpm: 120, t0: 0)
        f.section = s; f.buildup = buildup; f.level = level; f.lastDropTime = drop
        f.hasSignal = signal; f.loudTime = loud
        return f
    }

    func testQuietGapKillsFlashesAndCutsToBlack() {
        let s = DynamicsSettings()
        // 0.2 s into a quiet patch: too short (could be the space between kicks) → nothing changes.
        let brief = Dynamics.evaluate(frame: frame(.normal, loud: 9.8), settings: s, at: 10)
        XCTAssertTrue(brief.flashesAllowed)
        XCTAssertEqual(brief.brightness, 1)
        // 0.6 s of quiet: the gap before a drop → no flashes, no drop strobe, black.
        let gap = Dynamics.evaluate(frame: frame(.buildup, buildup: 1, drop: 9.5, loud: 9.4), settings: s, at: 10)
        XCTAssertTrue(gap.quietGap)
        XCTAssertFalse(gap.flashesAllowed)
        XCTAssertEqual(gap.dropStrobeRate, 0)
        XCTAssertEqual(gap.brightness, 0, accuracy: 1e-6)
        // A long quiet passage (8 s) is a breakdown: dim, not black, still no flashes.
        let long = Dynamics.evaluate(frame: frame(.normal, loud: 2), settings: s, at: 10)
        XCTAssertGreaterThan(long.brightness, 0.3)
        XCTAssertFalse(long.flashesAllowed)
        // The music comes back → everything is allowed again immediately.
        let back = Dynamics.evaluate(frame: frame(.drop, drop: 10, loud: 10), settings: s, at: 10.01)
        XCTAssertTrue(back.flashesAllowed)
        XCTAssertGreaterThan(back.dropFlash, 0.9)
    }

    func testSilenceStopsStrobesAndFadesToBlack() {
        let s = DynamicsSettings()
        let justStopped = Dynamics.evaluate(frame: frame(.drop, drop: 9, signal: false, loud: 9.4), settings: s, at: 10)
        XCTAssertFalse(justStopped.flashesAllowed)      // strobes stop at once…
        XCTAssertEqual(justStopped.dropStrobeRate, 0)
        XCTAssertGreaterThan(justStopped.brightness, 0.9)   // …the picture fades a moment later
        let stopped = Dynamics.evaluate(frame: frame(.normal, signal: false, loud: 5), settings: s, at: 10)
        XCTAssertTrue(stopped.silent)
        XCTAssertEqual(stopped.brightness, 0, accuracy: 1e-6)
        var keep = s; keep.blackoutOnSilence = false
        let lit = Dynamics.evaluate(frame: frame(.normal, signal: false, loud: 5), settings: keep, at: 10)
        XCTAssertEqual(lit.brightness, 1)
        XCTAssertFalse(lit.flashesAllowed)
        var off = s; off.quietStopsFlashes = false; off.blackoutOnSilence = false
        XCTAssertTrue(Dynamics.evaluate(frame: frame(.normal, signal: false, loud: 5), settings: off, at: 10).flashesAllowed)
    }

    func testBreakdownStopsEffects() {
        let st = Dynamics.evaluate(frame: frame(.breakdown), settings: DynamicsSettings(), at: 10)
        XCTAssertEqual(st.effectGain, 0)
        XCTAssertFalse(st.flashesAllowed)
        XCTAssertLessThan(st.brightness, 1)
    }

    func testBuildupRampsAndGapIsQuiet() {
        let s = DynamicsSettings()
        let early = Dynamics.evaluate(frame: frame(.buildup, buildup: 0.2), settings: s, at: 10)
        let late = Dynamics.evaluate(frame: frame(.buildup, buildup: 0.9), settings: s, at: 10)
        XCTAssertLessThan(early.effectGain, late.effectGain)
        let gap = Dynamics.evaluate(frame: frame(.buildup, buildup: 0.95, level: 0.01), settings: s, at: 10)
        XCTAssertEqual(gap.effectGain, 0)
    }

    func testDropHitAndBurstDecay() {
        let s = DynamicsSettings()
        let onDrop = Dynamics.evaluate(frame: frame(.drop, drop: 10), settings: s, at: 10.01)
        XCTAssertGreaterThan(onDrop.dropFlash, 0.9)
        XCTAssertGreaterThan(onDrop.effectGain, 1)
        let later = Dynamics.evaluate(frame: frame(.normal, drop: 10), settings: s, at: 10 + 8 * 0.5)
        XCTAssertEqual(later.dropBurst, 0)
        XCTAssertEqual(later.effectGain, 1)
    }

    func testDropStrobeRunsForItsBarsThenStops() {
        var s = DynamicsSettings(); s.dropStrobeBars = 2   // 120 BPM: 2 bars = 4 s
        let on = Dynamics.evaluate(frame: frame(.drop, drop: 10), settings: s, at: 11)
        XCTAssertEqual(on.dropStrobeRate, 1)
        XCTAssertTrue(on.flashesAllowed)
        XCTAssertEqual(Dynamics.evaluate(frame: frame(.normal, drop: 10), settings: s, at: 14.1).dropStrobeRate, 0)
        // Falls back into a breakdown → strobe stops immediately.
        XCTAssertEqual(Dynamics.evaluate(frame: frame(.breakdown, drop: 10), settings: s, at: 11).dropStrobeRate, 0)
        s.dropStrobe = false
        XCTAssertEqual(Dynamics.evaluate(frame: frame(.drop, drop: 10), settings: s, at: 11).dropStrobeRate, 0)
        // Old show files without the new keys still decode, with the strobe on.
        let old = try! JSONDecoder().decode(DynamicsSettings.self, from: #"{"enabled":true}"#.data(using: .utf8)!)
        XCTAssertTrue(old.dropStrobe)
    }

    func testDisabled() {
        var s = DynamicsSettings(); s.enabled = false
        XCTAssertEqual(Dynamics.evaluate(frame: frame(.breakdown), settings: s, at: 1).effectGain, 1)
    }
}

final class MicSettingsTests: XCTestCase {
    func testOldAudioSettingsDecode() throws {
        let json = #"{"source":"inputDevice","tapTarget":"spotify","inputDeviceUID":"BlackHole2ch_UID","testBPM":126,"bpmMin":80,"bpmMax":160,"latencyMs":25,"autoStart":true}"#
        let a = try JSONDecoder().decode(AudioSettings.self, from: Data(json.utf8))
        XCTAssertEqual(a.source, .inputDevice)
        XCTAssertEqual(a.inputDeviceUID, "BlackHole2ch_UID")
        XCTAssertEqual(a.latencyMs, 25)
        XCTAssertNil(a.micDeviceUID)
        XCTAssertTrue(a.micAutoGain)
        XCTAssertEqual(a.micGainDb, 0)
    }

    func testMicSettingsRoundTrip() throws {
        var a = AudioSettings()
        a.source = .microphone
        a.micDeviceUID = "BuiltInMicrophoneDevice"
        a.micAutoGain = false
        a.micGainDb = 18
        a.inputDeviceUID = "other"
        XCTAssertEqual(try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(a)), a)
    }

    func testMicrophoneIsItsOwnSource() {
        XCTAssertEqual(AudioSourceKind.microphone.displayName, "Microphone")
        XCTAssertNotEqual(AudioSourceKind.microphone, .inputDevice)
        XCTAssertTrue(AudioSourceKind.allCases.contains(.microphone))
    }
}

final class ExtendedFXTests: XCTestCase {
    func testOldFXJSONDecodes() throws {
        let json = #"{"zoomPulse":0.5,"rgbSplit":0,"kaleidoSegments":0,"mirror":"off","hueShift":0,"hueSpinPerBar":0,"strobe":"off","invertEveryBeats":0,"trails":0,"glitch":0,"pump":0,"vignette":0.2,"brightness":1,"blackout":false}"#
        let fx = try JSONDecoder().decode(FXSettings.self, from: json.data(using: .utf8)!)
        XCTAssertEqual(fx.zoomPulse, 0.5)
        XCTAssertEqual(fx.edgeGlow, 0)
        XCTAssertEqual(fx.tile, 0)
    }

    func testNewPresetsExist() {
        let names = Set(FXPreset.all.map(\.name))
        for n in ["Neon Edges", "VHS Tape", "Mosaic", "Zoom Blur", "Ripple", "Swirl Trip", "Shake", "Bloom Dream",
                  "Film Noir", "Halftone Pop", "Tiled", "Fisheye Punch", "Thermal"] {
            XCTAssertTrue(names.contains(n), n)
        }
        XCTAssertEqual(GeneratorKind.allCases.count, 42)
        XCTAssertNotNil(GenreLook.named("Industrial"))
        XCTAssertNotNil(GenreLook.named("Warehouse"))
        XCTAssertNotNil(GenreLook.named("Hypnotic"))
        // New generators are appended, so saved shows keep their shader indices.
        XCTAssertEqual(GeneratorKind.scribbleSphere.shaderIndex, 36)
        XCTAssertEqual(GeneratorKind.crossGrid.shaderIndex, 41)
    }
}
