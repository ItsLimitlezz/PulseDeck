import XCTest
import AppKit
import SwiftUI
import CoreText
import PulseCore
@testable import PulseUI

/// Draws the control window off screen for a visual check. Skipped unless a folder is given:
/// `PULSEDECK_RENDER_DIR=build/renders swift test --filter RenderHarness`
@MainActor
final class RenderHarness: XCTestCase {
    func testRenderGridAndLibrary() async throws {
        guard let path = ProcessInfo.processInfo.environment["PULSEDECK_RENDER_DIR"] else {
            throw XCTSkip("set PULSEDECK_RENDER_DIR to render")
        }
        _ = NSApplication.shared   // views read NSApp
        let out = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Fonts")
        for f in try FileManager.default.contentsOfDirectory(at: fonts, includingPropertiesForKeys: nil) where f.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil)
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("PulseDeckRender-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let media = temp.appendingPathComponent("Loops")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for i in 0..<60 { try png(hue: CGFloat(i) / 60).write(to: media.appendingPathComponent("Loop \(i).png")) }

        let model = AppModel(audio: MockAudioEngine(), render: MockRenderEngine())
        model.autosaveURL = temp.appendingPathComponent("Autosave.pulsedeck")   // also moves the library file
        model.autosaveEnabled = false
        model.bootstrap()
        defer { model.shutdown() }
        model.applyGenreBank()
        try await shoot(model, "1-one-bank", out)

        model.renameBank(0, to: "Warm-up")
        for name in ["Peak time", "Closing", "Logos"] { model.addBank(name: name) }
        model.library.add([media])
        await model.library.settle()
        model.library.setTag("slow", on: true, for: Set(model.library.items.prefix(9).map(\.id)))
        model.placeLibraryItems(model.library.items.prefix(5).map(\.id), at: CellRef(layer: 1, bank: 1, slot: 1))
        model.triggerColumn(bank: 0, slot: 2)
        model.rightTab = .library
        try await shoot(model, "2-library-bank-2", out)

        model.showBank(0)
        while model.addLayer() != nil {}
        model.rightTab = .autoVJ
        try await shoot(model, "3-eight-layers", out)
        model.rightTab = .screens
        model.expandedScreenID = model.show.screens.first?.id
        try await shoot(model, "4-screens-eight-layers", out)
    }

    private func shoot(_ model: AppModel, _ name: String, _ out: URL) async throws {
        for size in [CGSize(width: 1600, height: 980), CGSize(width: 960, height: 680), CGSize(width: 1080, height: 1500)] {
            let host = NSHostingView(rootView: MainView(model: model))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(700))   // thumbnails
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = out.appendingPathComponent("\(name)-\(Int(size.width))x\(Int(size.height)).png")
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
            window.contentView = nil
            window.close()
        }
    }

    private func png(hue: CGFloat) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(hue: hue, saturation: 0.8, brightness: 0.8, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 320, height: 180).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
