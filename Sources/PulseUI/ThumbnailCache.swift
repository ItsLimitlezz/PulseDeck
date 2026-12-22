import Foundation
import AppKit
import AVFoundation
import ImageIO
import PulseCore

/// Async thumbnails for video / image files. Decoding happens off the main actor, a few at a
/// time and most recently asked for first, so scrolling a library of thousands stays quick:
/// requests whose view has scrolled away are dropped before they start. Memory is bounded.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    enum Size: Int, Sendable {
        /// Library tiles.
        case small = 240
        /// Grid cells and the clip panel.
        case regular = 480
    }

    private struct Key: Hashable {
        var path: String
        var size: Size
        var cacheKey: NSString { "\(size.rawValue):\(path)" as NSString }
    }

    private final class Job {
        let ref: MediaRef
        let isVideo: Bool
        var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
        var started = false
        init(ref: MediaRef, isVideo: Bool) { self.ref = ref; self.isVideo = isVideo }
    }

    private let images: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 128 << 20   // bytes: about 250 grid or 1000 library thumbnails
        return c
    }()
    /// When a file last failed; tried again after a while (a drive may come back).
    private var failed: [String: Date] = [:]
    private var jobs: [Key: Job] = [:]
    /// Waiting jobs, newest last.
    private var queue: [Key] = []
    private var running = 0
    private var nextWaiter = 0
    private static let maxRunning = 3
    private static let retryAfter: TimeInterval = 15

    /// Decodes started so far (tests).
    private(set) var startedCount = 0

    func cached(_ ref: MediaRef, size: Size = .regular) -> NSImage? {
        images.object(forKey: Key(path: ref.path, size: size).cacheKey)
    }

    /// The thumbnail, or nil if the file can't be read or the calling task is cancelled first.
    func thumbnail(for content: ClipContent, size: Size = .regular) async -> NSImage? {
        guard let ref = content.mediaRef else { return nil }
        if let img = cached(ref, size: size) { return img }
        if let when = failed[ref.path] {
            if Date().timeIntervalSince(when) < Self.retryAfter { return nil }
            failed[ref.path] = nil
        }
        let key = Key(path: ref.path, size: size)
        nextWaiter += 1
        let id = nextWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { c.resume(); return }
                let job = jobs[key] ?? Job(ref: ref, isVideo: content.isVideo)
                job.waiters[id] = c
                jobs[key] = job
                if !job.started {
                    queue.removeAll { $0 == key }
                    queue.append(key)
                }
                startNext()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(key, waiter: id) }
        }
        return cached(ref, size: size)
    }

    private func cancel(_ key: Key, waiter: Int) {
        guard let job = jobs[key], let c = job.waiters.removeValue(forKey: waiter) else { return }
        c.resume()
        if job.waiters.isEmpty, !job.started {
            jobs[key] = nil
            queue.removeAll { $0 == key }
        }
    }

    private func startNext() {
        while running < Self.maxRunning, let key = queue.popLast(), let job = jobs[key] {
            running += 1
            startedCount += 1
            job.started = true
            let ref = job.ref, isVideo = job.isVideo, pixels = key.size.rawValue
            Task {
                let cg = await Task.detached(priority: .utility) {
                    let url = ref.resolveURL()
                    return isVideo ? await Self.videoThumbnail(url, pixels) : Self.imageThumbnail(url, pixels)
                }.value
                finish(key, cg)
            }
        }
    }

    private func finish(_ key: Key, _ cg: CGImage?) {
        running -= 1
        if let cg {
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            images.setObject(img, forKey: key.cacheKey, cost: cg.bytesPerRow * cg.height)
        } else {
            failed[key.path] = Date()
        }
        if let job = jobs.removeValue(forKey: key) { for c in job.waiters.values { c.resume() } }
        startNext()
    }

    nonisolated private static func videoThumbnail(_ url: URL, _ pixels: Int) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: pixels, height: pixels * 9 / 16)
        gen.requestedTimeToleranceBefore = .positiveInfinity
        gen.requestedTimeToleranceAfter = .positiveInfinity
        var at = CMTime(seconds: 1, preferredTimescale: 600)
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 {
            at = CMTime(seconds: min(1, duration.seconds * 0.25), preferredTimescale: 600)
        }
        if let result = try? await gen.image(at: at) { return result.image }
        return try? await gen.image(at: .zero).image
    }

    nonisolated private static func imageThumbnail(_ url: URL, _ pixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
