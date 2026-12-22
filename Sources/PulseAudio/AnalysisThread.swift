import Foundation
import CoreAudio
import Accelerate
import os
import PulseCore

/// Maps a ring sample index to a host time: the sample at `sampleIndex` was
/// captured at `hostTime`; later samples follow at `sampleRate`.
struct ClockAnchor: Sendable, BitwiseCopyable {
    var sampleIndex: UInt64 = 0
    var hostTime: Double = 0
    var sampleRate: Double = 0
}

/// One capture session's lock-free hand-off to the analysis thread.
///
/// Synchronization: exactly one producer at a time (the active capture
/// callback) calls `push*`; the analysis thread is the only consumer. `push*`
/// is real-time safe: one seqlock store of the clock anchor followed by a
/// lock-free ring write — no locks, no allocation.
final class CaptureSink: @unchecked Sendable {
    let ring: SPSCFloatRing
    let anchor = SeqLockBox<ClockAnchor>(ClockAnchor())
    /// Number of producer callbacks (diagnostics: "is the device delivering?").
    let callbacks = AtomicU64(0)

    init(capacity: Int = 1 << 17) {
        ring = SPSCFloatRing(capacity: capacity)
    }

    @inline(__always)
    func push(_ abl: UnsafePointer<AudioBufferList>, frames: Int, hostTime: Double, sampleRate: Double) {
        guard frames > 0 else { return }
        anchor.write(ClockAnchor(sampleIndex: ring.totalWritten, hostTime: hostTime, sampleRate: sampleRate))
        ring.writeDownmix(abl, frames: frames)
        callbacks.add(1)
    }

    @inline(__always)
    func push(mono: UnsafePointer<Float>, count: Int, hostTime: Double, sampleRate: Double) {
        guard count > 0 else { return }
        anchor.write(ClockAnchor(sampleIndex: ring.totalWritten, hostTime: hostTime, sampleRate: sampleRate))
        ring.write(mono, count: count)
        callbacks.add(1)
    }

    @inline(__always)
    func push(interleavedInt16 src: UnsafePointer<Int16>, frames: Int, channels: Int, hostTime: Double, sampleRate: Double) {
        guard frames > 0 else { return }
        anchor.write(ClockAnchor(sampleIndex: ring.totalWritten, hostTime: hostTime, sampleRate: sampleRate))
        ring.writeDownmix(interleavedInt16: src, frames: frames, channels: channels)
        callbacks.add(1)
    }
}

/// Dedicated high-priority analysis thread: drains the active `CaptureSink`
/// in 512-sample hops, runs `HopAnalyzer`, publishes to the `AudioFrameBus`.
///
/// Synchronization:
/// - `shared` (an unfair lock) guards the attached sink, its generation and the
///   command queue. Only the main actor and the analysis thread take it; the
///   capture callbacks never do.
/// - Monitoring values are atomics written by the analysis thread and read by
///   the main actor.
/// - Everything inside `run()` is owned by the analysis thread.
final class AnalysisThread: @unchecked Sendable {
    private struct Shared {
        var sink: CaptureSink?
        var generation = 0
        var commands: [AnalysisCommand] = []
        var running = true
    }

    let frames: AudioFrameBus
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private let started = AtomicBool(false)
    private let exited = DispatchSemaphore(value: 0)

    // Monitoring (written by the analysis thread).
    /// `HostClock.now()` when the last hop was analysed.
    let lastHopWallTime = AtomicDouble(0)
    /// `HostClock.now()` when the last hop that was not digital silence was analysed.
    let lastSoundWallTime = AtomicDouble(0)
    let analysedSamples = AtomicU64(0)
    let sampleRate = AtomicDouble(0)
    /// Raw `ExternalClockState`.
    private let externalStateRaw = AtomicU64(0)
    var externalState: ExternalClockState { ExternalClockState(rawValue: UInt8(externalStateRaw.load())) ?? .off }

    init(frames: AudioFrameBus) {
        self.frames = frames
    }

    func startIfNeeded() {
        guard !started.load() else { return }
        started.store(true)
        let t = Thread { [self] in self.run() }
        t.name = "PulseDeck.AudioAnalysis"
        t.qualityOfService = .userInteractive
        t.stackSize = 1 << 20
        t.start()
    }

    /// Attaches a new capture session (or nil). The analysis state resets.
    func attach(_ sink: CaptureSink?) {
        shared.withLock {
            $0.sink = sink
            $0.generation += 1
        }
        let now = HostClock.now()
        lastHopWallTime.store(now)
        lastSoundWallTime.store(now)
        analysedSamples.store(0)
    }

    func send(_ command: AnalysisCommand) {
        shared.withLock { $0.commands.append(command) }
    }

    /// Stops the thread and waits for it to exit.
    func shutdown() {
        guard started.load() else { return }
        shared.withLock { $0.running = false }
        exited.wait()
        started.store(false)
        shared.withLock { $0.running = true }
    }

    // MARK: Thread body

    private func run() {
        let hop = HopAnalyzer.hopSize
        let analyzer = HopAnalyzer()
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: hop)
        buffer.initialize(repeating: 0, count: hop)
        defer {
            buffer.deallocate()
            exited.signal()
        }
        var sink: CaptureSink?
        var generation = -1
        var anchors = [ClockAnchor]()
        anchors.reserveCapacity(64)
        var anchorVersion: UInt64 = 0
        var commands: [AnalysisCommand] = []
        commands.reserveCapacity(16)
        var lastIdlePublish = 0.0

        while true {
            let (running, newSink, newGeneration, pending) = shared.withLock { st -> (Bool, CaptureSink?, Int, [AnalysisCommand]) in
                var c: [AnalysisCommand] = []
                if !st.commands.isEmpty {
                    c = st.commands
                    st.commands.removeAll(keepingCapacity: true)
                }
                return (st.running, st.sink, st.generation, c)
            }
            commands.append(contentsOf: pending)
            if !running { break }
            if newGeneration != generation {
                generation = newGeneration
                sink = newSink
                analyzer.resetSignalState()
                anchors.removeAll(keepingCapacity: true)
                anchorVersion = 0
            }
            if !commands.isEmpty {
                for c in commands { analyzer.apply(c) }
                commands.removeAll(keepingCapacity: true)
                frames.publish(analyzer.refreshedFrame())
            }

            var processed = false
            if let sink {
                let ring = sink.ring
                while ring.available >= hop {
                    let index = ring.totalRead
                    ring.read(into: buffer, count: hop)
                    // The anchor for these samples was stored before they were written.
                    let v = sink.anchor.version
                    if v != anchorVersion {
                        anchorVersion = v
                        let a = sink.anchor.read()
                        if a.sampleRate > 0 {
                            if anchors.count == 64 { anchors.removeFirst() }
                            anchors.append(a)
                        }
                    }
                    guard let (t, sr) = Self.time(ofSample: index, anchors: anchors) else { continue }
                    analyzer.setSampleRate(sr)
                    let f = analyzer.process(hop: UnsafeBufferPointer(start: buffer, count: hop), startTime: t)
                    frames.publish(f)
                    processed = true

                    var peak: Float = 0
                    vDSP_maxmgv(buffer, 1, &peak, vDSP_Length(hop))
                    let now = HostClock.now()
                    lastHopWallTime.store(now)
                    if peak > 1e-7 { lastSoundWallTime.store(now) }
                    analysedSamples.add(UInt64(hop))
                    sampleRate.store(sr)
                }
            }
            if !processed {
                let now = HostClock.now()
                if now - lastHopWallTime.load() > 0.1, now - lastIdlePublish > 1.0 / 30 {
                    lastIdlePublish = now
                    frames.publish(analyzer.idleFrame(decay: 0.85))
                }
                usleep(sink == nil ? 5000 : 1500)
            }
            externalStateRaw.store(UInt64(analyzer.external.state.rawValue))
        }
    }

    /// Host time of sample `index` using the newest anchor at or before it
    /// (or extrapolating back from the oldest one).
    @inline(__always)
    static func time(ofSample index: UInt64, anchors: [ClockAnchor]) -> (Double, Double)? {
        guard var best = anchors.last else { return nil }
        if best.sampleIndex > index {
            best = anchors[0]
            for a in anchors.reversed() where a.sampleIndex <= index { best = a; break }
        }
        let delta = Double(Int64(bitPattern: index &- best.sampleIndex))
        return (best.hostTime + delta / best.sampleRate, best.sampleRate)
    }
}
