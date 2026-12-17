import AppKit
import Metal
import QuartzCore
import PulseCore

/// NSView backed by a CAMetalLayer. `fixedDrawableSize` pins the drawable to the
/// output pixel size (the layer scales it aspect-correct into the view);
/// nil tracks the view's backing size (preview).
@MainActor
final class MetalHostView: NSView {
    let metalLayer: CAMetalLayer
    var fixedDrawableSize: CGSize? {
        didSet { updateDrawableSize() }
    }
    /// Hide the mouse cursor while it is over this view (fullscreen outputs).
    var hidesCursor = false {
        didSet { if !hidesCursor { setCursorHidden(false) } }
    }
    private var cursorHidden = false
    private var tracking: NSTrackingArea?
    /// Double-click on the output toggles fullscreen.
    var onDoubleClick: (() -> Void)?

    init(device: MTLDevice, frame: NSRect) {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = GPUContext.pixelFormat
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.displaySyncEnabled = true
        layer.allowsNextDrawableTimeout = true
        layer.isOpaque = true
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.contentsGravity = .resizeAspect
        layer.needsDisplayOnBoundsChange = false
        metalLayer = layer
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        updateDrawableSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        metalLayer.contentsScale = window?.backingScaleFactor ?? 2
        updateDrawableSize()
    }

    func updateDrawableSize() {
        let size: CGSize
        if let fixed = fixedDrawableSize {
            size = fixed
        } else {
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            size = CGSize(width: max(16, (bounds.width * scale).rounded()), height: max(16, (bounds.height * scale).rounded()))
        }
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }

    // MARK: Cursor hiding

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick { onDoubleClick() } else { super.mouseDown(with: event) }
    }

    override func mouseEntered(with event: NSEvent) { if hidesCursor { setCursorHidden(true) } }
    override func mouseExited(with event: NSEvent) { setCursorHidden(false) }
    override func cursorUpdate(with event: NSEvent) {
        if hidesCursor { setCursorHidden(true) } else { super.cursorUpdate(with: event) }
    }

    func syncCursorWithMouseLocation() {
        guard hidesCursor, let window else { return }
        setCursorHidden(window.frame.contains(NSEvent.mouseLocation))
    }

    func setCursorHidden(_ hidden: Bool) {
        guard hidden != cursorHidden else { return }
        cursorHidden = hidden
        if hidden { NSCursor.hide() } else { NSCursor.unhide() }
    }
}

/// Output window. Borderless fullscreen windows must be able to become key so Esc works.
/// Native fullscreen and zoom are never used: the green button, ⌃⌘F and the
/// "Enter Full Screen" menu item all route to `onToggleFullscreen`, and the UI
/// flips `ScreenConfig.fullscreen` (borderless window over the display).
@MainActor
final class OutputWindow: NSWindow {
    var onEscape: (() -> Void)?
    var onToggleFullscreen: (() -> Void)?

    /// Fullscreen output (no title bar). Note: `StyleMask.borderless` is 0, so
    /// `styleMask.contains(.borderless)` is always true; test `.titled` instead.
    var isBorderlessOutput: Bool { !styleMask.contains(.titled) }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !isBorderlessOutput }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
        } else if OutputWindow.isToggleShortcut(event) {
            onToggleFullscreen?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if OutputWindow.isToggleShortcut(event) {
            onToggleFullscreen?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func toggleFullScreen(_ sender: Any?) { onToggleFullscreen?() }
    override func zoom(_ sender: Any?) { onToggleFullscreen?() }

    /// ⌃⌘F
    static func isToggleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.contains(.control) && flags.contains(.command)
            && event.charactersIgnoringModifiers?.lowercased() == "f"
    }
}

/// Owns the window(s) and render loop of one enabled `ScreenConfig`.
@MainActor
final class OutputController: NSObject, NSWindowDelegate {
    let screenID: UUID
    private let core: EngineCore
    private let emit: (RenderEvent) -> Void
    private let userClosed: () -> Void

    private var config: ScreenConfig
    private var index: Int
    private var windows: [OutputWindow] = []
    private var views: [MetalHostView] = []
    private var loop: RenderLoop?
    private var layoutKey: LayoutKey?
    private var sizeKey: SizeKey?
    private var tearingDown = false
    /// Re-entrancy guard: AppKit can call back into `update` while windows are being built.
    private var rebuilding = false
    private var pendingRebuild = false
    /// Set when the user pressed Esc; cleared once the show's `fullscreen` turns false.
    private var escOverride = false
    /// Presentation options to restore after hiding the menu bar / Dock.
    private var savedPresentation: NSApplication.PresentationOptions?

    private struct LayoutKey: Equatable {
        var wall: Bool
        var columns: Int
        var rows: Int
        var fullscreen: Bool
        var displayID: UInt32?
        var displayName: String?
        var displayUUID: String?
        var tileDisplayIDs: [UInt32?]
        var tileDisplayUUIDs: [String?]
    }

    private struct SizeKey: Equatable {
        var width: Int
        var height: Int
        var rotation: OutputRotation
        var bezel: Float
        var panelW: Float
        var panelH: Float
    }

    init(config: ScreenConfig, index: Int, core: EngineCore,
         emit: @escaping (RenderEvent) -> Void, userClosed: @escaping () -> Void) {
        self.screenID = config.id
        self.config = config
        self.index = index
        self.core = core
        self.emit = emit
        self.userClosed = userClosed
        super.init()
    }

    private var effectiveFullscreen: Bool { config.fullscreen && !escOverride }

    /// Applies a (possibly changed) config. Rebuilds windows only when the layout changes.
    func update(_ newConfig: ScreenConfig, index newIndex: Int, force: Bool = false) {
        config = newConfig
        index = newIndex
        if !newConfig.fullscreen { escOverride = false }
        let lk = LayoutKey(wall: config.wall.enabled, columns: max(1, config.wall.columns), rows: max(1, config.wall.rows),
                           fullscreen: effectiveFullscreen, displayID: config.displayID, displayName: config.displayName,
                           displayUUID: config.displayUUID,
                           tileDisplayIDs: config.wall.enabled ? config.wall.tileDisplayIDs : [],
                           tileDisplayUUIDs: config.wall.enabled ? config.wall.tileDisplayUUIDs : [])
        let sk = SizeKey(width: config.width, height: config.height, rotation: config.rotation,
                         bezel: config.wall.bezelMM, panelW: config.wall.panelWidthMM, panelH: config.wall.panelHeightMM)
        if rebuilding {
            // Called from inside rebuild() (e.g. a key/screen notification): redo it afterwards.
            if force || lk != layoutKey { pendingRebuild = true }
            return
        }
        if force || lk != layoutKey || windows.isEmpty {
            rebuilding = true
            rebuild()
            layoutKey = lk
            sizeKey = sk
            rebuilding = false
            if pendingRebuild {
                pendingRebuild = false
                Task { @MainActor [weak self] in
                    guard let self, !self.windows.isEmpty else { return }
                    self.update(self.config, index: self.index, force: true)
                }
            }
        } else if sk != sizeKey {
            sizeKey = sk
            applySizes(resizeWindows: true)
        }
        let title = "PulseDeck — \(config.name)"
        for (i, w) in windows.enumerated() {
            let t = windows.count > 1 ? "\(title) [\(i + 1)/\(windows.count)]" : title
            if w.title != t { w.title = t }
        }
    }

    /// Ordered teardown: stop the render thread, wait (≤100 ms) until it has
    /// invalidated its display link, and only then close the windows (which
    /// releases the views and their CAMetalLayers). If the thread is slow to
    /// exit, the windows are hidden-and-closed later from its exit handler.
    func teardown() {
        tearingDown = true
        defer { tearingDown = false }
        let oldLoop = loop
        loop = nil
        let oldWindows = windows
        let oldViews = views
        windows = []
        views = []
        for v in oldViews {
            v.setCursorHidden(false)
            v.onDoubleClick = nil
        }
        for w in oldWindows {
            w.delegate = nil
            w.onEscape = nil
            w.onToggleFullscreen = nil
        }
        restorePresentation()
        guard let oldLoop else {
            OutputController.close(oldWindows)
            return
        }
        oldLoop.stop()
        if oldLoop.waitUntilExited(timeout: 0.1) {
            OutputController.close(oldWindows)
        } else {
            // Keep windows (and their layers) alive until the thread is gone.
            let box = WindowBox(oldWindows)
            oldLoop.onExit {
                Task { @MainActor in OutputController.close(box.windows) }
            }
        }
    }

    private static func close(_ windows: [OutputWindow]) {
        for w in windows {
            w.orderOut(nil)
            w.close()
        }
    }

    // MARK: Building

    private func tileOutputSize() -> CGSize {
        let w = max(16, config.width), h = max(16, config.height)
        return config.rotation.swapsAxes ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    private func rebuild() {
        teardown()
        let tileCount = config.wall.enabled ? max(1, config.wall.columns) * max(1, config.wall.rows) : 1
        let outSize = tileOutputSize()
        var tileIndices: [Int] = []
        // Windowed outputs without a display open on a display that is NOT showing the
        // control window when there is one (so they never cover the controls); on a
        // single-display Mac they go to the bottom-right corner of that display.
        let controlScreen = NSApp.windows.first(where: { !($0 is OutputWindow) && $0.isVisible && $0.canBecomeMain })?.screen
            ?? NSScreen.main
        let spareScreen = NSScreen.screens.first(where: { $0 != controlScreen })
        let gridScreen = spareScreen ?? controlScreen ?? NSScreen.screens.first
        let onControlScreen = spareScreen == nil
        let cols = config.wall.enabled ? max(1, config.wall.columns) : 1
        let rows = config.wall.enabled ? max(1, config.wall.rows) : 1
        let gridContent = gridScreen.map { windowedContentSize(output: outSize, on: $0, columns: cols, rows: rows) }

        for tile in 0..<tileCount {
            let target = RenderEngine.resolveScreen(config, tile: tile)
            let window: OutputWindow
            let view = MetalHostView(device: core.gpu.device, frame: NSRect(origin: .zero, size: CGSize(width: 320, height: 180)))
            view.fixedDrawableSize = outSize
            let fullscreenScreen: NSScreen? = {
                guard effectiveFullscreen else { return nil }
                if let target { return target }
                // Fullscreen with no display chosen: the main display (single outputs only).
                return (!config.wall.enabled && !config.hasDisplay) ? NSScreen.main : nil
            }()
            if let fs = fullscreenScreen {
                window = OutputWindow(contentRect: fs.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.level = .screenSaver
                window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
                window.hasShadow = false
                window.setFrame(fs.frame, display: false)
                view.hidesCursor = true
            } else {
                let screen = target ?? gridScreen
                let content: CGSize
                if config.wall.enabled && target == nil, let gc = gridContent {
                    content = gc
                } else if let screen {
                    content = windowedContentSize(output: outSize, on: screen, columns: 1, rows: 1)
                } else {
                    content = CGSize(width: 640, height: 360)
                }
                window = OutputWindow(contentRect: NSRect(origin: .zero, size: content),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                      backing: .buffered, defer: false)
                window.contentAspectRatio = outSize
                // Shows the fullscreen glyph on the green button; toggleFullScreen/zoom are overridden.
                window.collectionBehavior = [.fullScreenPrimary]
                if let screen {
                    let frameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: content)).size
                    let vf = screen.visibleFrame
                    var origin: CGPoint
                    if config.wall.enabled && target == nil {
                        // Arrange tiles side by side like the physical wall.
                        let c = tile % cols, r = tile / cols
                        let totalW = frameSize.width * CGFloat(cols), totalH = frameSize.height * CGFloat(rows)
                        origin = CGPoint(x: vf.midX - totalW / 2 + CGFloat(c) * frameSize.width,
                                         y: vf.midY + totalH / 2 - CGFloat(r + 1) * frameSize.height)
                    } else if (target == nil && onControlScreen) || (target != nil && target == controlScreen) {
                        // Bottom-right corner, cascading, so the control surface stays usable.
                        let cascade = CGFloat(index % 6) * 28
                        origin = CGPoint(x: vf.maxX - frameSize.width - 24 - cascade, y: vf.minY + 24 + cascade)
                    } else {
                        let cascade = CGFloat(index % 6) * 28
                        origin = CGPoint(x: vf.midX - frameSize.width / 2 + cascade, y: vf.midY - frameSize.height / 2 - cascade)
                    }
                    origin.x = max(vf.minX, min(origin.x, vf.maxX - frameSize.width))
                    origin.y = max(vf.minY, min(origin.y, vf.maxY - frameSize.height))
                    window.setFrameOrigin(origin)
                }
            }
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.backgroundColor = .black
            window.isOpaque = true
            window.title = "PulseDeck — \(config.name)"
            window.contentView = view
            window.delegate = self
            window.onEscape = { [weak self] in self?.handleEscape() }
            window.onToggleFullscreen = { [weak self] in self?.requestToggle() }
            view.onDoubleClick = { [weak self] in self?.requestToggle() }
            windows.append(window)
            views.append(view)
            tileIndices.append(tile)
        }

        // Show windows; a fullscreen window covering the key window's display takes key focus.
        let keyScreen = NSApp.keyWindow?.screen ?? NSScreen.main
        for (i, w) in windows.enumerated() {
            if views[i].hidesCursor, w.screen == keyScreen || NSApp.keyWindow == nil {
                w.makeKeyAndOrderFront(nil)
            } else {
                w.orderFrontRegardless()
            }
            views[i].updateDrawableSize()
            views[i].syncCursorWithMouseLocation()
        }

        let newLoop = RenderLoop(role: .output(screenID), core: core, layers: views.map(\.metalLayer), tiles: tileIndices)
        loop = newLoop
        newLoop.start()
    }

    /// Content size for a windowed output: fits ~45% of the screen height (and a
    /// sane width), keeping the output aspect. For wall grids, the whole grid fits.
    private func windowedContentSize(output: CGSize, on screen: NSScreen, columns: Int, rows: Int) -> CGSize {
        let vf = screen.visibleFrame
        let aspect = output.width / max(output.height, 1)
        var h = vf.height * 0.45 / CGFloat(rows)
        var w = h * aspect
        let maxW = vf.width * (columns > 1 ? 0.9 : 0.6) / CGFloat(columns)
        if w > maxW {
            w = maxW
            h = w / aspect
        }
        return CGSize(width: w.rounded(), height: h.rounded())
    }

    private func applySizes(resizeWindows: Bool) {
        let outSize = tileOutputSize()
        for (i, view) in views.enumerated() {
            view.fixedDrawableSize = outSize
            let w = windows[i]
            guard !w.isBorderlessOutput, resizeWindows else { continue }
            w.contentAspectRatio = outSize
            let current = w.contentRect(forFrameRect: w.frame)
            let aspect = outSize.width / max(outSize.height, 1)
            var size = CGSize(width: current.height * aspect, height: current.height)
            if let screen = w.screen ?? NSScreen.main, size.width > screen.visibleFrame.width * 0.9 {
                size = windowedContentSize(output: outSize, on: screen, columns: 1, rows: 1)
            }
            let top = w.frame.maxY
            var frame = w.frameRect(forContentRect: NSRect(origin: current.origin, size: size))
            frame.origin.y = top - frame.height
            w.setFrame(frame, display: true)
        }
    }

    // MARK: Events

    private func requestToggle() {
        emit(.fullscreenToggleRequested(screenID: screenID))
    }

    /// The display with the menu bar (and normally the Dock).
    private static var menuBarScreen: NSScreen? { NSScreen.screens.first }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let w = notification.object as? OutputWindow, w.isBorderlessOutput,
              let screen = w.screen, screen == OutputController.menuBarScreen else { return }
        if savedPresentation == nil { savedPresentation = NSApp.presentationOptions }
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
    }

    func windowDidResignKey(_ notification: Notification) {
        restorePresentation()
    }

    private func restorePresentation() {
        guard let saved = savedPresentation else { return }
        savedPresentation = nil
        NSApp.presentationOptions = saved
    }

    private func handleEscape() {
        guard effectiveFullscreen else { return }
        escOverride = true
        update(config, index: index, force: true)
        emit(.fullscreenExited(screenID: screenID))
    }

    func windowWillClose(_ notification: Notification) {
        guard !tearingDown else { return }
        userClosed()
    }
}

/// Moves windows to the main actor from a render thread's exit handler.
/// Synchronization: the array is only read on the main actor (inside a `@MainActor` task).
private final class WindowBox: @unchecked Sendable {
    let windows: [OutputWindow]
    init(_ windows: [OutputWindow]) { self.windows = windows }
}
