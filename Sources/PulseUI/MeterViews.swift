import SwiftUI
import AppKit
import QuartzCore
import PulseCore

// High-rate meters are drawn by plain AppKit views driven by a display link.
// A SwiftUI TimelineView at display rate forces a layout pass over the whole
// window graph on every tick (~40 % of a core here); these views only redraw
// themselves, so the control surface stays near-idle while the meters move.

/// Base view: redraws on every display-link tick while it is in a window.
@MainActor
class DisplayLinkedView: NSView {
    var frames: AudioFrameBus?
    private var link: CADisplayLink?
    var maxFPS: Float { 60 }

    required override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // never steal clicks from SwiftUI

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: maxFPS, preferred: maxFPS)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step(_ link: CADisplayLink) {
        if shouldRedraw() { needsDisplay = true }
    }

    /// Override to skip redraws when nothing visible changed.
    func shouldRedraw() -> Bool { true }

    var frame0: AudioFrame { frames?.latest() ?? AudioFrame() }
}

@MainActor
enum MeterColors {
    static let well = NSColor(Theme.well)
    static let stroke = NSColor(Theme.strokeStrong)
    static let hot = NSColor(Theme.hot)
    static let accent = NSColor(Theme.accent)
    static let violet = NSColor(Theme.violet)
    static let faint = NSColor(Theme.textFaint)
    static let dim = NSColor(Theme.textDim)
    static let text = NSColor(Theme.text)
    static let green = NSColor(Theme.green)
    static let amber = NSColor(Theme.amber)
    static let red = NSColor(Theme.red)
}

private func drawText(_ s: String, at p: CGPoint, font: NSFont, color: NSColor, centered: Bool = false) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let str = NSAttributedString(string: s, attributes: attrs)
    var origin = p
    if centered {
        let size = str.size()
        origin = CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2)
    }
    str.draw(at: origin)
}

// MARK: - Spectrum

final class SpectrumNSView: DisplayLinkedView {
    private let labelFont = NSFont.systemFont(ofSize: 8, weight: .heavy)
    private lazy var barColors: [NSColor] = (0..<64).map { i in
        let hue = (0.55 + 0.4 * Double(i) / 64).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: hue, saturation: 0.75, brightness: 0.95, alpha: 0.85)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let w = bounds.width, h = bounds.height
        let side: CGFloat = 64
        let specW = max(w - side - 8, 10)
        let n = 64
        let gap: CGFloat = 1.5
        let bw = max((specW - gap * CGFloat(n - 1)) / CGFloat(n), 1)
        for i in 0..<n {
            let v = CGFloat(min(max(f.spectrum[i], 0), 1))
            let bh = max(1.5, v * (h - 4))
            ctx.setFillColor(barColors[i].cgColor)
            ctx.fill(CGRect(x: CGFloat(i) * (bw + gap), y: h - bh, width: bw, height: bh))
        }
        // Onset level (dashed)
        let onsetY = h - min(CGFloat(f.onset) / 3, 1) * (h - 4)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.strokeLineSegments(between: [CGPoint(x: 0, y: onsetY), CGPoint(x: specW, y: onsetY)])
        ctx.setLineDash(phase: 0, lengths: [])
        // Band meters
        let bands: [(String, Float, NSColor)] = [("B", f.bass, MeterColors.hot), ("M", f.mid, MeterColors.violet), ("H", f.high, MeterColors.accent)]
        let bx0 = specW + 8, bbw: CGFloat = 12
        for (i, b) in bands.enumerated() {
            let x = bx0 + CGFloat(i) * (bbw + 4)
            let full = CGRect(x: x, y: 0, width: bbw, height: h - 12)
            ctx.setFillColor(MeterColors.well.cgColor)
            ctx.addPath(CGPath(roundedRect: full, cornerWidth: 2, cornerHeight: 2, transform: nil)); ctx.fillPath()
            let vh = CGFloat(min(max(b.1, 0), 1)) * full.height
            if vh > 0.5 {
                ctx.setFillColor(b.2.cgColor)
                ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: full.maxY - vh, width: bbw, height: vh),
                                   cornerWidth: min(2, vh / 2), cornerHeight: min(2, vh / 2), transform: nil))
                ctx.fillPath()
            }
            drawText(b.0, at: CGPoint(x: x + bbw / 2, y: h - 5), font: labelFont, color: MeterColors.faint, centered: true)
        }
        // Kick lamp
        let k = CGFloat(min(max(f.kick, 0), 1))
        ctx.setFillColor(MeterColors.hot.withAlphaComponent(0.15 + 0.85 * k).cgColor)
        ctx.fillEllipse(in: CGRect(x: w - 12, y: (h - 12) / 2 - 6, width: 12, height: 12))
        drawText("K", at: CGPoint(x: w - 6, y: h - 5), font: labelFont, color: MeterColors.faint, centered: true)
    }
}

// MARK: - Beat lights

final class BeatLightsNSView: DisplayLinkedView {
    private let numFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .heavy)
    private let smallFont = NSFont.systemFont(ofSize: 9.5, weight: .heavy)
    private let barFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
    private var lastKey = ""

    override func shouldRedraw() -> Bool {
        let f = frame0
        let now = HostClock.now()
        let dropAge = f.lastDropTime > 0 ? now - f.lastDropTime : 99
        let key = "\(f.hasTempo)\(f.clock.beatInBar(at: now))\(Int(f.clock.beatPhase(at: now) * 40))|\(f.sectionRaw)|\(Int(f.buildup * 50))|\(dropAge < 3 ? Int(dropAge * 20) : -1)|\(f.hasSignal)\(Self.isQuiet(f, now))"
        defer { lastKey = key }
        return key != lastKey
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let now = HostClock.now()
        let beatInBar = f.clock.beatInBar(at: now)
        let glow = CGFloat(exp(-f.clock.beatPhase(at: now) * 3.5))
        let gap: CGFloat = 6
        let lw = (bounds.width - gap * 3) / 4
        let lh: CGFloat = 44
        for i in 0..<4 {
            let r = CGRect(x: CGFloat(i) * (lw + gap), y: 2, width: lw, height: lh)
            let on = i == beatInBar && f.hasTempo
            let color = i == 0 ? MeterColors.hot : MeterColors.accent
            let path = CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.saveGState()
            if on { ctx.setShadow(offset: .zero, blur: 12 * glow, color: color.withAlphaComponent(glow).cgColor) }
            ctx.setFillColor(on ? color.withAlphaComponent(0.35 + 0.65 * glow).cgColor : MeterColors.well.cgColor)
            ctx.addPath(path); ctx.fillPath()
            ctx.restoreGState()
            ctx.setStrokeColor(i == 0 ? MeterColors.hot.withAlphaComponent(0.6).cgColor : MeterColors.stroke.cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 5, cornerHeight: 5, transform: nil)); ctx.strokePath()
            drawText("\(i + 1)", at: CGPoint(x: r.midX, y: r.midY), font: numFont,
                     color: on ? .black : MeterColors.faint, centered: true)
        }
        drawText("BAR", at: CGPoint(x: 0, y: lh + 10), font: smallFont, color: MeterColors.faint)
        let bar = f.clock.bar(at: now)
        drawText(f.hasTempo ? "\(Int(bar.rounded(.down)) + 1).\(beatInBar + 1)" : "–",
                 at: CGPoint(x: 26, y: lh + 9), font: barFont, color: MeterColors.dim)
        drawSectionPill(ctx: ctx, frame: f, now: now,
                        rect: CGRect(x: bounds.width - 92, y: lh + 7, width: 92, height: 17))
    }

    private let pillFont = NSFont.systemFont(ofSize: 9, weight: .black)

    /// Same rule as `Dynamics.evaluate`: quiet for longer than `Dynamics.quietHold`.
    static func isQuiet(_ f: AudioFrame, _ now: Double) -> Bool {
        f.hasSignal && (f.loudTime <= 0 || now - f.loudTime > Dynamics.quietHold)
    }

    /// GROOVE / BREAKDOWN / BUILD-UP (with progress) / DROP! (flashes after the drop),
    /// NO AUDIO when the music has stopped, QUIET in a gap.
    private func drawSectionPill(ctx: CGContext, frame f: AudioFrame, now: Double, rect: CGRect) {
        if !f.hasSignal || Self.isQuiet(f, now) {
            let label = f.hasSignal ? "QUIET" : "NO AUDIO"
            let color = MeterColors.faint
            let path = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: rect.height / 2 - 0.5,
                              cornerHeight: rect.height / 2 - 0.5, transform: nil)
            ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(1)
            ctx.addPath(path); ctx.strokePath()
            drawText(label, at: CGPoint(x: rect.midX, y: rect.midY), font: pillFont, color: color, centered: true)
            return
        }
        let dropAge = f.lastDropTime > 0 ? now - f.lastDropTime : .infinity
        let recentDrop = dropAge >= 0 && dropAge < 2.5
        let section: SongSection = recentDrop ? .drop : f.section
        let (label, color): (String, NSColor) = switch section {
        case .normal: ("GROOVE", MeterColors.green)
        case .breakdown: ("BREAKDOWN", MeterColors.violet)
        case .buildup: ("BUILD-UP", MeterColors.amber)
        case .drop: ("DROP!", MeterColors.hot)
        }
        let path = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.setFillColor(color.withAlphaComponent(0.16).cgColor)
        ctx.fill(rect)
        var textColor = color
        switch section {
        case .buildup:
            let p = CGFloat(min(max(f.buildup, 0), 1))
            ctx.setFillColor(color.withAlphaComponent(0.55).cgColor)
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width * p, height: rect.height))
            textColor = .white
        case .drop:
            // Bright flash that blinks on the beat for ~2.5 s after the drop, then stays solid.
            let blink = recentDrop ? (0.55 + 0.45 * cos(dropAge * .pi * 2 * f.clock.bpm / 60)) : 0.8
            ctx.setFillColor(color.withAlphaComponent(CGFloat(blink)).cgColor)
            ctx.fill(rect)
            textColor = .white
        default:
            break
        }
        ctx.restoreGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.8).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: rect.height / 2 - 0.5,
                           cornerHeight: rect.height / 2 - 0.5, transform: nil))
        ctx.strokePath()
        drawText(label, at: CGPoint(x: rect.midX, y: rect.midY), font: pillFont, color: textColor, centered: true)
    }
}

// MARK: - BPM readout

final class TempoReadoutNSView: DisplayLinkedView {
    var bpmRange: (Double, Double) = (80, 160) { didSet { lastKey = "" } }
    override var maxFPS: Float { 30 }
    private var lastKey = ""
    private let bpmFont: NSFont = {
        let base = NSFont.monospacedDigitSystemFont(ofSize: 40, weight: .bold)
        if let d = base.fontDescriptor.withDesign(.rounded) { return NSFont(descriptor: d, size: 40) ?? base }
        return base
    }()
    private let labelFont = NSFont.systemFont(ofSize: 10, weight: .heavy)
    private let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private let captionFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    private let lockImage = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked")

    private func bpmText(_ f: AudioFrame) -> String { f.hasTempo ? String(format: "%.1f", f.bpm) : "---.-" }

    override func shouldRedraw() -> Bool {
        let f = frame0
        let key = "\(bpmText(f))|\(Int(f.confidence * 100))|\(f.locked)"
        defer { lastKey = key }
        return key != lastKey
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let text = bpmText(f)
        let str = NSAttributedString(string: text, attributes: [.font: bpmFont, .foregroundColor: f.hasTempo ? MeterColors.text : MeterColors.faint])
        let size = str.size()
        str.draw(at: CGPoint(x: 0, y: 0))
        drawText("BPM", at: CGPoint(x: size.width + 4, y: 26), font: labelFont, color: MeterColors.dim)
        if f.locked, let lockImage {
            let tinted = NSImage(size: NSSize(width: 10, height: 11), flipped: false) { r in
                lockImage.draw(in: r)
                MeterColors.amber.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: size.width + 6, y: 12, width: 10, height: 11))
        }
        // Confidence bar
        let y: CGFloat = 52
        let barW = bounds.width - 40
        let c = CGFloat(min(max(f.confidence, 0), 1))
        ctx.setFillColor(MeterColors.well.cgColor)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: y, width: barW, height: 5), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.fillPath()
        let cc = f.confidence > 0.6 ? MeterColors.green : (f.confidence > 0.3 ? MeterColors.amber : MeterColors.red)
        if c > 0 {
            ctx.setFillColor(cc.cgColor)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: y, width: max(5, barW * c), height: 5), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            ctx.fillPath()
        }
        drawText("\(Int((f.confidence * 100).rounded()))%", at: CGPoint(x: barW + 6, y: y - 4), font: pctFont, color: MeterColors.dim)
        drawText("confidence · \(Int(bpmRange.0))–\(Int(bpmRange.1))", at: CGPoint(x: 0, y: y + 10), font: captionFont, color: MeterColors.faint)
    }
}

// MARK: - Playing-cell pulse

final class PulseBorderNSView: DisplayLinkedView {
    private var lastKey = -1
    override func shouldRedraw() -> Bool {
        let k = Int(frame0.clock.beatPhase(at: HostClock.now()) * 30)
        defer { lastKey = k }
        return k != lastKey
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let a = CGFloat(exp(-frame0.clock.beatPhase(at: HostClock.now()) * 4.0))
        let lw = 1 + 3 * a
        let r = bounds.insetBy(dx: lw / 2, dy: lw / 2)
        let path = CGPath(roundedRect: r, cornerWidth: Theme.corner, cornerHeight: Theme.corner, transform: nil)
        ctx.setFillColor(MeterColors.accent.withAlphaComponent(0.10 * a).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(MeterColors.accent.withAlphaComponent(0.25 + 0.75 * a).cgColor)
        ctx.setLineWidth(lw)
        ctx.addPath(path); ctx.strokePath()
    }
}

// MARK: - SwiftUI wrappers

struct MeterView<V: DisplayLinkedView>: NSViewRepresentable {
    let frames: AudioFrameBus
    var configure: ((V) -> Void)? = nil

    func makeNSView(context: Context) -> V {
        let v = V(frame: .zero)
        v.frames = frames
        configure?(v)
        return v
    }

    func updateNSView(_ nsView: V, context: Context) {
        nsView.frames = frames
        configure?(nsView)
    }
}
