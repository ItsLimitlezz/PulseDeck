import Foundation

/// Where tempo and beat phase come from. This is separate from `AudioSourceKind`: the audio source always supplies
/// the bands, kick and song sections, and its own tempo is the fallback when an external source goes quiet.
public enum TempoSourceKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Beat tracking on the audio source.
    case audio
    /// Beats broadcast by CDJs on the local network (experimental, listen-only).
    case proDJLink
    /// The tempo and bar shared by the apps in an Ableton Link session on the local network.
    case abletonLink

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .audio: "Audio"
        case .proDJLink: "PRO DJ LINK"
        case .abletonLink: "Ableton Link"
        }
    }
}

/// One timing report from an external source, whatever its protocol: "at host time `time` the source was at beat
/// `position` of its bar, running at `bpm`".
public struct TimingObservation: Sendable, Equatable {
    /// Host seconds (`HostClock`) when the report was received.
    public var time: Double
    public var bpm: Double
    /// Beats since the downbeat, 0..<4. The fraction is the beat phase (0 for "a beat starts now").
    public var position: Double
    /// False when the source only knows beats, not bars (the integer part of `position` is then ignored).
    public var knowsBar: Bool
    /// Identifies the player / peer; a change re-anchors the clock at once.
    public var sourceID: Int
    /// True when a report means music is playing, as from a CDJ. An Ableton Link session keeps counting in silence.
    public var playing: Bool

    public init(time: Double, bpm: Double, position: Double, knowsBar: Bool = true, sourceID: Int = 0,
                playing: Bool = true) {
        self.time = time
        self.bpm = bpm
        self.position = position
        self.knowsBar = knowsBar
        self.sourceID = sourceID
        self.playing = playing
    }
}

/// What the external clock is doing.
public enum ExternalClockState: UInt8, Sendable, Equatable {
    /// No external tempo source selected.
    case off = 0
    /// Selected, but no usable beats: audio analysis drives.
    case searching = 1
    /// Following the source.
    case following = 2
    /// The beats stopped a moment ago: the clock runs on at the last tempo.
    case holding = 3
    /// LOCK is on: tempo and phase are frozen and reports are ignored.
    case locked = 4
}

/// One device an external tempo source has found.
public struct TempoPlayer: Sendable, Equatable, Identifiable {
    public enum Role: Sendable, Equatable { case player, mixer, other }

    public var id: Int
    public var name: String
    public var role: Role
    /// Effective tempo (pitch included) of the last beat; nil before the first one.
    public var bpm: Double?
    /// Sending beats right now.
    public var isPlaying: Bool
    /// Reported by the mixer; nil when no mixer reports it.
    public var onAir: Bool?

    public init(id: Int, name: String, role: Role, bpm: Double? = nil, isPlaying: Bool = false, onAir: Bool? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.bpm = bpm
        self.isPlaying = isPlaying
        self.onAir = onAir
    }
}

/// State of the tempo source, polled by the UI.
public struct TempoSourceStatus: Sendable, Equatable {
    public var kind: TempoSourceKind = .audio
    public var clock: ExternalClockState = .off
    public var players: [TempoPlayer] = []
    /// The player the clock takes its beats from.
    public var followedID: Int?
    /// Why that player was chosen, e.g. "on air".
    public var followReason: String?
    /// Ableton Link: other apps in the session, and the tempo they share.
    public var peers = 0
    public var sessionBPM: Double?
    /// The source could not start (see `message`).
    public var failed = false
    public var message: String?
    public var permissionPane: PrivacyPane?

    public init() {}
}
