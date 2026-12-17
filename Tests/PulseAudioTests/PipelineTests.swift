import XCTest
import CoreAudio
import PulseCore
@testable import PulseAudio

/// Runs real audio (the built-in test-beat synth) through the full analysis
/// pipeline: onset bands → TempoTracker, plus FFT bands / spectrum / kick.
final class PipelineTests: XCTestCase {

    private func runOffline(bpm: Double, seconds: Double, start: Double = 812_345.5,
                            onFrame: (AudioFrame, Double) -> Void) {
        let sr = 48000.0
        let hop = HopAnalyzer.hopSize
        let analyzer = HopAnalyzer(sampleRate: sr)
        var synth = TestBeatSynth(bpm: bpm, sampleRate: sr)
        var buf = [Float](repeating: 0, count: hop)
        let hops = Int(seconds * sr) / hop
        for h in 0..<hops {
            buf.withUnsafeMutableBufferPointer { synth.render(into: $0.baseAddress!, count: hop) }
            let t = start + Double(h * hop) / sr
            let f = buf.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: t) }
            onFrame(f, Double((h + 1) * hop) / sr)
        }
    }

    func testOffline126BPMLocksWithin6Seconds() {
        let start = 812_345.5
        let period = 60.0 / 126
        var at6: AudioFrame?
        var firstInRange: Double?
        var sawBands = false
        var maxKick: Float = 0
        runOffline(bpm: 126, seconds: 8, start: start) { f, elapsed in
            if !f.hasTempo, elapsed > 0.5 { sawBands = sawBands || (f.bass > 0.1 && f.spectrum.max() > 0.1) }
            if f.hasTempo, (125.5...126.5).contains(f.bpm) { if firstInRange == nil { firstInRange = elapsed } } else { firstInRange = nil }
            if elapsed <= 6, elapsed > 6 - 0.011 { at6 = f }
            maxKick = max(maxKick, f.kick)
        }
        guard let f = at6 else { return XCTFail("no frame at 6 s") }
        // Phase: evaluate the clock at the true kick onsets around 6 s.
        let k = ((f.time - start) / period).rounded(.down)
        var worst = 0.0
        for j in 0..<4 {
            let kickTime = start + (k + Double(j)) * period
            worst = max(worst, phaseError(f.clock.beat(at: kickTime)))
        }
        print(String(format: "Offline 126: bpm %.3f at 6 s (stable in range from %.2f s), conf %.2f, phase err %.3f beat (%.1f ms)",
                     f.bpm, firstInRange ?? -1, f.confidence, worst, worst * period * 1000))
        XCTAssertTrue(f.hasTempo)
        XCTAssertTrue((125.5...126.5).contains(f.bpm), "bpm \(f.bpm)")
        XCTAssertLessThan(worst, 0.06)
        XCTAssertTrue(f.hasSignal)
        XCTAssertTrue(sawBands, "bands/spectrum must be published before a tempo exists")
        XCTAssertGreaterThan(maxKick, 0.8)
    }

    func testBandsAndKickFollowTheBeat() {
        // Kick envelope must peak right after kicks and be low just before them.
        let start = 1_000.0
        let period = 60.0 / 120
        var nearKick: [Float] = [], beforeKick: [Float] = []
        runOffline(bpm: 120, seconds: 6, start: start) { f, elapsed in
            guard elapsed > 2 else { return }
            let ph = ((f.time - start) / period).truncatingRemainder(dividingBy: 1)
            if ph < 0.06 { nearKick.append(f.kick) }
            if ph > 0.85 { beforeKick.append(f.kick) }
            XCTAssertTrue((0...1).contains(f.bass) && (0...1).contains(f.mid) && (0...1).contains(f.high) && (0...1).contains(f.level))
        }
        let avgNear = nearKick.reduce(0, +) / Float(nearKick.count)
        let avgBefore = beforeKick.reduce(0, +) / Float(beforeKick.count)
        XCTAssertGreaterThan(avgNear, 0.5)
        XCTAssertLessThan(avgBefore, 0.2)
    }

    func testSilenceHasNoSignal() {
        let analyzer = HopAnalyzer()
        let zeros = [Float](repeating: 0, count: 512)
        var f = AudioFrame()
        for h in 0..<400 { f = zeros.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: Double(h) * 512 / 48000) } }
        XCTAssertFalse(f.hasSignal)
        XCTAssertFalse(f.hasTempo)
        XCTAssertEqual(f.kick, 0)
    }

    func testLoudTimeStopsAdvancingWhenMusicStops() {
        let analyzer = HopAnalyzer()
        var rng = SystemRandomNumberGenerator()
        let noise = (0..<512).map { _ in Float.random(in: -0.3...0.3, using: &rng) }
        let zeros = [Float](repeating: 0, count: 512)
        var f = AudioFrame()
        for h in 0..<200 { f = noise.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: Double(h) * 512 / 48000) } }
        XCTAssertEqual(f.loudTime, f.time, accuracy: 0.05, "loud music keeps loudTime current")
        let lastLoud = f.loudTime
        for h in 200..<400 { f = zeros.withUnsafeBufferPointer { analyzer.process(hop: $0, startTime: Double(h) * 512 / 48000) } }
        XCTAssertLessThan(f.loudTime, lastLoud + 0.5, "silence must not refresh loudTime")
        XCTAssertGreaterThan(f.time - f.loudTime, 1.5)
    }

    func testAnchorTimestamps() {
        let a = [ClockAnchor(sampleIndex: 0, hostTime: 10, sampleRate: 48000),
                 ClockAnchor(sampleIndex: 4800, hostTime: 10.2, sampleRate: 48000)]
        XCTAssertEqual(AnalysisThread.time(ofSample: 2400, anchors: a)!.0, 10.05, accuracy: 1e-9)
        XCTAssertEqual(AnalysisThread.time(ofSample: 4800 + 480, anchors: a)!.0, 10.21, accuracy: 1e-9)
        let late = [ClockAnchor(sampleIndex: 1000, hostTime: 5, sampleRate: 1000)]
        XCTAssertEqual(AnalysisThread.time(ofSample: 500, anchors: late)!.0, 4.5, accuracy: 1e-9)
    }

    func testSinkRingAndAnchor() {
        let sink = CaptureSink(capacity: 4096)
        var data = [Float](repeating: 0.5, count: 256)
        data.withUnsafeMutableBufferPointer { sink.push(mono: $0.baseAddress!, count: 256, hostTime: 3, sampleRate: 48000) }
        data.withUnsafeMutableBufferPointer { sink.push(mono: $0.baseAddress!, count: 256, hostTime: 4, sampleRate: 48000) }
        XCTAssertEqual(sink.ring.available, 512)
        let a = sink.anchor.read()
        XCTAssertEqual(a.sampleIndex, 256)
        XCTAssertEqual(a.hostTime, 4)
        XCTAssertEqual(sink.callbacks.load(), 2)
    }
}

/// Live tests of the real `AudioEngine` with its threads.
@MainActor
final class AudioEngineLiveTests: XCTestCase {

    func testLiveTestBeatThroughEngine() async throws {
        let engine = AudioEngine()
        var s = AudioSettings()
        s.source = .testBeat
        s.testBPM = 126
        engine.start(s)
        XCTAssertEqual(engine.status.state, .running)
        let t0 = HostClock.now()
        var inRangeAt: Double?
        while HostClock.now() - t0 < 7.5 {
            try await Task.sleep(nanoseconds: 100_000_000)
            let f = engine.frames.latest()
            if f.hasTempo, (125.5...126.5).contains(f.bpm) { if inRangeAt == nil { inRangeAt = HostClock.now() - t0 } } else { inRangeAt = nil }
        }
        let f = engine.frames.latest()
        engine.tapTempo() // smoke: commands reach the analysis thread
        engine.setLocked(true)
        try await Task.sleep(nanoseconds: 200_000_000)
        let locked = engine.frames.latest()
        engine.stop()
        print(String(format: "Live engine 126: bpm %.3f conf %.2f, in range since %.2f s, signal %@, status %@",
                     f.bpm, f.confidence, inRangeAt ?? -1, f.hasSignal ? "yes" : "no", engine.status.state.rawValue))
        XCTAssertTrue(f.hasTempo)
        XCTAssertTrue((125.5...126.5).contains(f.bpm), "bpm \(f.bpm)")
        XCTAssertNotNil(inRangeAt)
        XCTAssertLessThan(inRangeAt ?? 99, 6.5)
        XCTAssertTrue(f.hasSignal)
        XCTAssertTrue(locked.locked)
        XCTAssertEqual(engine.status.state, .stopped)
    }

    func testInputDeviceListDoesNotCrash() {
        let devices = AudioEngine().availableInputDevices()
        print("Input devices: " + devices.map { "\($0.name) [\($0.inputChannels) ch]" }.joined(separator: ", "))
        XCTAssertTrue(devices.allSatisfy { $0.inputChannels > 0 && !$0.id.isEmpty })
    }

    /// Opt-in (may show a TCC prompt): PULSEDECK_LIVE_TAP=1 swift test --filter testProcessTapStart
    func testProcessTapStart() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PULSEDECK_LIVE_TAP"] == "1", "set PULSEDECK_LIVE_TAP=1")
        for target in [TapTarget.allSystem, .spotify] {
            let engine = AudioEngine()
            var s = AudioSettings()
            s.source = .processTap
            s.tapTarget = target
            engine.start(s)
            try await Task.sleep(nanoseconds: 6_000_000_000)
            let st = engine.status
            let f = engine.frames.latest()
            print("Process tap \(target): state=\(st.state.rawValue) source=\(st.sourceName) sr=\(st.sampleRate) " +
                  "message=\(st.message ?? "-") pane=\(st.permissionPane?.rawValue ?? "-") hasSignal=\(f.hasSignal) level=\(f.level)")
            engine.stop()
            XCTAssertEqual(engine.status.state, .stopped)
        }
    }
}
