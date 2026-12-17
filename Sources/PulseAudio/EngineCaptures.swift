import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import PulseCore

/// Any CoreAudio input device (BlackHole, Loopback, audio interface inputs…) via
/// AVAudioEngine. The device is selected by setting
/// `kAudioOutputUnitProperty_CurrentDevice` on the input node's AudioUnit; the
/// audio is received by an `AVAudioSinkNode` on the real-time IO thread.
///
/// Synchronization: the AVAudioEngine is created, started and stopped only on
/// the main thread (the @MainActor `AudioEngine` calls `start`/`stop`). The
/// sink-node block runs on the IO thread and touches only the `CaptureSink`.
final class InputDeviceCapture: AudioCapture, @unchecked Sendable {
    private let sink: CaptureSink
    private let onEvent: CaptureEventHandler
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?

    init(sink: CaptureSink, onEvent: @escaping CaptureEventHandler) {
        self.sink = sink
        self.onEvent = onEvent
    }

    /// Returns (source name, sample rate).
    func start(deviceUID: String?) throws -> (String, Double) {
        let deviceID: AudioDeviceID
        if let uid = deviceUID, !uid.isEmpty {
            guard let d = CA.device(forUID: uid) else {
                throw CaptureError("The selected input device is not connected.")
            }
            deviceID = d
        } else {
            guard let d = CA.defaultInputDevice() else { throw CaptureError("No input device available.") }
            deviceID = d
        }
        guard CA.channelCount(deviceID, scope: kAudioObjectPropertyScopeInput) > 0 else {
            throw CaptureError("“\(CA.name(deviceID) ?? "Device")” has no input channels.")
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let au = input.audioUnit else { throw CaptureError("Could not access the input audio unit.") }
        var dev = deviceID
        let err = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard err == noErr else { throw CaptureError("Could not select the input device (error \(CA.fourCC(err))).") }

        let hw = input.inputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: hw.sampleRate, channels: hw.channelCount) else {
            throw CaptureError("The input device reports no usable format.")
        }
        let sr = hw.sampleRate
        let sinkNode = Self.makeSinkNode(sink: sink, sampleRate: sr)
        engine.attach(sinkNode)
        engine.connect(input, to: sinkNode, format: format)
        engine.prepare()
        try engine.start()
        self.engine = engine
        let handler = onEvent
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: nil) { _ in
            handler(.needsRestart)
        }
        return ("\(CA.name(deviceID) ?? "Input device") (input)", sr)
    }

    /// Built in a nonisolated static context so the block carries no actor isolation.
    private static func makeSinkNode(sink: CaptureSink, sampleRate sr: Double) -> AVAudioSinkNode {
        AVAudioSinkNode { timestamp, frameCount, abl in
            // Real-time thread: no locks, no allocation.
            let frames = Int(frameCount)
            let t = hostSeconds(timestamp, fallbackFrames: frames, sampleRate: sr)
            sink.push(abl, frames: frames, hostTime: t, sampleRate: sr)
            return noErr
        }
    }

    /// Main thread only.
    var isRunning: Bool { engine?.isRunning ?? false }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        engine = nil
    }
}

/// Plays an audio file audibly (looping) through the default output with
/// AVAudioEngine + AVAudioPlayerNode and analyses exactly what is played via a
/// tap on the player node. Timestamps = tap host time + output presentation latency.
///
/// Synchronization: engine control on the main thread only; the tap block runs
/// on an AVAudioEngine thread and touches only the `CaptureSink`.
final class FileCapture: AudioCapture, @unchecked Sendable {
    private let sink: CaptureSink
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    init(sink: CaptureSink) {
        self.sink = sink
    }

    func start(url: URL) throws -> (String, Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CaptureError("“\(url.lastPathComponent)” contains no audio.")
        }
        try file.read(into: buffer)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let latency = engine.outputNode.presentationLatency
        Self.installTap(on: player, format: format, sink: sink, latency: latency)
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        engine.prepare()
        try engine.start()
        player.play()
        self.engine = engine
        self.player = player
        return ("\(url.lastPathComponent) (file)", format.sampleRate)
    }

    private static func installTap(on node: AVAudioNode, format: AVAudioFormat, sink: CaptureSink, latency: Double) {
        let sr = format.sampleRate
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, when in
            let frames = Int(buf.frameLength)
            guard frames > 0 else { return }
            let t = (when.isHostTimeValid ? HostClock.seconds(fromHostTime: when.hostTime)
                                          : HostClock.now() - Double(frames) / sr) + latency
            sink.push(buf.audioBufferList, frames: frames, hostTime: t, sampleRate: sr)
        }
    }

    func stop() {
        player?.removeTap(onBus: 0)
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }
}

struct CaptureError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
