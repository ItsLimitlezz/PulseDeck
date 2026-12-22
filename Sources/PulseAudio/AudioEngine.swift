import Foundation
import AVFoundation
import PulseCore

/// PulseDeck's audio engine: capture (process tap / ScreenCaptureKit / input
/// device / file / test beat) → lock-free ring → analysis thread (onset, bands,
/// spectrum, TempoTracker) → `frames` (lock-free `AudioFrameBus`).
///
/// All control methods run on the main actor. Capture runs on the sources'
/// own (real-time) threads; analysis runs on a dedicated high-priority thread;
/// manual tempo commands reach it through a small locked queue.
@MainActor
public final class AudioEngine: AudioEngineProtocol {
    /// Lock-free mailbox of the latest analysed frame. Safe from any thread.
    nonisolated public let frames: AudioFrameBus

    public private(set) var status = AudioStatus()
    public private(set) var settings = AudioSettings()

    nonisolated let analysis: AnalysisThread
    private var capture: AudioCapture?
    private var testBeat: TestBeatCapture?
    private var sink: CaptureSink?
    private var session = 0
    private var monitor: Timer?
    private var runningSince = 0.0
    private var djLink: ProDJLinkSource?
    private var abletonLink: AbletonLinkSource?

    public init() {
        let bus = AudioFrameBus()
        frames = bus
        analysis = AnalysisThread(frames: bus)
    }

    deinit {
        analysis.shutdown()
    }

    // MARK: Lifecycle

    public func start(_ settings: AudioSettings) {
        stopCapture()
        self.settings = settings
        session += 1
        let sid = session
        let sink = CaptureSink()
        self.sink = sink
        analysis.startIfNeeded()
        analysis.attach(sink)
        sendLiveSettings(settings)
        applyTempoSource(settings)
        status = AudioStatus(state: .starting, sourceName: settings.source.displayName)
        startMonitor()
        let handler = eventHandler(session: sid)

        switch settings.source {
        case .processTap:
            let c = ProcessTapCapture(target: settings.tapTarget, sink: sink, onEvent: handler)
            capture = c
            status.sourceName = c.sourceName
            c.start()

        case .screenCapture:
            let c = ScreenAudioCapture(target: settings.tapTarget, sink: sink, onEvent: handler)
            capture = c
            status.sourceName = c.sourceName
            c.start()

        case .inputDevice, .microphone:
            let isMic = settings.source == .microphone
            let uid = isMic ? settings.micDeviceUID ?? CA.builtInMicrophone().flatMap(CA.deviceUID) : settings.inputDeviceUID
            let purpose = isMic ? "hear the music in the room" : "capture from an input device"
            Task { @MainActor [weak self] in
                let granted = await Self.microphoneAccess()
                guard let self, self.session == sid else { return }
                guard granted else {
                    self.fail("Microphone access is required to \(purpose). Enable PulseDeck in \(PrivacyText.microphone).",
                              pane: .microphone)
                    return
                }
                let c = InputDeviceCapture(sink: sink, onEvent: handler)
                do {
                    let (name, sr) = try c.start(deviceUID: uid)
                    self.capture = c
                    self.markRunning(source: name, sampleRate: sr)
                } catch {
                    c.stop()
                    self.fail(error.localizedDescription, pane: nil)
                }
            }

        case .file:
            guard let ref = settings.file else {
                fail("Choose an audio file to play.", pane: nil)
                return
            }
            let c = FileCapture(sink: sink)
            do {
                let (name, sr) = try c.start(url: ref.resolveURL())
                capture = c
                markRunning(source: name, sampleRate: sr)
            } catch {
                c.stop()
                fail("Could not play “\(ref.fileName)”: \(error.localizedDescription)", pane: nil)
            }

        case .testBeat:
            let c = TestBeatCapture(bpm: settings.testBPM, sink: sink)
            capture = c
            testBeat = c
            c.start()
            markRunning(source: c.sourceName, sampleRate: c.sampleRate)
        }
    }

    public func stop() {
        stopCapture()
        analysis.attach(nil)
        monitor?.invalidate()
        monitor = nil
        status = AudioStatus(state: .stopped, sourceName: status.sourceName)
    }

    public func updateSettings(_ new: AudioSettings) {
        let old = settings
        settings = new
        sendLiveSettings(new)
        applyTempoSource(new)
        testBeat?.bpm.store(new.testBPM)
        guard status.state != .stopped else { return }
        var restart = old.source != new.source
        switch new.source {
        case .processTap, .screenCapture: restart = restart || old.tapTarget != new.tapTarget
        case .inputDevice: restart = restart || old.inputDeviceUID != new.inputDeviceUID
        case .microphone: restart = restart || old.micDeviceUID != new.micDeviceUID
        case .file: restart = restart || old.file?.path != new.file?.path
        case .testBeat: break
        }
        if restart { start(new) }
    }

    public func availableInputDevices() -> [AudioDeviceInfo] { CA.inputDevices() }

    // MARK: Tempo source

    /// Runs next to the audio source and independently of it: it keeps going while audio is stopped.
    private func applyTempoSource(_ s: AudioSettings) {
        if s.tempoSource != .proDJLink, let source = djLink {
            source.stop()
            djLink = nil
            analysis.send(.externalEnabled(false))
        }
        if s.tempoSource != .abletonLink, let source = abletonLink {
            source.stop()
            abletonLink = nil
            analysis.send(.externalEnabled(false))
        }
        switch s.tempoSource {
        case .audio: break
        case .abletonLink:
            guard abletonLink == nil else { return }
            analysis.startIfNeeded()
            analysis.send(.externalEnabled(true))
            let source = AbletonLinkSource(heard: { [frames] in AbletonLinkSource.audioClock(in: frames.latest()) },
                                           onTiming: { [analysis] in analysis.send(.external($0)) })
            abletonLink = source
            source.start()
        case .proDJLink:
            if djLink == nil {
                analysis.startIfNeeded()
                analysis.send(.externalEnabled(true))
                let source = ProDJLinkSource { [analysis] in analysis.send(.external($0)) }
                djLink = source
                source.start()
            }
            djLink?.select(player: s.proDJLinkPlayer)
        }
    }

    public var tempoSourceStatus: TempoSourceStatus {
        let now = HostClock.now()
        guard var s = djLink?.status(now: now) ?? abletonLink?.status(now: now) else { return TempoSourceStatus() }
        s.clock = analysis.externalState
        return s
    }

    public func setSessionTempo(_ bpm: Double) { abletonLink?.setTempo(bpm) }

    /// Without a goodbye the other Link apps would count PulseDeck as present for another 5 s.
    public func shutdown() {
        guard let abletonLink else { return }
        abletonLink.stop()
        AbletonLinkSource.queue.sync {}
    }

    // MARK: Manual tempo controls

    public func tapTempo() { analysis.send(.tap(HostClock.now())) }
    public func doubleTempo() { analysis.send(.double(HostClock.now())) }
    public func halveTempo() { analysis.send(.halve(HostClock.now())) }
    public func nudge(beats: Double) { analysis.send(.nudge(beats)) }
    public func setLocked(_ locked: Bool) { analysis.send(.lock(locked)) }
    public func resyncDownbeat() { analysis.send(.resync(HostClock.now())) }

    // MARK: Internals

    private func sendLiveSettings(_ s: AudioSettings) {
        analysis.send(.profile(s.source == .microphone ? .room : .line))
        analysis.send(.micGain(MicGain(manualDb: s.micGainDb, automatic: s.micAutoGain)))
        analysis.send(.bpmRange(s.bpmMin, s.bpmMax))
        analysis.send(.latencyMs(s.latencyMs))
        analysis.send(.sections(holdTempo: s.holdTempoInBreakdowns, sensitivity: Double(s.sectionSensitivity)))
    }

    private func stopCapture() {
        capture?.stop()
        capture = nil
        testBeat = nil
        sink = nil
        session += 1
    }

    private func eventHandler(session sid: Int) -> CaptureEventHandler {
        { [weak self] event in
            Task { @MainActor [weak self] in self?.handle(event, session: sid) }
        }
    }

    private func handle(_ event: CaptureEvent, session sid: Int) {
        guard sid == session else { return }
        switch event {
        case .running(let source, let sr):
            markRunning(source: source, sampleRate: sr)
        case .waiting(let message, let pane):
            status.state = .starting
            status.message = message
            status.permissionPane = pane
        case .failed(let message, let pane):
            fail(message, pane: pane)
        case .needsRestart:
            // AVAudioEngine posts configuration changes spuriously (e.g. right
            // after selecting the device); restart only if it actually stopped.
            if let c = capture as? InputDeviceCapture, c.isRunning { return }
            start(settings)
        }
    }

    private func markRunning(source: String, sampleRate: Double) {
        status.state = .running
        status.sourceName = source
        status.sampleRate = sampleRate
        status.message = nil
        status.permissionPane = nil
        runningSince = HostClock.now()
    }

    private func fail(_ message: String, pane: PrivacyPane?) {
        status.state = .failed
        status.message = message
        status.permissionPane = pane
    }

    private static func microphoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func startMonitor() {
        guard monitor == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        RunLoop.main.add(t, forMode: .common)
        monitor = t
    }

    /// Periodic health check: sample rate, drops, and "no audio" diagnostics
    /// (a denied process-tap permission usually yields digital silence, not an error).
    private func checkHealth() {
        guard let sink else { return }
        var s = status
        s.droppedSamples = sink.ring.dropped
        let sr = analysis.sampleRate.load()
        if sr > 0 { s.sampleRate = sr }
        if s.state == .running {
            let now = HostClock.now()
            let up = now - runningSince
            let noData = sink.callbacks.load() == 0 || now - analysis.lastHopWallTime.load() > 3
            let silent = now - analysis.lastSoundWallTime.load() > 4
            var message: String?
            var pane: PrivacyPane?
            if up > 3, noData {
                (message, pane) = noDataMessage()
            } else if up > 4, silent {
                (message, pane) = silenceMessage()
            }
            s.message = message
            s.permissionPane = pane
        }
        if s != status { status = s }
    }

    private func noDataMessage() -> (String?, PrivacyPane?) {
        switch settings.source {
        case .processTap:
            return ("Press play on your music. If it is already playing, allow PulseDeck in \(PrivacyText.audioCapture).", .audioCapture)
        case .screenCapture:
            return ("ScreenCaptureKit delivers no audio. Is the source playing? Check \(PrivacyText.screenCapture).", .screenCapture)
        case .inputDevice:
            return ("The input device delivers no data. Check the device connection and \(PrivacyText.microphone).", .microphone)
        case .microphone:
            return ("The microphone delivers no data. Check that it is connected and \(PrivacyText.microphone).", .microphone)
        case .file, .testBeat:
            return ("No audio data is arriving.", nil)
        }
    }

    private func silenceMessage() -> (String?, PrivacyPane?) {
        let who = settings.tapTarget == .spotify ? "Spotify" : "the system"
        switch settings.source {
        case .processTap:
            return ("No audio from \(who) — is it playing? If you denied “System Audio Recording”, enable PulseDeck in \(PrivacyText.audioCapture).", .audioCapture)
        case .screenCapture:
            return ("No audio from \(who) via ScreenCaptureKit — is it playing? If you denied access, enable PulseDeck in \(PrivacyText.screenCapture).", .screenCapture)
        case .inputDevice:
            return ("The input is silent — check the device, its input channels and \(PrivacyText.microphone).", .microphone)
        case .microphone:
            return ("The microphone is muted or switched off. Check its input volume in System Settings › Sound and \(PrivacyText.microphone).", .microphone)
        case .file:
            return ("The file is silent.", nil)
        case .testBeat:
            return (nil, nil)
        }
    }
}
