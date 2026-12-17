import SwiftUI
import AppKit

// The LIMITLEZZ brand pieces: the ZZ mark, the outlined wordmark, the stripe motif and the grid stage.
// The mark and wordmark are LIMITLEZZ trademarks; they are not covered by the MIT licence (see README).

enum Brand {
    static let tagline = "Club visuals locked to the beat."

    static let links: [(platform: String, handle: String, url: URL)] = [
        ("TWITCH", "/its_limitlezz", URL(string: "https://www.twitch.tv/its_limitlezz")!),
        ("KICK", "/itslimitlezz", URL(string: "https://kick.com/itslimitlezz")!),
        ("IG", "@its_limitlezz", URL(string: "https://www.instagram.com/its_limitlezz")!),
        ("YT", "@Its_limitlezz", URL(string: "https://www.youtube.com/@Its_limitlezz")!),
    ]

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}

// MARK: - Mark

/// Two square-cut Z's on the mark's 240-unit grid.
private struct ZZShape: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 197
        let z: [(CGFloat, CGFloat)] = [(66, 85), (114, 85), (114, 99), (80, 141), (114, 141), (114, 155), (66, 155), (66, 141), (100, 99), (66, 99)]
        var p = Path()
        for dx in [CGFloat(0), 60] {
            p.addLines(z.map { CGPoint(x: rect.midX + ($0.0 + dx - 120) * k, y: rect.midY + ($0.1 - 120) * k) })
            p.closeSubpath()
        }
        return p
    }
}

/// The ZZ mark. The ring is the default; under 40 pt the solid disc takes over.
struct BrandMark: View {
    let size: CGFloat

    var body: some View {
        let disc = size < 40
        ZStack {
            if disc {
                Circle().fill(Theme.accent)
            } else {
                Circle().strokeBorder(Theme.accent, lineWidth: size * 9 / 197)
            }
            ZZShape().fill(disc ? Theme.onAccent : Theme.accent)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Wordmark

/// LIMITLEZZ, outlined from Chakra Petch Bold: LIMIT in ink, LEZZ in cyan.
struct BrandWordmark: View {
    let height: CGFloat

    private static let box = CGSize(width: 640.3, height: 96)
    private static let limit = path("M0 0H18.7V80.2H66.7V96H0ZM76.3 0H94.9V96H76.3ZM112 0H129.3L157.9 62H158.1L186.8 0H204.1V96H186.1V37.6H185.8L163.7 82.6H152.2L130.3 37.6H130V96H112ZM221.2 0H239.9V96H221.2ZM278.8 15.8H250.1V0H326.1V15.8H297.5V96H278.8Z")
    private static let lezz = path("M335.7 0H354.4V80.2H402.4V96H335.7ZM411.3 0H480.7V15.8H429.9V40H476.7V55.5H429.9V80.2H480.7V96H411.3ZM488.9 81.2 538.1 15.9V15.6H490.3V0H560.5V14.8L511.3 80.1V80.4H560.5V96H488.9ZM568.7 81.2 618 15.9V15.6H570.1V0H640.3V14.8L591.1 80.1V80.4H640.3V96H568.7Z")

    var body: some View {
        let t = CGAffineTransform(scaleX: height / Self.box.height, y: height / Self.box.height)
        ZStack(alignment: .topLeading) {
            Self.limit.applying(t).fill(Theme.text)
            Self.lezz.applying(t).fill(Theme.accent)
        }
        .frame(width: Self.box.width * height / Self.box.height, height: height, alignment: .topLeading)
    }

    /// Parses the absolute M / L / H / V / Z subset the outlines use.
    private static func path(_ d: String) -> Path {
        var p = Path()
        var at = CGPoint.zero
        var mode: Character = "M"
        var pendingX: CGFloat?
        func number(_ s: Substring) {
            guard let n = Double(s) else { return }
            let v = CGFloat(n)
            switch mode {
            case "H": at.x = v; p.addLine(to: at)
            case "V": at.y = v; p.addLine(to: at)
            default:
                guard let x = pendingX else { pendingX = v; return }
                pendingX = nil
                at = CGPoint(x: x, y: v)
                if mode == "M" { p.move(to: at); mode = "L" } else { p.addLine(to: at) }
            }
        }
        var i = d.startIndex
        while i < d.endIndex {
            let c = d[i]
            if c.isLetter {
                mode = c
                if c == "Z" { p.closeSubpath() }
                i = d.index(after: i)
            } else if c == " " {
                i = d.index(after: i)
            } else {
                let end = d[i...].firstIndex { $0 == " " || $0.isLetter } ?? d.endIndex
                number(d[i..<end])
                i = end
            }
        }
        return p
    }
}

/// Mark + wordmark.
struct BrandLockup: View {
    let markSize: CGFloat

    var body: some View {
        HStack(spacing: markSize * 0.34) {
            BrandMark(size: markSize)
            BrandWordmark(height: markSize * 0.5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("LIMITLEZZ")
    }
}

// MARK: - Motifs

/// The stripe motif: wide cyan, thin ink, wide magenta, leaning 20°. Once per view, bleeding off the right edge.
struct StripeBand: View {
    /// Width of the cyan and magenta bars.
    let bar: CGFloat

    var body: some View {
        Canvas { ctx, size in
            let lean = size.height * tan(20 * .pi / 180)
            var x: CGFloat = 0
            for (w, color) in [(bar, Theme.accent), (bar / 6, Theme.text), (bar, Theme.hot)] {
                var p = Path()
                p.addLines([CGPoint(x: x, y: size.height), CGPoint(x: x + w, y: size.height),
                            CGPoint(x: x + w + lean, y: 0), CGPoint(x: x + lean, y: 0)])
                p.closeSubpath()
                ctx.fill(p, with: .color(color))
                x += w + bar * 0.23
            }
        }
        .accessibilityHidden(true)
    }
}

/// Near-black ground with the faint 48 pt grid.
struct GridStage: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            for x in stride(from: CGFloat(48), to: size.width, by: 48) { p.addRect(CGRect(x: x, y: 0, width: 1, height: size.height)) }
            for y in stride(from: CGFloat(48), to: size.height, by: 48) { p.addRect(CGRect(x: 0, y: y, width: size.width, height: 1)) }
            ctx.fill(p, with: .color(Theme.gridLine))
        }
        .background(Theme.background)
        .accessibilityHidden(true)
    }
}

// MARK: - Title bar

extension Brand {
    @MainActor private static var titleObservation: NSKeyValueObservation?
    private static let accessoryID = NSUserInterfaceItemIdentifier("limitlezz.titlebar")

    /// Near-black title bar with the lockup and show name on the left and the stripe off the right edge.
    @MainActor
    static func dressWindow(_ window: NSWindow?, model: AppModel) {
        guard let window, !window.titlebarAccessoryViewControllers.contains(where: { $0.identifier == accessoryID }) else { return }
        // SwiftUI finishes configuring the window after the view lands in it, so style it on the next turn. It also
        // shows the title again whenever its content changes shape; the lockup replaces it, so keep it hidden.
        DispatchQueue.main.async {
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = NSColor(Theme.background)
        }
        titleObservation = window.observe(\.titleVisibility) { window, _ in
            MainActor.assumeIsolated {
                if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            }
        }
        add(TitleBarLockup(model: model).frame(width: 560, alignment: .leading), width: 560, side: .left, to: window)
        add(StripeBand(bar: 20), width: 62, side: .right, to: window)
    }

    @MainActor
    private static func add(_ view: some View, width: CGFloat, side: NSLayoutConstraint.Attribute, to window: NSWindow) {
        let host = TitleBarHost(rootView: AnyView(view.frame(maxHeight: .infinity)))
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: width, height: 28)
        let vc = NSTitlebarAccessoryViewController()
        vc.identifier = accessoryID
        vc.view = host
        vc.layoutAttribute = side
        window.addTitlebarAccessoryViewController(vc)
    }
}

/// Lets clicks through, so the title bar still drags and zooms the window.
private final class TitleBarHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var mouseDownCanMoveWindow: Bool { true }
}

private struct TitleBarLockup: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                BrandMark(size: 20)
                BrandWordmark(height: 10)
            }
            Rectangle().fill(Theme.strokeStrong).frame(width: 1, height: 14)
            (Text("PULSEDECK").foregroundStyle(Theme.accent)
                + Text(" // ").foregroundStyle(Theme.textFaint)
                + Text(model.showTitle.uppercased()).foregroundStyle(Theme.textDim))
                .font(Theme.mono(10))
                .tracking(1.6)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.leading, 8)
    }
}

// MARK: - About

struct AboutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                BrandLockup(markSize: 44)
                Text("PULSEDECK · V\(Brand.version)")
                    .font(Theme.mono(10)).tracking(1.8)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).frame(height: 24)
                    .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
            }
            Spacer(minLength: 20)
            Text("00 // CLUB VISUALS").font(Theme.mono(10)).tracking(2.4).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: -8) {
                Text("YOUR MUSIC.")
                Text("EVERY SCREEN.")
                Text("LOCKED IN.").foregroundStyle(Theme.accent)
            }
            .font(Theme.display(44))
            .foregroundStyle(Theme.text)
            .padding(.top, 4)
            Spacer(minLength: 20)
            Rectangle().fill(Theme.stroke).frame(width: 520, height: 1).padding(.bottom, 12)
            HStack(spacing: 8) {
                ForEach(Array(Brand.links.enumerated()), id: \.offset) { i, link in
                    if i > 0 { Text("·").foregroundStyle(Theme.textDim) }
                    Link(destination: link.url) {
                        Text(link.platform + " ").foregroundStyle(Theme.accent) + Text(link.handle).foregroundStyle(Theme.text)
                    }
                    .buttonStyle(.plain)
                    .pointerStyleLink()
                }
            }
            .font(Theme.mono(10))
        }
        .padding(32)
        .frame(width: 700, height: 400, alignment: .topLeading)
        .background(alignment: .trailing) { StripeBand(bar: 36).frame(width: 114) }
        .background(GridStage())
        .preferredColorScheme(.dark)
    }

    @MainActor private static var window: NSWindow?

    @MainActor
    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 400),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "About PulseDeck"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(Theme.background)
            let host = NSHostingView(rootView: AboutView())
            host.safeAreaRegions = []
            w.contentView = host
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

private extension View {
    func pointerStyleLink() -> some View {
        onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }
    }
}
