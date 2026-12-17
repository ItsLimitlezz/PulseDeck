import Foundation
import CoreAudio
import PulseCore

/// Status events from a capture source to the engine (delivered on any thread).
enum CaptureEvent: Sendable {
    /// Audio is flowing (or about to): source description + sample rate.
    case running(source: String, sampleRate: Double)
    /// Not capturing yet but retrying (e.g. Spotify not running).
    case waiting(message: String, pane: PrivacyPane?)
    /// Capture failed; `pane` tells the UI which privacy pane to offer.
    case failed(message: String, pane: PrivacyPane?)
    /// The device configuration changed; the engine should restart the capture.
    case needsRestart
}

typealias CaptureEventHandler = @Sendable (CaptureEvent) -> Void

/// A running capture source. `stop()` must guarantee that the source no longer
/// writes into its `CaptureSink` once it returns (or that further writes are
/// harmless because the sink has been detached).
protocol AudioCapture: AnyObject, Sendable {
    func stop()
}

/// A preallocated AudioBufferList with room for `capacity` buffers, used to
/// re-slice ABLs inside real-time callbacks without allocating.
final class ScratchBufferList: @unchecked Sendable {
    let capacity: Int
    let pointer: UnsafeMutablePointer<AudioBufferList>
    let byteSize: Int

    init(capacity: Int = 16) {
        self.capacity = capacity
        byteSize = AudioBufferList.sizeInBytes(maximumBuffers: capacity)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteSize, alignment: 16)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteSize)
        pointer = raw.assumingMemoryBound(to: AudioBufferList.self)
        pointer.pointee.mNumberBuffers = UInt32(capacity)
    }

    deinit { UnsafeMutableRawPointer(pointer).deallocate() }

    /// Real-time safe: copies buffers `[first, first + count)` of `src` (struct copies only).
    @inline(__always)
    func slice(_ src: UnsafePointer<AudioBufferList>, first: Int) -> UnsafePointer<AudioBufferList> {
        let s = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: src))
        let d = UnsafeMutableAudioBufferListPointer(pointer)
        let n = max(0, min(capacity, s.count - first))
        pointer.pointee.mNumberBuffers = UInt32(n)
        for i in 0..<n { d[i] = s[first + i] }
        return UnsafePointer(pointer)
    }
}

/// Frames in the first buffer of a Float32 ABL.
@inline(__always)
func float32FrameCount(_ abl: UnsafePointer<AudioBufferList>) -> Int {
    guard abl.pointee.mNumberBuffers > 0 else { return 0 }
    let b = abl.pointee.mBuffers
    return Int(b.mDataByteSize) / (MemoryLayout<Float>.size * max(1, Int(b.mNumberChannels)))
}

@inline(__always)
func hostSeconds(_ ts: UnsafePointer<AudioTimeStamp>, fallbackFrames: Int, sampleRate: Double) -> Double {
    if ts.pointee.mFlags.contains(.hostTimeValid), ts.pointee.mHostTime != 0 {
        return HostClock.seconds(fromHostTime: ts.pointee.mHostTime)
    }
    return HostClock.now() - Double(fallbackFrames) / max(sampleRate, 1)
}

enum PrivacyText {
    static let audioCapture = "System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only"
    static let screenCapture = "System Settings › Privacy & Security › Screen & System Audio Recording"
    static let microphone = "System Settings › Privacy & Security › Microphone"
}
