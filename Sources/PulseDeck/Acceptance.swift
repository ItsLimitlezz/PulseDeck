import Foundation
import AppKit
import PulseCore
import PulseAudio
import PulseRender
import PulseUI

/// `PulseDeck --acceptance <dir>`: drives the real app through the acceptance
/// scenarios and writes PNG snapshots + `acceptance.log` into `<dir>`.
/// Uses the built-in test beat (126 BPM) so results are deterministic.
@MainActor
enum Acceptance {
    static func run(outDir: URL, container: AppContainer) {
        guard let model = container.model, let render = container.render else {
            print("acceptance: renderer unavailable: \(container.startupError ?? "?")")
            exit(2)
        }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let runner = Runner(outDir: outDir, model: model, render: render, audio: container.audio)
        Task { @MainActor in
            await runner.run()
            exit(runner.failures == 0 ? 0 : 1)
        }
    }

    @MainActor
    final class Runner {
        let outDir: URL
        let model: AppModel
        let render: RenderEngine
        let audio: AudioEngine
        var failures = 0
        var log: [String] = []

        init(outDir: URL, model: AppModel, render: RenderEngine, audio: AudioEngine) {
            self.outDir = outDir
            self.model = model
            self.render = render
            self.audio = audio
        }

        func say(_ s: String) {
            print(s)
            log.append(s)
            try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("acceptance.log"), atomically: true, encoding: .utf8)
        }

        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            say("\(ok ? "PASS" : "FAIL")  \(what)")
        }

        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

        var frame: AudioFrame { audio.frames.latest() }

        /// Waits until the beat phase at "now" (with latency) is close to `phase`.
        func wait(untilPhase phase: Double) async {
            for _ in 0..<400 {
                let p = frame.clock.beatPhase(at: HostClock.now())
                let d = abs(p - phase)
                if min(d, 1 - d) < 0.03 { return }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }

        @discardableResult
        func snap(_ screen: UUID, _ name: String) -> Double? {
            guard let img = render.snapshot(screenID: screen) else {
                say("  (no snapshot for \(name))")
                return nil
            }
            let rep = NSBitmapImageRep(cgImage: img)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: outDir.appendingPathComponent("\(name).png"))
            }
            return Self.meanLuma(img)
        }

        static func meanLuma(_ img: CGImage) -> Double {
            let w = 64, h = 64
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            var sum = 0.0
            for i in stride(from: 0, to: px.count, by: 4) {
                sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
            }
            return sum / Double(w * h) / 255
        }

        func run() async {
            say("PulseDeck acceptance — \(Date())")
            model.bootstrap()
            await sleep(0.5)

            // ---------- 2. Test beat at 126 BPM ----------
            var show = Show.makeDefault()
            show.audio.source = .testBeat
            show.audio.testBPM = 126
            show.audio.autoStart = true
            show.screens = []
            show.layers = (0..<Show.layerCount).map { Layer(name: "Layer \($0 + 1)") }
            model.show = show
            model.startAudio()
            let t0 = HostClock.now()
            var inRangeSince: Double?
            while HostClock.now() - t0 < 8 {
                await sleep(0.25)
                let f = frame
                let ok = f.hasTempo && abs(f.bpm - 126) <= 0.5
                if ok { if inRangeSince == nil { inRangeSince = HostClock.now() - t0 } } else { inRangeSince = nil }
            }
            say(String(format: "  bpm=%.2f conf=%.2f", frame.bpm, frame.confidence))
            check((inRangeSince ?? 99) <= 6, String(format: "test beat 126 BPM reads 125.5–126.5 within 6 s (from %.2f s)", inRangeSince ?? -1))

            // ---------- 4. 1080×1920 output, two videos + generator, column triggers, FX ----------
            let clips = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/testclips")
            let bars = clips.appendingPathComponent("bars_h264.mov")
            let orbs = clips.appendingPathComponent("orbs_hevc.mov")
            let haveClips = FileManager.default.fileExists(atPath: bars.path) && FileManager.default.fileExists(atPath: orbs.path)
            check(haveClips, "test clips present in build/testclips")

            let mainID = model.addScreen(preset: ResolutionPreset.all[0])
            let vertID = model.addScreen(preset: ResolutionPreset.all[1])
            model.setCell(layer: 0, column: 0, clip: .video(bars))
            model.setCell(layer: 0, column: 1, clip: .video(orbs))
            var tunnel = Clip.generator(.tunnel)
            tunnel.params.intensity = 0.8
            model.setCell(layer: 1, column: 0, clip: tunnel)
            model.setCell(layer: 1, column: 1, clip: .generator(.beatRings))
            model.show.layers[1].blend = .screen
            model.show.layers[1].opacity = 0.8
            model.triggerColumn(0)
            render.setPreviewScreen(vertID)
            await sleep(2.0)
            check(render.snapshot(screenID: vertID).map { $0.width == 1080 && $0.height == 1920 } ?? false,
                  "vertical output renders at 1080×1920")
            snap(mainID, "4a_main_col0")
            snap(vertID, "4a_vertical_col0")

            // FX responding to the beat: pump + zoom pulse → frames on the beat vs off-beat differ.
            model.show.fx.pump = 1.0
            model.show.fx.zoomPulse = 0.6
            model.show.fx.rgbSplit = 0.5
            await sleep(0.5)
            var onBeat: [Double] = [], offBeat: [Double] = []
            for i in 0..<3 {
                await wait(untilPhase: 0.02)
                if let l = snap(vertID, "4b_vertical_onbeat_\(i)") { onBeat.append(l) }
                await wait(untilPhase: 0.55)
                if let l = snap(vertID, "4b_vertical_offbeat_\(i)") { offBeat.append(l) }
            }
            let on = onBeat.reduce(0, +) / Double(max(onBeat.count, 1))
            let off = offBeat.reduce(0, +) / Double(max(offBeat.count, 1))
            say(String(format: "  pump: on-beat luma %.3f vs off-beat %.3f", on, off))
            check(abs(on - off) > 0.02, "FX (pump/zoom) respond to the beat on the vertical output")

            model.triggerColumn(1)
            await sleep(1.0)
            snap(mainID, "4c_main_col1")
            snap(vertID, "4c_vertical_col1")
            model.show.fx = FXSettings()

            // ---------- 5. Light mode: chase + strobe, LED look, 2×1 wall ----------
            var chase = Clip.generator(.lightChase)
            chase.params.fixtures = 8
            chase.params.chasePattern = .leftToRight
            chase.params.white = false
            model.setCell(layer: 0, column: 2, clip: chase)
            var strobe = Clip.generator(.lightStrobe)
            strobe.params.strobeRate = .quarter
            model.setCell(layer: 1, column: 2, clip: strobe)
            model.show.layers[1].blend = .add
            model.show.layers[1].opacity = 1
            model.triggerColumn(2)
            await sleep(1.0)
            var chaseLumas: [Double] = []
            for i in 0..<4 {
                await wait(untilPhase: 0.3)
                snap(mainID, "5a_chase_beat\(i)")
                await wait(untilPhase: 0.02)
                if let l = snap(mainID, "5a_chase_strobe_onbeat\(i)") { chaseLumas.append(l) }
            }
            say("  strobe on-beat lumas: \(chaseLumas.map { String(format: "%.2f", $0) })")

            if let idx = model.show.screens.firstIndex(where: { $0.id == mainID }) {
                model.show.screens[idx].led.enabled = true
                model.show.screens[idx].led.ledsAcross = 48
            }
            model.triggerColumn(0)
            await sleep(1.0)
            snap(mainID, "5b_led_wall_look")

            var wall = ScreenConfig(name: "Wall 2×1", width: 1280, height: 720)
            wall.wall.enabled = true
            wall.wall.columns = 2
            wall.wall.rows = 1
            wall.wall.bezelMM = 30
            wall.wall.tileDisplayIDs = [nil, nil]
            model.show.screens.append(wall)
            await sleep(1.5)
            if let img = render.snapshot(screenID: wall.id) {
                let expect = WallLayout.canvasSize(tileWidth: 1280, tileHeight: 720, wall: wall.wall)
                check(img.width == expect.width && img.height == expect.height,
                      "2×1 wall renders one canvas \(img.width)×\(img.height) (expected \(expect.width)×\(expect.height) incl. bezels)")
            } else {
                check(false, "2×1 wall snapshot")
            }
            snap(wall.id, "5c_wall_canvas")

            // ---------- Stage mapping: landscape + vertical screens share one canvas ----------
            model.show.screens.removeAll { $0.id == wall.id }
            model.show.screens = model.show.screens.map { var s = $0; s.led.enabled = false; return s }
            let mapped = model.show.screens.filter { $0.id == mainID || $0.id == vertID }
            let layout = StageLayout.sideBySide(mapped)
            model.show.stage.enabled = true
            model.show.stage.width = layout.width
            model.show.stage.height = layout.height
            for i in model.show.screens.indices {
                model.show.screens[i].stageRegion = layout.regions[model.show.screens[i].id]
            }
            model.setCell(layer: 0, column: 3, clip: .generator(.tunnel))
            var lasers = Clip.generator(.lasers)
            lasers.params.hue1 = 0.85
            model.setCell(layer: 1, column: 3, clip: lasers)
            model.triggerColumn(3)
            render.setPreviewScreen(RenderEngine.stagePreviewID)
            await sleep(1.5)
            if let stageImg = render.snapshot(screenID: RenderEngine.stagePreviewID) {
                check(stageImg.width == layout.width && stageImg.height == layout.height,
                      "stage canvas renders at \(stageImg.width)×\(stageImg.height) (expected \(layout.width)×\(layout.height))")
            } else {
                check(false, "stage canvas snapshot")
            }
            snap(RenderEngine.stagePreviewID, "6_stage_canvas")
            snap(mainID, "6_stage_main_patch")
            snap(vertID, "6_stage_vertical_patch")
            await sleep(1.0)

            let stats = render.stats
            for (id, fps) in stats.fps {
                let name = model.show.screens.first { $0.id == id }?.name ?? id.uuidString
                say(String(format: "  fps %@: %.1f", name, fps))
            }
            say(String(format: "  GPU %.2f ms/frame", stats.gpuMilliseconds))

            say(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
            // Leave windows up briefly so they can be inspected/screenshotted.
            await sleep(Double(ProcessInfo.processInfo.environment["PULSEDECK_ACCEPTANCE_HOLD"] ?? "1") ?? 1)
            audio.stop()
        }
    }
}
