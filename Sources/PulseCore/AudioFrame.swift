import Foundation
import QuartzCore

// MARK: - Host clock

/// All PulseDeck timestamps are seconds in the host-time domain used by
/// `CACurrentMediaTime()` (== mach_absolute_time converted to seconds). Audio
/// timestamps (`AudioTimeStamp.mHostTime`), CAMetalDisplayLink / CVDisplayLink
/// target times and the renderer all use this same domain.
public enum HostClock {
    private static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer, info.denom)
    }()

    @inline(__always) public static func now() -> Double { CACurrentMediaTime() }

    /// Converts mach host ticks (e.g. `AudioTimeStamp.mHostTime`) to seconds.
    @inline(__always) public static func seconds(fromHostTime ticks: UInt64) -> Double {
        let tb = timebase
        return Double(ticks) * Double(tb.numer) / Double(tb.denom) / 1_000_000_000.0
    }

    /// Converts seconds back to mach host ticks.
    @inline(__always) public static func hostTime(fromSeconds s: Double) -> UInt64 {
        let tb = timebase
        return UInt64(max(0, s) * 1_000_000_000.0 * Double(tb.denom) / Double(tb.numer))
    }
}

// MARK: - Beat clock

/// A snapshot of the tempo/phase model. Any thread can evaluate it at any host
/// time to get a smooth, extrapolated beat position (renderers evaluate it at
/// their own display presentation time, not at the audio analysis time).
///
/// `beat(at:) = (t − t0 − offset) / period`. Integer part = beat count,
/// fraction = phase. Bars are 4 beats with an integer `barOffset` that is set
/// by "resync downbeat" / tap tempo.
public struct BeatClock: Sendable, BitwiseCopyable, Equatable {
    /// Beats per minute (> 0).
    public var bpm: Double
    /// Host time (seconds) of a beat.
    public var t0: Double
    /// Latency compensation in seconds (from the latency slider, ms / 1000).
    public var offset: Double
    /// Beat index that is a downbeat ("1").
    public var barOffset: Int

    public init(bpm: Double = 120, t0: Double = 0, offset: Double = 0, barOffset: Int = 0) {
        self.bpm = bpm
        self.t0 = t0
        self.offset = offset
        self.barOffset = barOffset
    }

    @inline(__always) public var period: Double { 60.0 / max(bpm, 1e-6) }

    /// Continuous beat position at host time `t`.
    @inline(__always) public func beat(at t: Double) -> Double { (t - t0 - offset) / period }

    /// Fractional phase in [0, 1) at host time `t`.
    @inline(__always) public func beatPhase(at t: Double) -> Double {
        let b = beat(at: t)
        return b - b.rounded(.down)
    }

    /// Integer beat count at host time `t`.
    @inline(__always) public func beatCount(at t: Double) -> Int { Int(beat(at: t).rounded(.down)) }

    /// Continuous bar position at host time `t` (4 beats per bar, downbeat at integer values).
    @inline(__always) public func bar(at t: Double) -> Double { (beat(at: t) - Double(barOffset)) / 4.0 }

    /// Beat inside the bar, 0...3 (0 = downbeat).
    @inline(__always) public func beatInBar(at t: Double) -> Int {
        let b = beatCount(at: t) - barOffset
        return ((b % 4) + 4) % 4
    }

    /// Host time of the beat with (continuous) index `beat`.
    @inline(__always) public func time(ofBeat beat: Double) -> Double { t0 + offset + beat * period }
}

// MARK: - Audio frame

/// Everything the renderer / UI needs from the audio side, published lock-free
/// by the analysis thread (see `AudioFrameBus`) and read every frame.
public struct AudioFrame: Sendable, BitwiseCopyable {
    /// Host time (seconds) of the most recent analysed audio sample.
    public var time: Double
    /// Tempo/phase model. Evaluate it at your own presentation time.
    public var clock: BeatClock
    /// Tempo confidence 0...1 (smoothed).
    public var confidence: Float
    /// True when tempo is locked (manual lock).
    public var locked: Bool
    /// True when the input has meaningful signal (not silence).
    public var hasSignal: Bool
    /// True once a tempo estimate exists (≥ 3 s of data or a tap tempo).
    public var hasTempo: Bool

    /// True while players on the network (CDJs) are sending beats: music is playing somewhere, even if the audio source
    /// can't hear it. An Ableton Link session keeps counting when the music stops, so it only counts as long as the audio
    /// source has never heard anything (nothing is connected to it).
    public var externalPlaying: Bool
    /// True while `clock` comes from an external tempo source rather than from the audio.
    public var externalDriving: Bool

    /// Beat / bar position at `time` (convenience; prefer `clock.beat(at:)`).
    public var beat: Double
    public var bar: Double

    /// Band envelopes 0...1 (auto-gained, fast attack / slow release).
    public var bass: Float
    public var mid: Float
    public var high: Float
    public var level: Float
    /// Kick envelope 0...1 (spikes on low-band onsets, decays quickly).
    public var kick: Float
    /// Latest onset strength (raw onset function value, ≥ 0).
    public var onset: Float
    /// 64-bin log-spaced spectrum, 0...1 each (index 0 = lowest frequency).
    public var spectrum: SIMD64<Float>

    // Song structure (see `SongSection`)
    /// Raw `SongSection` value (stored as UInt8 to stay trivially copyable).
    public var sectionRaw: UInt8
    /// Host time when the current section started.
    public var sectionStart: Double
    /// Build-up progress 0...1 (rises through a build-up; 0 otherwise).
    public var buildup: Float
    /// Host time of the most recent detected drop (0 = none yet). Snapped to a downbeat.
    public var lastDropTime: Double
    /// Long-term loudness 0...1 relative to the track's recent loud sections.
    public var energy: Float
    /// Host time of the last analysis hop whose `level` was at least `Dynamics.loudLevel`
    /// (0 = never). `t − loudTime` = how long the music has been quiet.
    public var loudTime: Double

    // Microphone source only
    /// Input peak after gain in dBFS, with meter fall-off (−120 = nothing).
    public var inputPeakDb: Float
    /// Gain in use in dB (follows the music with auto gain).
    public var inputGainDb: Float
    /// Host time of the last clipped input (0 = never).
    public var inputClipTime: Double

    public init() {
        time = 0
        clock = BeatClock()
        confidence = 0
        locked = false
        hasSignal = false
        hasTempo = false
        externalPlaying = false
        externalDriving = false
        beat = 0
        bar = 0
        bass = 0; mid = 0; high = 0; level = 0; kick = 0; onset = 0
        spectrum = .zero
        sectionRaw = 0
        sectionStart = 0
        buildup = 0
        lastDropTime = 0
        energy = 0
        loudTime = 0
        inputPeakDb = -120
        inputGainDb = 0
        inputClipTime = 0
    }

    @inline(__always) public var bpm: Double { clock.bpm }

    public var section: SongSection {
        get { SongSection(rawValue: sectionRaw) ?? .normal }
        set { sectionRaw = newValue.rawValue }
    }
}

/// Lock-free "latest AudioFrame" mailbox. One writer (the audio analysis
/// thread), any number of readers (render threads, UI timer).
public final class AudioFrameBus: @unchecked Sendable {
    private let box = SeqLockBox<AudioFrame>(AudioFrame())

    public init() {}

    /// Analysis thread only (single writer).
    @inline(__always) public func publish(_ frame: AudioFrame) { box.write(frame) }

    /// Any thread, lock-free.
    @inline(__always) public func latest() -> AudioFrame { box.read() }

    /// Changes on every publish.
    public var version: UInt64 { box.version }
}

// MARK: - Song structure

/// Where the music is, structurally. Detected by the audio engine.
public enum SongSection: UInt8, Sendable, Codable, CaseIterable, Equatable {
    /// Full groove (kick present).
    case normal = 0
    /// Kick/bass gone: breakdown or intro/outro without a kick.
    case breakdown = 1
    /// Tension rising toward a drop (snare rolls, risers, filter sweeps).
    case buildup = 2
    /// The drop just hit (kick/bass back hard after a breakdown/build-up). Lasts a few bars, then becomes `.normal`.
    case drop = 3

    public var displayName: String {
        switch self {
        case .normal: "Groove"
        case .breakdown: "Breakdown"
        case .buildup: "Build-up"
        case .drop: "DROP"
        }
    }
}

// MARK: - Audio status / devices

public struct AudioStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case stopped, starting, running, failed
    }

    public var state: State
    /// Human-readable description of the active source, e.g. "Spotify (process tap)".
    public var sourceName: String
    public var sampleRate: Double
    /// Error / info text to show in the UI (nil when fine).
    public var message: String?
    /// When non-nil, the UI shows a button that opens this System Settings pane.
    public var permissionPane: PrivacyPane?
    /// Samples dropped because the ring buffer was full (diagnostic).
    public var droppedSamples: UInt64

    public init(state: State = .stopped, sourceName: String = "", sampleRate: Double = 0,
                message: String? = nil, permissionPane: PrivacyPane? = nil, droppedSamples: UInt64 = 0) {
        self.state = state
        self.sourceName = sourceName
        self.sampleRate = sampleRate
        self.message = message
        self.permissionPane = permissionPane
        self.droppedSamples = droppedSamples
    }
}

public struct AudioDeviceInfo: Sendable, Identifiable, Hashable {
    /// CoreAudio device UID (kAudioDevicePropertyDeviceUID).
    public var id: String
    public var name: String
    public var inputChannels: Int

    public init(id: String, name: String, inputChannels: Int) {
        self.id = id
        self.name = name
        self.inputChannels = inputChannels
    }
}
