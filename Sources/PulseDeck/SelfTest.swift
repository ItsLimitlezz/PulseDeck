import Foundation
import AppKit
import PulseCore
import PulseAudio

/// `PulseDeck --selftest-tempo 126`: runs the built-in test beat headless and
/// checks the acceptance criterion (125.5–126.5 within 6 s, beat phase on kicks).
@MainActor
enum SelfTest {
    /// `PulseDeck --monitor-tempo [seconds] [spotify|system]`: logs the live
    /// process-tap tempo (BPM, confidence, beat) twice a second. Diagnostic only.
    static func monitorTempo(seconds: Double, target: TapTarget, audio: AudioEngine) {
        var settings = AudioSettings()
        settings.source = .processTap
        settings.tapTarget = target
        audio.start(settings)
        let start = HostClock.now()
        Task { @MainActor in
            while HostClock.now() - start < seconds {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let f = audio.frames.latest()
                print(String(format: "t=%6.1fs  bpm=%7.2f  conf=%.2f  bar=%7.2f  level=%.2f  %-9@ build=%.2f  %@",
                             HostClock.now() - start, f.bpm, f.confidence, f.clock.bar(at: HostClock.now()), f.level,
                             f.section.displayName, f.buildup, audio.status.message ?? audio.status.state.rawValue))
                fflush(stdout)
            }
            audio.stop()
            exit(0)
        }
    }

    static func runTempo(bpm: Double, audio: AudioEngine) {
        var settings = AudioSettings()
        settings.source = .testBeat
        settings.testBPM = bpm
        settings.bpmMin = bpm > 160 ? 120 : 80
        settings.bpmMax = bpm > 160 ? 200 : 160
        audio.start(settings)
        let start = HostClock.now()
        let tolerance = 0.5
        let frames = audio.frames

        // Sample the bus at ~500 Hz on a background thread to find kick onsets.
        let sampler = KickSampler(frames: frames)
        sampler.start()

        Task { @MainActor in
            var lockedAt: Double?
            while true {
                try? await Task.sleep(nanoseconds: 250_000_000)
                let f = frames.latest()
                let elapsed = HostClock.now() - start
                let ok = f.hasTempo && abs(f.bpm - bpm) <= tolerance
                if ok, lockedAt == nil { lockedAt = elapsed }
                if !ok { lockedAt = nil }
                print(String(format: "t=%5.2fs  bpm=%7.2f  conf=%.2f  beat=%8.2f  tempo=%@  status=%@",
                             elapsed, f.bpm, f.confidence, f.clock.beat(at: HostClock.now()),
                             f.hasTempo ? "yes" : "no", audio.status.state.rawValue))
                guard elapsed >= 10 else { continue }
                sampler.stop()
                let phase = sampler.phaseErrors(clock: frames.latest().clock, after: start + 6)
                let meanAbs = phase.isEmpty ? 1 : phase.map { abs($0) }.reduce(0, +) / Double(phase.count)
                let passTempo = (lockedAt ?? 99) <= 6.0
                let passPhase = !phase.isEmpty && meanAbs < 0.08
                print(String(format: "RESULT tempo: %@ (stable within ±%.1f from t=%@s)", passTempo ? "PASS" : "FAIL",
                             tolerance, lockedAt.map { String(format: "%.2f", $0) } ?? "never"))
                print(String(format: "RESULT phase: %@ (%d kicks, mean |phase error| = %.3f beat)",
                             passPhase ? "PASS" : "FAIL", phase.count, meanAbs))
                audio.stop()
                exit(passTempo && passPhase ? 0 : 1)
            }
        }
    }
}

/// Polls the AudioFrameBus and records the analysis time of each kick-envelope rise.
final class KickSampler: @unchecked Sendable {
    private let frames: AudioFrameBus
    private let lock = NSLock()
    private var kickTimes: [Double] = []
    private var running = true
    private var thread: Thread?

    init(frames: AudioFrameBus) { self.frames = frames }

    func start() {
        let t = Thread { [self] in
            var prevKick: Float = 0
            var lastHit = 0.0
            while true {
                lock.lock(); let r = running; lock.unlock()
                if !r { break }
                let f = frames.latest()
                if f.kick > 0.5 && prevKick < 0.35 && f.time - lastHit > 0.2 {
                    lastHit = f.time
                    lock.lock(); kickTimes.append(f.time); lock.unlock()
                }
                prevKick = f.kick
                usleep(2000)
            }
        }
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    func stop() { lock.lock(); running = false; lock.unlock() }

    /// Signed phase error (−0.5…0.5 beat) of each kick after `after`.
    func phaseErrors(clock: BeatClock, after: Double) -> [Double] {
        lock.lock(); let times = kickTimes; lock.unlock()
        // Analysis time is the end of the hop that contains the kick; the latency
        // offset is the user's compensation, not a property of the test beat, so
        // evaluate without it.
        var c = clock
        c.offset = 0
        return times.filter { $0 > after }.map { t in
            let p = c.beatPhase(at: t)
            return p > 0.5 ? p - 1 : p
        }
    }
}
