import Foundation

/// How the analysis treats its input.
enum AnalysisProfile: Sendable, Equatable {
    /// A clean feed: process tap, ScreenCaptureKit, line input, file, test beat.
    case line
    /// A microphone in a room: echo, crowd noise, no digital silence.
    case room
}

/// Three-band onset detector for microphones (profile `.room`).
///
/// Like `OnsetDetector` it measures log-energy rises, with three changes:
/// - energies are averaged over 2–3 hops and compared with the *loudest* of the
///   preceding hops, so the random flutter of a reverb tail is not an onset;
/// - each band's recent valley (tail + crowd) is added on both sides of the
///   ratio, so only what clearly rises above it counts and the result does not
///   depend on the microphone level;
/// - the kick band leads; mids and highs, where the crowd lives, weigh less.
struct RoomOnsetDetector: Sendable {
    struct Band: Sendable {
        /// Hops averaged (1...4).
        let average: Int
        /// Mean square of the latest hop.
        private(set) var energy = 0.0
        private var valley = 0.0
        private var raw = SIMD4<Double>(repeating: 0)
        private var past = SIMD8<Double>(repeating: 0)
        private var n = 0

        init(average: Int) { self.average = average }

        /// Returns the log-energy rise over the preceding ~65 ms (natural log, ≥ 0).
        mutating func push(_ e: Double, seconds: Double) -> Double {
            energy = e
            raw[n & 3] = e
            let have = min(average, n + 1)
            var sum = 0.0
            for k in 0..<have { sum += raw[(n - k) & 3] }
            let s = sum / Double(have)
            var ref = 0.0
            for lag in 2...6 { ref = max(ref, past[(n - lag) & 7]) }
            past[n & 7] = s
            n += 1
            guard n > 8 else { valley = s; return 0 }
            if s < valley {
                valley += 0.35 * (s - valley)
            } else {
                valley = min(s, valley * RoomTuning.power(RoomTuning.valleyRiseDb * seconds) + 1e-15)
            }
            let bias = RoomTuning.valleyWeight * valley + 1e-12
            return max(0, log((s + bias) / (ref + bias)))
        }
    }

    private var hp: Biquad, lp1: Biquad, lp2: Biquad, bp: Biquad, high: Biquad
    private(set) var low = Band(average: 3)
    private(set) var mid = Band(average: 2)
    private(set) var top = Band(average: 2)
    /// Full-band mean square of the latest hop (sub-sonic rumble removed).
    private(set) var full = 0.0

    init(sampleRate sr: Double) {
        hp = .highPass(RoomTuning.kickLowHz, q: 0.707, sampleRate: sr)
        lp1 = .lowPass(RoomTuning.kickHighHz, q: 0.707, sampleRate: sr)
        lp2 = lp1
        bp = .bandPass(RoomTuning.midHz, q: 0.6, sampleRate: sr)
        high = .highPass(RoomTuning.topHz, q: 0.707, sampleRate: sr)
    }

    mutating func process(_ x: UnsafeBufferPointer<Float>, seconds: Double) -> OnsetResult {
        var sl = 0.0, sm = 0.0, sh = 0.0, sf = 0.0
        for v in x {
            let s = hp.process(Double(v))
            let l = lp2.process(lp1.process(s))
            let m = bp.process(s)
            let h = high.process(s)
            sl += l * l; sm += m * m; sh += h * h; sf += s * s
        }
        let n = Double(max(x.count, 1))
        full = sf / n
        let fL = low.push(sl / n, seconds: seconds)
        let fM = mid.push(sm / n, seconds: seconds)
        let fH = top.push(sh / n, seconds: seconds)
        let midHigh = RoomTuning.midWeight * fM + RoomTuning.topWeight * fH
        return OnsetResult(onset: fL + midHigh, lowOnset: fL, midHighOnset: midHigh,
                           logLow: log(1e-9 + low.energy), logMid: log(1e-9 + mid.energy), logHigh: log(1e-9 + top.energy))
    }
}

/// Decides whether music is playing in the room, and learns what the room
/// sounds like without it.
///
/// A room is never silent, so "stopped" means "back at the learned ambience":
/// - **stopped**: no music. The ambience (kick band, mids, full band) is learned here.
/// - **playing**: kicks, bass or a level clearly above the ambience, or a steady rhythm
///   (in a very echoey room the kicks are too blurred to count one by one).
/// - **quiet**: back at the ambience for a moment (a gap before a drop, or the
///   end). A kick or bass returns to `playing` at once; a cheer does not. After
///   `stopAfterQuiet` it becomes `stopped`.
///
/// Started in the middle of a song there is no ambience to compare with yet.
/// Then a deep fall in all bands counts as quiet, and otherwise (the crowd is
/// about as loud as the music) the music counts as stopped only after
/// `unknownPatience` without kick or bass.
///
/// All decisions use the microphone signal *before* gain, so neither gain mode
/// can hide the end of the music.
///
/// Synchronization: not thread-safe; owned by `HopAnalyzer`. No allocation per hop.
struct RoomAmbience: Sendable {
    enum State: Sendable, Equatable { case stopped, playing, quiet }

    private(set) var state: State = .stopped
    /// Learned ambience (mean squares). Meaningful when `isKnown`.
    private(set) var low = 0.0, mid = 0.0, full = 0.0
    private(set) var isKnown = false

    // Level averages (ring of the last `levelWindow` seconds).
    private static let ringSize = 64
    private var ringLow = [Double](repeating: 0, count: RoomAmbience.ringSize)
    private var ringMid = [Double](repeating: 0, count: RoomAmbience.ringSize)
    private var ringFull = [Double](repeating: 0, count: RoomAmbience.ringSize)
    private var hops = 0
    private var pLow = 0.0, pMid = 0.0, pFull = 0.0

    /// Loudest recent levels of the music (decaying only while kicks keep coming).
    private var lowRef = 0.0, midRef = 0.0

    private var learnedFor = 0.0
    private var nearFor = 0.0, collapsedFor = 0.0, quietFor = 0.0
    private var bassFor = 0.0, midFor = 0.0
    private var kicklessFor = 0.0
    /// A kick was heard since the music started.
    private var sawKick = false
    private var kickTimes = SIMD8<Double>(repeating: -Double.infinity)
    private var kickIndex = 0
    private var lastFlux = 0.0

    init() {}

    /// Playing with kick or bass: the level can be trusted to be the music's (not a breakdown over a crowd).
    var isGroove: Bool { state == .playing && kicklessFor < 1 }

    /// Feeds one hop: mean squares per band before gain, and the kick-band onset.
    /// `floor`: mean square below which nothing counts as music. `rhythm`: tempo confidence of what was heard
    /// since the last stop.
    /// Returns true when music starts after a stop.
    mutating func process(lowHop: Double, midHop: Double, fullHop: Double, lowFlux: Double,
                          time: Double, seconds dt: Double, floor: Double, rhythm: Double = 0) -> Bool {
        average(lowHop, midHop, fullHop, seconds: dt)
        let audible = pFull > floor

        // Kicks: one per rise.
        let rose = audible && lowFlux > RoomTuning.kickFlux && lastFlux <= RoomTuning.kickFlux
        lastFlux = lowFlux
        let kick = rose && (!isKnown || lowHop > low * RoomTuning.power(RoomTuning.kickOverDb))
        let strongKick = rose && (!isKnown || lowHop > low * RoomTuning.power(RoomTuning.resumeKickOverDb))
        if kick {
            kickTimes[kickIndex & 7] = time
            kickIndex += 1
        }
        var recentKicks = 0
        for k in 0..<8 where time - kickTimes[k] < RoomTuning.kickWindow { recentKicks += 1 }

        let bass = audible && isKnown && pLow > low * RoomTuning.power(RoomTuning.bassOverDb)
        let loudMid = audible && isKnown && pMid > mid * RoomTuning.power(RoomTuning.midOverDb)
        bassFor = bass ? bassFor + dt : 0
        midFor = loudMid ? midFor + dt : 0

        switch state {
        case .stopped:
            // A kick as strong as the last song's is the music coming back.
            let back = strongKick && lowRef > 0 && lowHop > 0.5 * lowRef
            if back || recentKicks >= RoomTuning.kicksToStart || bassFor > RoomTuning.bassSeconds
                || midFor > RoomTuning.midSeconds {
                play()
                sawKick = recentKicks > 0
                lowRef = pLow
                midRef = pMid
                return true
            }
            if audible, rhythm > RoomTuning.rhythmToStart {
                // The music itself was being learned as the ambience, so there is none to compare with.
                isKnown = false
                play()
                lowRef = pLow
                midRef = pMid
                return true
            }
            if recentKicks >= 2 { learnedFor = 0 } else { learn(dt, risingAllowed: !bass && !loudMid) }

        case .playing:
            if kick { sawKick = true }
            let decay = recentKicks > 0 ? exp(-dt / 30) : 1
            lowRef = max(pLow, lowRef * decay)
            midRef = max(pMid, midRef * decay)
            kicklessFor = (kick && lowHop > lowRef * RoomTuning.power(-RoomTuning.kickUnderMusicDb)) || pLow > 0.25 * lowRef ? 0 : kicklessFor + dt
            if isKnown { followDown(dt) }

            let near = !audible || (isKnown && pLow < low * RoomTuning.power(RoomTuning.nearLowDb)
                                            && pMid < mid * RoomTuning.power(RoomTuning.nearMidDb))
            nearFor = near ? nearFor + dt : 0
            let collapsed = !isKnown && pLow < lowRef * RoomTuning.power(-RoomTuning.collapseLowDb)
                                     && pMid < midRef * RoomTuning.power(-RoomTuning.collapseMidDb)
            collapsedFor = collapsed ? collapsedFor + dt : 0

            if nearFor > RoomTuning.nearSeconds {
                state = .quiet
                quietFor = nearFor
            } else if collapsedFor > RoomTuning.collapseSeconds {
                adoptAmbience()
                state = .quiet
                quietFor = collapsedFor
            } else if kicklessFor > (isKnown && sawKick ? RoomTuning.knownPatience : RoomTuning.unknownPatience) {
                stop()
            }

        case .quiet:
            quietFor += dt
            followDown(dt)
            if strongKick || bassFor > RoomTuning.resumeBassSeconds || midFor > RoomTuning.resumeMidSeconds {
                play()
            } else if quietFor > RoomTuning.stopAfterQuiet {
                stop()
            }
        }
        return false
    }

    private mutating func average(_ l: Double, _ m: Double, _ f: Double, seconds dt: Double) {
        let i = hops % Self.ringSize
        ringLow[i] = l; ringMid[i] = m; ringFull[i] = f
        hops += 1
        let wanted = Int((RoomTuning.levelWindow / max(dt, 1e-6)).rounded())
        let n = max(1, min(wanted, hops, Self.ringSize))
        var sl = 0.0, sm = 0.0, sf = 0.0
        for k in 1...n {
            let j = (hops - k) % Self.ringSize
            sl += ringLow[j]; sm += ringMid[j]; sf += ringFull[j]
        }
        pLow = sl / Double(n); pMid = sm / Double(n); pFull = sf / Double(n)
    }

    private mutating func play() {
        state = .playing
        nearFor = 0; collapsedFor = 0; quietFor = 0; kicklessFor = 0
    }

    private mutating func stop() {
        state = .stopped
        // The room may have changed during the song: learn it afresh from here.
        adoptAmbience()
        bassFor = 0; midFor = 0
        kickTimes = SIMD8(repeating: -Double.infinity)
    }

    private mutating func adoptAmbience() {
        low = pLow; mid = pMid; full = pFull
        learnedFor = 0
        isKnown = true
    }

    /// Follows the room while no music plays: fast during the first seconds, then
    /// slowly upwards and faster downwards. Something that may be music starting
    /// (`risingAllowed` false) is not learned.
    private mutating func learn(_ dt: Double, risingAllowed: Bool) {
        if learnedFor == 0, !isKnown { low = pLow; mid = pMid; full = pFull }
        learnedFor += dt
        let up = risingAllowed ? 1 - exp(-dt / (learnedFor < 3 ? 1.0 : 8.0)) : 0
        let down = 1 - exp(-dt / 1.0)
        low += (pLow > low ? up : down) * (pLow - low)
        mid += (pMid > mid ? up : down) * (pMid - mid)
        full += (pFull > full ? up : down) * (pFull - full)
        if learnedFor > 1.5 { isKnown = true }
    }

    /// The room is clearly quieter than what was learned (people left, a tail was learned).
    private mutating func followDown(_ dt: Double) {
        let a = 1 - exp(-dt / 2.0)
        if pLow < 0.5 * low { low += a * (pLow - low) }
        if pMid < 0.5 * mid { mid += a * (pMid - mid) }
        if pFull < 0.5 * full { full += a * (pFull - full) }
    }
}

/// Microphone gain setting: a fixed value, or automatic.
struct MicGain: Sendable, Equatable {
    var manualDb = 0.0
    var automatic = true
}

/// Input gain, level meter and clip detection for the microphone.
///
/// The gain reaches the meter and the auto-gained band envelopes only. Onsets,
/// song sections and the ambience use the signal before gain, so auto gain can
/// neither pump the beat envelope nor hide that the music stopped. A manual
/// gain also sets how quiet an input may be and still count as music.
///
/// Gain cannot repair clipping, which happens in the converter before it.
struct MicLevel: Sendable {
    var gain = MicGain()
    private(set) var gainDb = 0.0
    /// Peak after gain in dBFS, falling 20 dB per second.
    private(set) var peakDb = -120.0
    /// Host time of the last hop that arrived clipped (0 = never).
    private(set) var clipTime = 0.0

    private var musicPower = 0.0
    private var musicSeconds = 0.0

    init() {}

    /// `fullPower`: mean square of the hop. The auto gain only moves while `playing`.
    mutating func process(_ x: UnsafeBufferPointer<Float>, fullPower: Double, playing: Bool, time: Double, seconds dt: Double) {
        var peak: Float = 0
        var clipped = 0
        for v in x {
            let a = abs(v)
            peak = max(peak, a)
            if a >= RoomTuning.clipLevel { clipped += 1 }
        }
        if clipped >= 2 { clipTime = time }

        if !gain.automatic {
            gainDb = gain.manualDb
        } else if playing {
            musicSeconds += dt
            let tau = min(4, max(0.5, musicSeconds))
            musicPower += (1 - exp(-dt / tau)) * (fullPower - musicPower)
            let range = RoomTuning.autoRangeDb
            let wanted = RoomTuning.targetDb - 10 * log10(max(musicPower, 1e-12))
            let target = min(range.upperBound, max(range.lowerBound, wanted))
            let rate = musicSeconds < RoomTuning.autoFirstSeconds ? RoomTuning.autoFirstRateDb : RoomTuning.autoRateDb
            gainDb += min(rate * dt, max(-rate * dt, target - gainDb))
        }
        let db = 20 * log10(max(Double(peak), 1e-6)) + gainDb
        peakDb = max(db, peakDb - 20 * dt)
    }

    var linear: Float { Float(pow(10, gainDb / 20)) }

    /// Mean square before gain below which nothing counts as music.
    var musicFloor: Double {
        RoomTuning.power(gain.automatic ? RoomTuning.autoFloorDb : RoomTuning.manualFloorDb - gain.manualDb)
    }
}
