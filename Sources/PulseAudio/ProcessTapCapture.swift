import Foundation
import CoreAudio
import PulseCore

/// Core Audio process tap capture (macOS 14.2+).
///
/// Creates a `CATapDescription` (Spotify's audio processes, or a global tap
/// excluding PulseDeck), a private aggregate device whose main sub-device is
/// the current default output (tap auto-start, drift compensation), and reads
/// it with an IOProc block on the real-time IO thread. Spotify keeps playing to
/// its normal output; the tap captures in parallel (`muteBehavior = .unmuted`).
///
/// Every 2 s it re-checks the process list and the default output device and
/// rebuilds the tap if Spotify's audio processes or the output changed (or
/// waits, with a status message, while Spotify has no audio process yet).
///
/// Synchronization: all mutable state is confined to the serial `queue`.
/// `stop()` runs the teardown synchronously on that queue. The IOProc block
/// only touches the `CaptureSink` and the preallocated `scratch` list
/// (no locks, no allocation).
final class ProcessTapCapture: AudioCapture, @unchecked Sendable {
    private let target: TapTarget
    private let sink: CaptureSink
    private let onEvent: CaptureEventHandler
    private let queue = DispatchQueue(label: "PulseDeck.ProcessTap", qos: .userInitiated)
    private let scratch = ScratchBufferList(capacity: 16)

    // queue-confined
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tappedProcesses: [AudioObjectID] = []
    private var outputUID: String?
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var lastFailure: String?

    init(target: TapTarget, sink: CaptureSink, onEvent: @escaping CaptureEventHandler) {
        self.target = target
        self.sink = sink
        self.onEvent = onEvent
    }

    var sourceName: String {
        target == .spotify ? "Spotify (process tap)" : "All system audio (process tap)"
    }

    func start() {
        queue.async { [self] in
            refresh()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 2, repeating: 2)
            t.setEventHandler { [weak self] in self?.refresh() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            teardown()
        }
    }

    private var isActive: Bool { procID != nil }

    // MARK: queue-confined

    private func refresh() {
        guard !stopped else { return }
        guard let outDev = CA.defaultOutputDevice(), let outUID = CA.deviceUID(outDev) else {
            teardown()
            fail("No default output device found.", pane: nil)
            return
        }
        switch target {
        case .spotify:
            let procs = CA.processObjects(bundlePrefix: TapTarget.spotifyBundleID)
            if procs.isEmpty {
                if isActive { teardown() }
                onEvent(.waiting(message: "Waiting for Spotify — it isn't running or hasn't opened its audio output yet. Start playback in Spotify; PulseDeck retries every 2 s.", pane: nil))
                return
            }
            if isActive, procs == tappedProcesses, outUID == outputUID { return }
            rebuild(processes: procs, outputDevice: outDev, outputUID: outUID)
        case .allSystem:
            if isActive, outUID == outputUID { return }
            let own = CA.processObject(forPID: getpid()).map { [$0] } ?? []
            rebuild(processes: own, outputDevice: outDev, outputUID: outUID)
        }
    }

    private func fail(_ message: String, pane: PrivacyPane?) {
        lastFailure = message
        onEvent(.failed(message: message, pane: pane))
    }

    private func rebuild(processes: [AudioObjectID], outputDevice: AudioDeviceID, outputUID: String) {
        teardown()

        let desc: CATapDescription
        switch target {
        case .spotify: desc = CATapDescription(stereoMixdownOfProcesses: processes)
        case .allSystem: desc = CATapDescription(stereoGlobalTapButExcludeProcesses: processes)
        }
        desc.uuid = UUID()
        desc.name = "PulseDeck tap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr, tap != kAudioObjectUnknown else {
            fail("Could not create the audio process tap (error \(CA.fourCC(err))). Allow PulseDeck in \(PrivacyText.audioCapture), then press Start again.",
                 pane: .audioCapture)
            return
        }
        tapID = tap
        let tapFormat = CA.get(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "PulseDeck Capture",
            kAudioAggregateDeviceUIDKey: "com.pulsedeck.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(description as CFDictionary, &agg)
        guard err == noErr, agg != kAudioObjectUnknown else {
            teardown()
            fail("Could not create the capture aggregate device (error \(CA.fourCC(err))).", pane: nil)
            return
        }
        aggregateID = agg

        // The aggregate's input streams are the main sub-device's input streams
        // (e.g. an audio interface's inputs) followed by the tap stream(s): skip the former.
        let aggStreams = CA.streamCount(agg, scope: kAudioObjectPropertyScopeInput)
        let subStreams = CA.streamCount(outputDevice, scope: kAudioObjectPropertyScopeInput)
        let skip = aggStreams > subStreams ? subStreams : 0
        var sampleRate = CA.nominalSampleRate(agg) ?? 0
        if sampleRate <= 0 { sampleRate = tapFormat?.mSampleRate ?? 48000 }
        if sampleRate <= 0 { sampleRate = 48000 }

        let sink = self.sink
        let scratch = self.scratch
        let sr = sampleRate
        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { _, inInputData, inInputTime, _, _ in
            // Real-time thread: no locks, no allocation.
            let n = Int(inInputData.pointee.mNumberBuffers)
            guard n > 0 else { return }
            let abl = (skip > 0 && n > skip) ? scratch.slice(inInputData, first: skip) : inInputData
            let frames = float32FrameCount(abl)
            guard frames > 0 else { return }
            let t = hostSeconds(inInputTime, fallbackFrames: frames, sampleRate: sr)
            sink.push(abl, frames: frames, hostTime: t, sampleRate: sr)
        }
        guard err == noErr, let proc else {
            teardown()
            fail("Could not create the audio IO callback (error \(CA.fourCC(err))).", pane: nil)
            return
        }
        procID = proc
        err = AudioDeviceStart(agg, proc)
        guard err == noErr else {
            teardown()
            fail("Could not start the audio tap (error \(CA.fourCC(err))). Allow PulseDeck in \(PrivacyText.audioCapture).",
                 pane: .audioCapture)
            return
        }
        tappedProcesses = processes
        self.outputUID = outputUID
        lastFailure = nil
        onEvent(.running(source: sourceName, sampleRate: sampleRate))
    }

    private func teardown() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        tappedProcesses = []
        outputUID = nil
    }
}
