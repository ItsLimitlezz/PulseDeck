import Foundation

/// Every tunable constant of the microphone profile, in one place.
///
/// Measure a change with the room simulation (see `RoomReportTests`):
/// `PULSEDECK_ROOM_REPORT=1 swift test -c release -Xswiftc -enable-testing --filter RoomReportTests`
enum RoomTuning {
    // MARK: Onsets
    /// Kick band edges (Hz). The low edge removes handling noise, wind and rumble.
    static let kickLowHz = 38.0, kickHighHz = 150.0
    static let midHz = 1000.0, topHz = 5000.0
    /// How much of a band's recent valley (reverb tail + crowd) is added to both sides of the onset ratio.
    static let valleyWeight = 1.5
    /// How fast the valley may rise again, dB per second.
    static let valleyRiseDb = 6.0
    static let midWeight = 0.3, topWeight = 0.15
    /// Constant delay of the averaged onsets in hops, subtracted from their time stamps.
    /// Calibrate with the "bias" column of the report (dry, no crowd): it should read ≈ 0 ms.
    static let onsetDelayHops = 1.4

    // MARK: Tempo tracker
    /// Agreeing estimates in a row that a tempo jump needs (line input: 3).
    static let jumpAgreement = 4
    /// Below this confidence one estimate may move the tempo (line input: 0.25).
    static let lowConfidenceForJump = 0.12
    /// Preference for the current beat phase when two kick peaks are similar (0 = none).
    static let phaseStickiness = 0.15

    // MARK: Music / ambience
    /// Averaging window of the band levels in seconds.
    static let levelWindow = 0.3
    /// Low-band rise (natural log) that counts as a kick.
    static let kickFlux = 0.9
    /// Kicks inside `kickWindow` seconds that start the music.
    static let kicksToStart = 3
    static let kickWindow = 2.6
    /// Tempo confidence that starts the music when echo blurs the kicks below `kickFlux`.
    /// Simulated crowds stay under 0.7; house and techno reach 1.0 even at RT60 2.2 s.
    static let rhythmToStart = 0.8
    /// A kick this far below the music's own bass level (dB) is a thump in the crowd.
    static let kickUnderMusicDb = 10.0
    /// How far above the ambience (dB) a kick must be to start the music, and to end a quiet moment.
    static let kickOverDb = 5.0, resumeKickOverDb = 9.0
    /// Sustained bass / mids above the ambience (dB) that count as music, and for how long (s).
    static let bassOverDb = 9.0, bassSeconds = 1.5, resumeBassSeconds = 0.15
    static let midOverDb = 10.0, midSeconds = 4.0, resumeMidSeconds = 1.5
    /// "Back at the ambience": within this many dB in the kick band and in the mids.
    static let nearLowDb = 6.0, nearMidDb = 5.0, nearSeconds = 0.25
    /// Without a learned ambience: a fall this deep (dB) in both bands also counts as quiet.
    static let collapseLowDb = 12.0, collapseMidDb = 15.0, collapseSeconds = 0.6
    /// Quiet this long = the music stopped. 3 s is where the fade to black ends
    /// (`Dynamics.evaluate`), so a gap that went black stays black.
    static let stopAfterQuiet = 3.0
    /// No kick and no bass for this long = stopped, even if the room is louder than its
    /// ambience. Long, because a breakdown with a crowd sounds the same.
    static let unknownPatience = 45.0, knownPatience = 90.0

    // MARK: Gain
    static let targetDb = -20.0
    static let autoRangeDb = -12.0...40.0
    /// Auto gain speed in dB per second; `autoFirst` applies to the first `autoFirstSeconds` of music.
    static let autoRateDb = 2.0, autoFirstRateDb = 12.0, autoFirstSeconds = 4.0
    /// Quietest input that can be music: with auto gain, and with a manual gain of 0 dB (dBFS RMS).
    static let autoFloorDb = -75.0, manualFloorDb = -60.0
    static let clipLevel: Float = 0.985

    static func power(_ db: Double) -> Double { pow(10, db / 10) }
}
