import XCTest
import AppKit
import SwiftUI
import CoreText
import PulseCore
@testable import PulseUI

/// Draws the control window off screen for a visual check, with the mock engines and a temporary folder: no window
/// is shown, no audio is captured and no saved show is touched. Skipped unless a folder is given:
///
///     PULSEDECK_RENDER_DIR=build/renders swift test --filter RenderHarness
///
/// `PULSEDECK_RENDER_PREVIEW=picture.png` puts a picture in the preview and plays Dubstep, for the README screenshot.
/// `PULSEDECK_RENDER_ONLY=screens` draws only the scenes whose name contains that text.
@MainActor
final class RenderHarness: XCTestCase {
    private static let wide = CGSize(width: 1600, height: 980), laptop = CGSize(width: 1280, height: 800)
    private static let small = CGSize(width: 960, height: 680), portrait = CGSize(width: 1080, height: 1500)

    private var out = URL(fileURLWithPath: "/")
    private var only = ""

    func testRenderScenes() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PULSEDECK_RENDER_DIR"] else { throw XCTSkip("set PULSEDECK_RENDER_DIR to render") }
        _ = NSApplication.shared   // views read NSApp
        out = URL(fileURLWithPath: path)
        only = env["PULSEDECK_RENDER_ONLY"] ?? ""
        let picture = env["PULSEDECK_RENDER_PREVIEW"].flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        MockPreviewView.picture = picture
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

        let audio = MockAudioEngine()
        let model = AppModel(audio: audio, render: MockRenderEngine())
        model.autosaveURL = temp.appendingPathComponent("Autosave.pulsedeck")   // also moves the library and venue files
        model.autosaveEnabled = false
        model.bootstrap()
        defer { model.shutdown() }
        model.show.audio.source = .testBeat
        model.show.audio.testBPM = 126
        model.applyGenreBank()
        model.startAudio()
        model.triggerColumn(bank: 0, slot: 1)

        // The main window: a playing clip selected, then an empty cell.
        model.select(CellRef(layer: 0, bank: 0, slot: 1))
        try await shoot(model, "01-main", [Self.wide, Self.laptop, Self.small, Self.portrait])
        if picture != nil {
            model.triggerColumn(bank: 0, slot: 5)
            model.select(CellRef(layer: 0, bank: 0, slot: 5))
        }
        try await shoot(model, "02-title-bar", [Self.laptop], chrome: true)
        model.setCell(layer: 2, column: 6, clip: nil)
        model.select(CellRef(layer: 2, bank: 0, slot: 6))
        model.show.layers[1].solo = true
        try await shoot(model, "03-empty-cell-solo", [Self.small])
        model.show.layers[1].solo = false

        // Library, with a few banks; what plays is in another bank than the one shown.
        model.rightTab = .library
        try await shoot(model, "04-library-empty", [Self.small])
        model.renameBank(0, to: "Warm-up")
        for name in ["Peak time", "Closing", "Logos"] { model.addBank(name: name) }
        model.library.add([media])
        await model.library.settle()
        model.library.setTag("slow", on: true, for: Set(model.library.items.prefix(9).map(\.id)))
        model.placeLibraryItems(model.library.items.prefix(5).map(\.id), at: CellRef(layer: 1, bank: 1, slot: 1))
        model.showBank(1)
        model.library.selection = Set(model.library.items.dropFirst().prefix(2).map(\.id))
        try await shoot(model, "05-library-bank-2", [Self.wide, Self.small])
        model.showBank(0)

        // Eight layers.
        while model.addLayer() != nil {}
        model.select(CellRef(layer: 1, bank: 0, slot: 1))
        model.show.autopilot.enabled = true
        model.show.autopilot.layerShuffle = true
        model.rightTab = .autoVJ
        try await shoot(model, "06-eight-layers-auto-vj", [Self.wide, Self.small, Self.portrait])
        model.show.autopilot.enabled = false
        model.show.autopilot.layerShuffle = false
        while model.show.layers.count > Show.layerCount, model.removeLayer(model.show.layers.count - 1) {}

        // The song and the audio source.
        model.rightTab = .looks
        audio.simulatedSection = .buildup; audio.simulatedBuildup = 0.6
        try await shoot(model, "07-looks-build-up", [Self.wide, Self.small])
        audio.simulatedSection = .drop; audio.simulatedBuildup = 0; audio.simulatedDropTime = HostClock.now()
        model.rightTab = .system
        model.show.fx.blackout = true
        model.show.safety.strobeLimiterEnabled = false
        try await shoot(model, "08-safety-blackout-drop", [Self.laptop])
        model.show.fx.blackout = false
        model.show.safety.strobeLimiterEnabled = true
        audio.simulatedSection = .normal; audio.simulatedDropTime = 0
        model.show.audio.source = .microphone
        model.startAudio()
        model.rightTab = .fx
        try await shoot(model, "09-microphone-fx", [Self.laptop, Self.small])
        audio.tempoSourceStatus = Self.players()
        model.show.audio.tempoSource = .proDJLink
        try await shoot(model, "10-pro-dj-link", [Self.laptop, Self.small])
        try await shoot("11-tempo-source-players", panel(TempoSourcePanel(model: model)), CGSize(width: 384, height: 380))
        var link = TempoSourceStatus()
        link.kind = .abletonLink; link.clock = .following; link.peers = 2; link.sessionBPM = 126
        audio.tempoSourceStatus = link
        model.show.audio.tempoSource = .abletonLink
        try await shoot(model, "11-ableton-link", [Self.laptop])
        try await shoot("11-ableton-link-panel", panel(TempoSourcePanel(model: model)), CGSize(width: 384, height: 300))
        audio.tempoSourceStatus = TempoSourceStatus()
        model.show.audio.tempoSource = .audio
        audio.simulatedMessage = "PulseDeck needs permission to hear other apps."
        audio.simulatedPane = .microphone
        model.startAudio()
        try await shoot(model, "12-permission-banner", [Self.small])
        audio.simulatedMessage = nil; audio.simulatedPane = nil
        model.show.audio.source = .testBeat
        model.startAudio()

        // Outputs. `fullscreen` is only a flag here: the mock engine opens no window.
        model.rightTab = .screens
        let second = model.addScreen(preset: ResolutionPreset.all[0])
        model.autoArrangeStage(.sideBySide)
        model.saveVenueLayout(name: "Main room")
        let first = try XCTUnwrap(model.show.screens.first?.id)
        model.previewScreenID = first
        model.expandedScreenID = second
        try await shoot(model, "13-screens-expanded", [Self.wide, Self.small])
        model.expandedScreenID = nil
        model.show.screens[0].fullscreen = true
        try await shoot(model, "14-live-output", [Self.laptop, Self.small])
        model.selectedStageScreenID = first
        model.stageEditorOpen = true
        try await shoot(model, "15-stage-editor", [Self.wide, Self.small])
        model.matchRealWorldSize()
        model.setIdentifyAll(true)
        try await shoot(model, "16-stage-notice-identify", [Self.wide])
        model.setIdentifyAll(false)
        model.stageEditorOpen = false

        // Projection mapping: empty, then a pinned and bent surface with a mask and an edge blend.
        model.openMappingEditor(screenID: first)
        try await shoot(model, "23-mapping-empty", [Self.laptop])
        model.addMappingSurface()
        model.editSurface { s in
            s.name = "Column"
            s.corners = [CGPoint(x: 0.12, y: 0.1), CGPoint(x: 0.6, y: 0.2), CGPoint(x: 0.62, y: 0.8), CGPoint(x: 0.08, y: 0.9)]
            s.mesh = WarpMesh(columns: 4, rows: 3)
            for c in 1...2 { s.mesh.setPoint(column: c, row: 0, to: CGPoint(x: Double(c) / 3, y: 0.12)) }
            s.blend.right = 0.15
        }
        model.addMappingSurface()
        model.addMappingMask(ellipse: true)
        try await shoot(model, "24-mapping-mask", [Self.wide, Self.small])
        model.selectMapping(surface: model.show.screens[0].projection?.surfaces.first?.id, handle: .mesh(column: 1, row: 0))
        model.mappingEditor?.showsOutline = true
        try await shoot(model, "25-mapping-point", [Self.wide, Self.small])
        model.closeMappingEditor()
        model.show.screens[0].fullscreen = false

        // Whole panels, longer than the window shows, at the width of the narrow right column.
        try await shoot("17-panel-screens", panel(ScreensPanel(model: model)), CGSize(width: 376, height: 900))
        try await shoot("18-panel-looks", panel(LooksPanel(model: model)), CGSize(width: 376, height: 1100))
        try await shoot("19-panel-auto-vj", panel(AutoVJPanel(model: model)), CGSize(width: 376, height: 1300))
        try await shoot("20-panel-fx", panel(FXPanel(model: model)), CGSize(width: 376, height: 1300))
        try await shoot("21-panel-safety", panel(SystemPanel(model: model)), CGSize(width: 376, height: 1200))
        try await shoot("22-about", AboutView(), CGSize(width: 700, height: 400))
    }

    private static func players() -> TempoSourceStatus {
        var s = TempoSourceStatus()
        s.kind = .proDJLink
        s.clock = .following
        s.players = [
            TempoPlayer(id: 1, name: "CDJ-3000", role: .player, bpm: 126, isPlaying: true, onAir: false),
            TempoPlayer(id: 2, name: "CDJ-3000", role: .player, bpm: 126.02, isPlaying: true, onAir: true),
            TempoPlayer(id: 33, name: "DJM-A9", role: .mixer, bpm: 126),
        ]
        s.followedID = 2
        s.followReason = "on air"
        return s
    }

    private func panel(_ view: some View) -> some View {
        view.padding(12).frame(maxHeight: .infinity, alignment: .top)
            .font(Theme.ui(13)).foregroundStyle(Theme.text).tint(Theme.accent)
            .background(Theme.background).preferredColorScheme(.dark)
    }

    private func shoot(_ model: AppModel, _ name: String, _ sizes: [CGSize], chrome: Bool = false) async throws {
        for size in sizes {
            try await shoot("\(name)-\(Int(size.width))x\(Int(size.height))", MainView(model: model), size, chrome: chrome)
        }
    }

    /// `chrome` includes the title bar.
    private func shoot(_ name: String, _ view: some View, _ size: CGSize, chrome: Bool = false) async throws {
        guard only.isEmpty || name.contains(only) else { return }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: chrome ? [.titled, .closable, .miniaturizable, .resizable] : [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(700))   // thumbnails and meters
        host.layoutSubtreeIfNeeded()
        let target: NSView = chrome ? (host.superview ?? host) : host
        // Twice the points, so small text can be judged.
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(target.bounds.width * 2), pixelsHigh: Int(target.bounds.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = target.bounds.size
        target.cacheDisplay(in: target.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
        window.contentView = nil
        window.close()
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
