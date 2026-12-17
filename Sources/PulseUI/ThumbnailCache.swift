import Foundation
import AppKit
import AVFoundation
import ImageIO
import PulseCore

/// Async thumbnail generation for video / image clips, cached by path.
/// Decoding happens off the main actor; only the finished CGImage hops back.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private var images: [String: NSImage] = [:]
    private var failed: Set<String> = []
    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    func cached(_ ref: MediaRef) -> NSImage? { images[ref.path] }

    func thumbnail(for content: ClipContent) async -> NSImage? {
        guard let ref = content.mediaRef else { return nil }
        let key = ref.path
        if let img = images[key] { return img }
        if failed.contains(key) { return nil }
        let task: Task<CGImage?, Never>
        if let t = inFlight[key] {
            task = t
        } else {
            let url = ref.resolveURL()
            let isVideo: Bool = { if case .video = content { return true }; return false }()
            task = Task.detached(priority: .utility) {
                isVideo ? await Self.videoThumbnail(url) : Self.imageThumbnail(url)
            }
            inFlight[key] = task
        }
        let cg = await task.value
        inFlight[key] = nil
        guard let cg else { failed.insert(key); return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        images[key] = img
        return img
    }

    nonisolated private static func videoThumbnail(_ url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 270)
        gen.requestedTimeToleranceBefore = .positiveInfinity
        gen.requestedTimeToleranceAfter = .positiveInfinity
        var at = CMTime(seconds: 1, preferredTimescale: 600)
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 {
            at = CMTime(seconds: min(1, duration.seconds * 0.25), preferredTimescale: 600)
        }
        if let result = try? await gen.image(at: at) { return result.image }
        return try? await gen.image(at: .zero).image
    }

    nonisolated private static func imageThumbnail(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
