import Foundation
import CoreAudio
import CoreMedia
import CoreGraphics
import ScreenCaptureKit
import os
import PulseCore

/// ScreenCaptureKit audio capture (fallback when the process tap is unavailable).
///
/// The filter contains only Spotify's `SCRunningApplication` on the main
/// display (or the whole display for `.allSystem`), with
/// `excludesCurrentProcessAudio`. Video is reduced to 2×2 px at 1 fps and
/// thrown away. Audio sample buffers are timestamped with their PTS, which is
/// in the host-time clock domain.
///
/// Synchronization: `state` (unfair lock) guards the stream reference and the
/// stopped flag. Sample callbacks run serially on `audioQueue` (the single
/// producer for the sink) and touch only the sink and `scratch`.
final class ScreenAudioCapture: NSObject, AudioCapture, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct State {
        var stream: SCStream?
        var stopped = false
    }

    private let target: TapTarget
    private let sink: CaptureSink
    private let onEvent: CaptureEventHandler
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let audioQueue = DispatchQueue(label: "PulseDeck.SCKAudio", qos: .userInteractive)
    private let videoQueue = DispatchQueue(label: "PulseDeck.SCKVideo", qos: .utility)
    private let scratch = ScratchBufferList(capacity: 16)

    init(target: TapTarget, sink: CaptureSink, onEvent: @escaping CaptureEventHandler) {
        self.target = target
        self.sink = sink
        self.onEvent = onEvent
    }

    var sourceName: String {
        target == .spotify ? "Spotify (ScreenCaptureKit)" : "All system audio (ScreenCaptureKit)"
    }

    private var isStopped: Bool { state.withLockUnchecked { $0.stopped } }

    func start() {
        Task.detached(priority: .userInitiated) { [self] in await run() }
    }

    func stop() {
        let stream: SCStream? = state.withLockUnchecked { st in
            st.stopped = true
            let s = st.stream
            st.stream = nil
            return s
        }
        stream?.stopCapture { _ in }
    }

    private func run() async {
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            if !CGPreflightScreenCaptureAccess() {
                onEvent(.failed(message: "Screen & System Audio Recording permission is required for ScreenCaptureKit capture. Enable PulseDeck in \(PrivacyText.screenCapture) (you may need to relaunch PulseDeck afterwards).",
                                pane: .screenCapture))
                return
            }
        }
        while !isStopped {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                    onEvent(.failed(message: "ScreenCaptureKit found no display to attach the audio capture to.", pane: nil))
                    return
                }
                let filter: SCContentFilter
                switch target {
                case .spotify:
                    guard let app = content.applications.first(where: { $0.bundleIdentifier.hasPrefix(TapTarget.spotifyBundleID) }) else {
                        onEvent(.waiting(message: "Waiting for Spotify — it isn't running. PulseDeck retries every 2 s.", pane: nil))
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        continue
                    }
                    filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
                case .allSystem:
                    let own = content.applications.filter { $0.processID == getpid() }
                    filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                }

                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48000
                config.channelCount = 2
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                config.queueDepth = 3
                config.showsCursor = false

                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
                try await stream.startCapture()
                let keep: Bool = state.withLockUnchecked { st in
                    if st.stopped { return false }
                    st.stream = stream
                    return true
                }
                if !keep {
                    try? await stream.stopCapture()
                    return
                }
                onEvent(.running(source: sourceName, sampleRate: 48000))
                return
            } catch is CancellationError {
                return
            } catch {
                onEvent(.failed(message: Self.describe(error), pane: Self.isPermissionError(error) ? .screenCapture : nil))
                return
            }
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userDeclined.rawValue
    }

    static func describe(_ error: Error) -> String {
        if isPermissionError(error) {
            return "Screen & System Audio Recording was denied. Enable PulseDeck in \(PrivacyText.screenCapture)."
        }
        return "ScreenCaptureKit error: \(error.localizedDescription)"
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard !isStopped else { return }
        onEvent(.failed(message: Self.describe(error), pane: Self.isPermissionError(error) ? .screenCapture : nil))
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0,
              let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) else { return }
        let asbd = asbdPtr.pointee
        var block: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: scratch.pointer,
            bufferListSize: scratch.byteSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block)
        guard status == noErr else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let t = pts.isValid ? pts.seconds : HostClock.now() - Double(frames) / max(asbd.mSampleRate, 1)
        let sr = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 {
            sink.push(UnsafePointer(scratch.pointer), frames: frames, hostTime: t, sampleRate: sr)
        } else if asbd.mBitsPerChannel == 16, asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
                  let data = scratch.pointer.pointee.mBuffers.mData {
            sink.push(interleavedInt16: data.assumingMemoryBound(to: Int16.self), frames: frames,
                      channels: Int(max(1, asbd.mChannelsPerFrame)), hostTime: t, sampleRate: sr)
        }
        _ = block // keeps the block buffer alive until here
    }
}
