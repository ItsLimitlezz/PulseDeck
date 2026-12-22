import XCTest
@testable import PulseCore

final class TempoSourceTests: XCTestCase {

    private func decode(_ json: String) throws -> AudioSettings {
        try JSONDecoder().decode(AudioSettings.self, from: Data(json.utf8))
    }

    func testOlderShowFilesKeepAudioTempo() throws {
        let s = try decode(#"{"source":"file","bpmMin":120,"bpmMax":200}"#)
        XCTAssertEqual(s.source, .file)
        XCTAssertEqual(s.bpmMin, 120)
        XCTAssertEqual(s.tempoSource, .audio)
        XCTAssertNil(s.proDJLinkPlayer)
    }

    func testUnknownTempoSourceFallsBackToAudio() throws {
        XCTAssertEqual(try decode(#"{"tempoSource":"somethingNewer"}"#).tempoSource, .audio)
    }

    func testRoundTrip() throws {
        var s = AudioSettings()
        s.tempoSource = .proDJLink
        s.proDJLinkPlayer = 3
        XCTAssertEqual(try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(s)), s)
    }

    func testAbletonLinkSurvivesSavingAShow() throws {
        var show = Show.makeDefault()
        show.audio.tempoSource = .abletonLink
        let loaded = try JSONDecoder().decode(Show.self, from: JSONEncoder().encode(show))
        XCTAssertEqual(loaded.audio.tempoSource, .abletonLink)
        XCTAssertEqual(loaded.audio, show.audio)
        // The name in the file is the format: renaming the case would turn saved shows back to audio.
        XCTAssertEqual(try decode(#"{"tempoSource":"abletonLink"}"#).tempoSource, .abletonLink)
    }

    /// A show saved before Ableton Link existed, following CDJs.
    func testShowsFromBeforeAbletonLinkStillLoad() throws {
        let s = try decode(#"{"source":"file","tempoSource":"proDJLink","proDJLinkPlayer":2}"#)
        XCTAssertEqual(s.source, .file)
        XCTAssertEqual(s.tempoSource, .proDJLink)
        XCTAssertEqual(s.proDJLinkPlayer, 2)
    }

    /// CDJs play into a mixer this Mac can't hear: "fade to black when the music stops" must not black out the show.
    func testUnheardDecksDoNotFadeToBlack() {
        var f = AudioFrame()
        f.clock = BeatClock(bpm: 120, t0: 0)
        XCTAssertEqual(Dynamics.evaluate(frame: f, settings: DynamicsSettings(), at: 10).blackout, 1)
        f.externalPlaying = true
        let s = Dynamics.evaluate(frame: f, settings: DynamicsSettings(), at: 10)
        XCTAssertEqual(s.blackout, 0)
        XCTAssertTrue(s.flashesAllowed)
        // Just after audible music stops, the short-gap behaviour is unchanged.
        f.loudTime = 9.4
        XCTAssertFalse(Dynamics.evaluate(frame: f, settings: DynamicsSettings(), at: 10).flashesAllowed)
    }
}
