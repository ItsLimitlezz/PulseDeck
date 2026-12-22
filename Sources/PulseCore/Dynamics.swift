import Foundation

// MARK: - Song dynamics (breakdown / build-up / drop reactions)

public enum DropAction: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Keep playing the current columns.
    case none
    /// Trigger the next column that has content.
    case nextColumn
    /// Trigger a random column that has content (prefers columns with a Genre Look).
    case randomColumn
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: "Stay"
        case .nextColumn: "Next column"
        case .randomColumn: "Random column"
        }
    }
}

public struct DynamicsSettings: Codable, Sendable, Equatable {
    /// Master switch for all automatic section reactions.
    public var enabled: Bool = true
    /// Breakdowns and the quiet gap before a drop: stop strobe, invert, glitch,
    /// RGB split, pump, zoom pulse, flashes and kick/beat layer modulation.
    public var quietFX: Bool = true
    /// Brightness multiplier during breakdowns (0.2...1).
    public var breakdownBrightness: Float = 0.65
    /// During a build-up, ramp FX intensity and brightness back up with the build-up progress.
    public var buildupRamp: Bool = true
    /// On the drop: a white hit plus a short FX burst.
    public var dropHit: Bool = true
    /// Length of the drop FX burst in bars (1, 2, 4).
    public var dropBurstBars: Int = 2
    /// What to trigger on the drop (handled by the UI/AppModel).
    public var dropAction: DropAction = .none
    /// On the drop: hard white strobe locked to the beat grid (still capped by the strobe limiter).
    public var dropStrobe: Bool = true
    /// Drop strobe rate in flashes per beat (0.5 = every other beat, 1 = every beat, 2 = eighths).
    public var dropStrobeRate: Double = 1
    /// How long the drop strobe runs, in bars (1, 2, 4, 8).
    public var dropStrobeBars: Int = 4
    /// When the music goes quiet (the gap before a drop) or stops: kill every strobe and flash at once.
    public var quietStopsFlashes: Bool = true
    /// Cut to black in the short silent gap right before a drop (the drop then slams back in).
    public var blackoutGaps: Bool = true
    /// Fade the screens to black when the music stops (paused / between tracks); back instantly when it returns.
    public var blackoutOnSilence: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DynamicsSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        quietFX = try c.decodeIfPresent(Bool.self, forKey: .quietFX) ?? d.quietFX
        breakdownBrightness = try c.decodeIfPresent(Float.self, forKey: .breakdownBrightness) ?? d.breakdownBrightness
        buildupRamp = try c.decodeIfPresent(Bool.self, forKey: .buildupRamp) ?? d.buildupRamp
        dropHit = try c.decodeIfPresent(Bool.self, forKey: .dropHit) ?? d.dropHit
        dropBurstBars = try c.decodeIfPresent(Int.self, forKey: .dropBurstBars) ?? d.dropBurstBars
        dropAction = try c.decodeIfPresent(DropAction.self, forKey: .dropAction) ?? d.dropAction
        dropStrobe = try c.decodeIfPresent(Bool.self, forKey: .dropStrobe) ?? d.dropStrobe
        dropStrobeRate = try c.decodeIfPresent(Double.self, forKey: .dropStrobeRate) ?? d.dropStrobeRate
        dropStrobeBars = try c.decodeIfPresent(Int.self, forKey: .dropStrobeBars) ?? d.dropStrobeBars
        quietStopsFlashes = try c.decodeIfPresent(Bool.self, forKey: .quietStopsFlashes) ?? d.quietStopsFlashes
        blackoutGaps = try c.decodeIfPresent(Bool.self, forKey: .blackoutGaps) ?? d.blackoutGaps
        blackoutOnSilence = try c.decodeIfPresent(Bool.self, forKey: .blackoutOnSilence) ?? d.blackoutOnSilence
    }
}

/// What the renderer should do right now because of the song section.
public struct DynamicsState: Sendable, Equatable {
    /// Multiplier (0...1+) for beat-driven FX: strobe, invert, glitch, RGB split,
    /// pump, zoom pulse, and kick/beat/bass layer modulation depth. >1 during a drop burst.
    public var effectGain: Float = 1
    /// false → suppress every flash (strobe FX, light strobe/blinder, color flash, FLASH hits).
    public var flashesAllowed: Bool = true
    /// Master brightness multiplier.
    public var brightness: Float = 1
    /// Extra white flash 0...1 right on the drop (decays over ~1 beat). Still subject to the strobe limiter.
    public var dropFlash: Float = 0
    /// 0...1 burst envelope after a drop (decays over `dropBurstBars`).
    public var dropBurst: Float = 0
    /// Requested hard-strobe rate (flashes per beat) right now because of a drop; 0 = off.
    /// The renderer applies the strobe limiter and locks the hits to the beat grid.
    public var dropStrobeRate: Double = 0
    /// Build-up progress 0...1 (for generators that want to react, e.g. speed-up).
    public var buildup: Float = 0
    public var section: SongSection = .normal
    /// The music is quiet right now (a gap / quiet passage) — not fully stopped.
    public var quietGap: Bool = false
    /// No audio at all (music paused or stopped).
    public var silent: Bool = false
    /// How far the screens are faded to black by a gap or silence, 0...1 (already applied to `brightness`).
    public var blackout: Float = 0

    public init() {}
}

public enum Dynamics {
    @inline(__always) static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = max(0, min(1, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Auto-gained level (0...1, relative to the last few seconds' peak) that counts as "music playing".
    public static let loudLevel: Float = 0.08
    /// The level must stay below `loudLevel` this long before it counts as a quiet gap
    /// (long enough to ignore the space between sparse kicks).
    public static let quietHold: Double = 0.35

    /// Pure, deterministic: every screen evaluates the same state for the same time.
    public static func evaluate(frame: AudioFrame, settings: DynamicsSettings, at t: Double) -> DynamicsState {
        var st = DynamicsState()
        st.section = frame.section
        st.buildup = frame.buildup
        guard settings.enabled else { return st }

        let bb = max(0.2, min(1, settings.breakdownBrightness))
        switch frame.section {
        case .normal:
            break
        case .breakdown:
            if settings.quietFX {
                st.effectGain = 0
                st.flashesAllowed = false
            }
            st.brightness = bb
        case .buildup:
            let p = max(0, min(1, frame.buildup))
            if settings.quietFX {
                st.effectGain = settings.buildupRamp ? 0.85 * p * p : 0
                st.flashesAllowed = false
            }
            st.brightness = settings.buildupRamp ? bb + (1 - bb) * p : bb
            // The quiet gap right before the drop: near-silence at the end of a build-up.
            if p > 0.7 && frame.level < 0.08 && settings.quietFX {
                st.effectGain = 0
                st.brightness = bb * 0.5
            }
        case .drop:
            break
        }

        if settings.dropHit, frame.lastDropTime > 0 {
            let sinceBeats = frame.clock.beat(at: t) - frame.clock.beat(at: frame.lastDropTime)
            if sinceBeats >= 0 {
                if sinceBeats < 1 { st.dropFlash = Float(exp(-sinceBeats * 4)) }
                let burstBeats = Double(max(1, settings.dropBurstBars) * 4)
                if sinceBeats < burstBeats {
                    st.dropBurst = Float(1 - sinceBeats / burstBeats)
                    st.effectGain = max(st.effectGain, 1 + 0.6 * st.dropBurst)
                    st.flashesAllowed = true
                    st.brightness = max(st.brightness, 1)
                }
            }
        }

        // Hard beat strobe after the drop (stops at once if the track falls back into a breakdown).
        if settings.dropStrobe, frame.lastDropTime > 0,
           frame.section == .drop || frame.section == .normal {
            let sinceBeats = frame.clock.beat(at: t) - frame.clock.beat(at: frame.lastDropTime)
            let strobeBeats = Double(max(1, settings.dropStrobeBars) * 4)
            if sinceBeats >= 0 && sinceBeats < strobeBeats {
                st.dropStrobeRate = max(0.25, min(4, settings.dropStrobeRate))
                st.flashesAllowed = true
                st.brightness = max(st.brightness, 1)
            }
        }

        // Quiet gaps and silence override everything above (including the drop strobe and burst).
        let quietFor = frame.loudTime > 0 ? max(0, t - frame.loudTime) : 1e6
        let silent = !frame.hasSignal
        // Decks playing on the network while the audio source hears nothing: the audio just isn't connected to them.
        let unheardDecks = silent && frame.externalPlaying && quietFor > 1.5
        if !unheardDecks, silent || quietFor > quietHold {
            st.silent = silent
            st.quietGap = !silent
            if settings.quietStopsFlashes {
                st.flashesAllowed = false
                st.effectGain = 0
                st.dropStrobeRate = 0
                st.dropFlash = 0
                st.dropBurst = 0
            }
            var black: Double = 0
            if silent {
                // Music stopped: fade out over ~1.5 s once it has been quiet for 1.5 s.
                if settings.blackoutOnSilence { black = smooth(1.5, 3.0, quietFor) }
            } else if settings.blackoutGaps {
                // Short gap (the breath before a drop): snap to black. A long quiet passage
                // (> 4 s) is a breakdown, not a gap: come back up to the breakdown brightness.
                black = smooth(quietHold, quietHold + 0.12, quietFor) * (1 - smooth(4, 6, quietFor))
                if quietFor > 4 { st.brightness = min(st.brightness, bb) }
            }
            st.blackout = Float(black)
            st.brightness *= Float(1 - black)
        }
        return st
    }
}
