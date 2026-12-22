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
    /// Plain sRGB, so colours can be blended.
    private static func rgb(_ c: Color) -> NSColor { NSColor(c).usingColorSpace(.sRGB) ?? NSColor(c) }

    static let well = rgb(Theme.well)
    static let control = rgb(Theme.control)
    static let hotText = rgb(Theme.hotText)
    static let hot = rgb(Theme.hot)
    static let accent = rgb(Theme.accent)
    static let playing = rgb(Theme.playing)
    static let soft = rgb(Theme.soft)
    static let onAccent = rgb(Theme.onAccent)
    static let dim = rgb(Theme.textDim)
    static let text = rgb(Theme.text)
    static let green = rgb(Theme.green)
    static let amber = rgb(Theme.amber)
    static let red = rgb(Theme.red)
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

extension CGContext {
    /// A solid block. Small blocks get a proportionally smaller corner.
    func fillBlock(_ r: CGRect, _ color: NSColor, radius: CGFloat = Theme.smallCorner) {
        guard r.width > 0, r.height > 0 else { return }
        let c = min(radius, r.width / 2, r.height / 2)
        setFillColor(color.cgColor)
        addPath(CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil))
        fillPath()
    }
}

// MARK: - Spectrum

final class SpectrumNSView: DisplayLinkedView {
    private let labelFont = Theme.nsFont(.medium, 10)
    /// Bass in magenta, the rest in cyan, like the icon.
    private let barColors: [NSColor] = (0..<64).map { $0 < 10 ? MeterColors.hot : MeterColors.accent }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let w = bounds.width, h = bounds.height
        // Whole words under the band meters when there is room for them.
        let wide = w >= 200
        let bandW: CGFloat = wide ? 24 : 12, bandGap: CGFloat = wide ? 6 : 4
        let side = 4 * bandW + 3 * bandGap
        let specW = max(w - side - 10, 10)
        // 64 bands when there is room; narrower meters merge neighbours (peak) instead of overflowing.
        let gap: CGFloat = 1.5
        let n = [64, 32, 16].first { (specW + gap) / CGFloat($0) >= gap + 1.5 } ?? 8
        let merge = 64 / n
        let bw = max((specW - gap * CGFloat(n - 1)) / CGFloat(n), 1)
        for i in 0..<n {
            let peak = (i * merge..<(i + 1) * merge).map { f.spectrum[$0] }.max() ?? 0
            let v = CGFloat(min(max(peak, 0), 1))
            let bh = max(1.5, v * (h - 4))
            ctx.setFillColor(barColors[i * merge].cgColor)
            ctx.fill(CGRect(x: CGFloat(i) * (bw + gap), y: h - bh, width: bw, height: bh))
        }
        // Onset level
        let onsetY = h - min(CGFloat(f.onset) / 3, 1) * (h - 4)
        ctx.setFillColor(MeterColors.dim.withAlphaComponent(0.5).cgColor)
        ctx.fill(CGRect(x: 0, y: onsetY.rounded(), width: specW, height: 1))
        // Band meters, then the kick: a magenta block that lights on every hit.
        let bands: [(String, String, Float, NSColor)] = [
            ("Bass", "B", f.bass, MeterColors.hot), ("Mid", "M", f.mid, MeterColors.soft), ("High", "H", f.high, MeterColors.accent),
        ]
        func column(_ i: Int) -> CGRect {
            CGRect(x: w - side + CGFloat(i) * (bandW + bandGap), y: 0, width: bandW, height: h - 15)
        }
        func label(_ i: Int, _ word: String, _ letter: String) {
            drawText(wide ? word : letter, at: CGPoint(x: column(i).midX, y: h - 5), font: labelFont, color: MeterColors.dim, centered: true)
        }
        for (i, b) in bands.enumerated() {
            let full = column(i)
            ctx.fillBlock(full, MeterColors.control, radius: 3)
            let vh = CGFloat(min(max(b.2, 0), 1)) * full.height
            ctx.fillBlock(CGRect(x: full.minX, y: full.maxY - vh, width: bandW, height: vh), b.3, radius: 3)
            label(i, b.0, b.1)
        }
        let k = CGFloat(min(max(f.kick, 0), 1))
        ctx.fillBlock(column(3), MeterColors.control.blended(withFraction: k, of: MeterColors.hot) ?? MeterColors.hot, radius: 3)
        label(3, "Kick", "K")
    }
}

// MARK: - Beat lights

final class BeatLightsNSView: DisplayLinkedView {
    private let numFont = Theme.nsFont(.semibold, 17)
    private let smallFont = Theme.nsFont(.medium, 11)
    private let barFont = Theme.nsFont(.semibold, 12)
    private var lastKey = ""

    override func shouldRedraw() -> Bool {
        let f = frame0
        let now = HostClock.now()
        let dropAge = f.lastDropTime > 0 ? now - f.lastDropTime : 99
        let key = "\(f.hasTempo)\(f.clock.beatInBar(at: now))|\(f.sectionRaw)|\(Int(f.buildup * 50))|\(dropAge < 3 ? Int(dropAge * 20) : -1)|\(f.hasSignal)\(Self.isQuiet(f, now))"
        defer { lastKey = key }
        return key != lastKey
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let now = HostClock.now()
        let beatInBar = f.clock.beatInBar(at: now)
        let gap: CGFloat = 5
        let lw = (bounds.width - gap * 3) / 4
        let lh: CGFloat = 44
        // The beat that is playing is a whole block: magenta on the one, cyan on the rest.
        for i in 0..<4 {
            let r = CGRect(x: CGFloat(i) * (lw + gap), y: 2, width: lw, height: lh)
            let on = i == beatInBar && f.hasTempo
            ctx.fillBlock(r, on ? (i == 0 ? MeterColors.hot : MeterColors.accent) : MeterColors.control)
            drawText("\(i + 1)", at: CGPoint(x: r.midX, y: r.midY), font: numFont,
                     color: on ? MeterColors.onAccent : (i == 0 ? MeterColors.hotText : MeterColors.dim), centered: true)
        }
        drawText("Bar", at: CGPoint(x: 0, y: lh + 9), font: smallFont, color: MeterColors.dim)
        let bar = f.clock.bar(at: now)
        drawText(f.hasTempo ? "\(Int(bar.rounded(.down)) + 1).\(beatInBar + 1)" : "–",
                 at: CGPoint(x: 23, y: lh + 8), font: barFont, color: MeterColors.text)
        drawSection(ctx: ctx, frame: f, now: now,
                    rect: CGRect(x: bounds.width - 84, y: lh + 7, width: 84, height: 19))
    }

    private let sectionFont = Theme.nsFont(.semibold, 11)

    /// Same rule as `Dynamics.evaluate`: quiet for longer than `Dynamics.quietHold`.
    static func isQuiet(_ f: AudioFrame, _ now: Double) -> Bool {
        f.hasSignal && (f.loudTime <= 0 || now - f.loudTime > Dynamics.quietHold)
    }

    /// Groove / Breakdown / Build-up (fills as it rises) / Drop (pulses on the beat, then stays solid);
    /// No audio when the music has stopped, Quiet in a gap.
    private func drawSection(ctx: CGContext, frame f: AudioFrame, now: Double, rect: CGRect) {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        if !f.hasSignal || Self.isQuiet(f, now) {
            ctx.fillBlock(rect, MeterColors.control)
            drawText(f.hasSignal ? "Quiet" : "No audio", at: centre, font: sectionFont, color: MeterColors.dim, centered: true)
            return
        }
        let dropAge = f.lastDropTime > 0 ? now - f.lastDropTime : .infinity
        let recentDrop = dropAge >= 0 && dropAge < 2.5
        switch recentDrop ? .drop : f.section {
        case .normal:
            ctx.fillBlock(rect, MeterColors.accent)
            drawText("Groove", at: centre, font: sectionFont, color: MeterColors.onAccent, centered: true)
        case .breakdown:
            ctx.fillBlock(rect, MeterColors.soft)
            drawText("Breakdown", at: centre, font: sectionFont, color: MeterColors.onAccent, centered: true)
        case .buildup:
            // Magenta fills the block towards the drop; the word turns dark where it is covered.
            let edge = rect.minX + rect.width * CGFloat(min(max(f.buildup, 0), 1))
            for (part, block, ink) in [
                (CGRect(x: rect.minX, y: rect.minY, width: edge - rect.minX, height: rect.height), MeterColors.hot, MeterColors.onAccent),
                (CGRect(x: edge, y: rect.minY, width: rect.maxX - edge, height: rect.height), MeterColors.control, MeterColors.text),
            ] {
                ctx.saveGState()
                ctx.clip(to: part)
                ctx.fillBlock(rect, block)
                drawText("Build-up", at: centre, font: sectionFont, color: ink, centered: true)
                ctx.restoreGState()
            }
        case .drop:
            let lift = recentDrop ? 0.3 + 0.3 * cos(dropAge * .pi * 2 * f.clock.bpm / 60) : 0
            ctx.fillBlock(rect, MeterColors.hot.blended(withFraction: CGFloat(lift), of: .white) ?? MeterColors.hot)
            drawText("Drop", at: centre, font: sectionFont, color: MeterColors.onAccent, centered: true)
        }
    }
}

// MARK: - BPM readout

final class TempoReadoutNSView: DisplayLinkedView {
    var bpmRange: (Double, Double) = (80, 160) { didSet { lastKey = "" } }
    override var maxFPS: Float { 30 }
    private var lastKey = ""
    private let bpmFont = Theme.nsFont(.semibold, 42)
    private let labelFont = Theme.nsFont(.medium, 12)
    private let captionFont = Theme.nsFont(.medium, 11)
    private let lockImage = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked")

    private func bpmText(_ f: AudioFrame) -> String { f.hasTempo ? String(format: "%.1f", f.bpm) : "–" }

    override func shouldRedraw() -> Bool {
        let f = frame0
        let key = "\(bpmText(f))|\(Int(f.confidence * 100))|\(f.locked)|\(f.hasSignal)"
        defer { lastKey = key }
        return key != lastKey
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let text = bpmText(f)
        // The running tempo is a whole magenta block; gray means nothing is being heard.
        let live = f.hasTempo && f.hasSignal
        let ink = live ? MeterColors.onAccent : MeterColors.text
        ctx.fillBlock(CGRect(x: 0, y: 0, width: bounds.width, height: 50), live ? MeterColors.hot : MeterColors.control)
        // Hanken's figures all have the same width, so the readout doesn't jitter.
        let figure = NSAttributedString(string: text, attributes: [.font: bpmFont, .foregroundColor: ink, .kern: -1])
        let size = figure.size()
        figure.draw(at: CGPoint(x: 9, y: 25 - size.height / 2))
        let x = 9 + size.width + 3
        drawText("BPM", at: CGPoint(x: x, y: 26), font: labelFont, color: ink)
        if f.locked, let lockImage {
            let tinted = NSImage(size: NSSize(width: 10, height: 12), flipped: false) { r in
                lockImage.draw(in: r)
                ink.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: x + 1, y: 11, width: 10, height: 12))
        }
        // Confidence
        let y: CGFloat = 55
        let c = CGFloat(min(max(f.confidence, 0), 1))
        ctx.fillBlock(CGRect(x: 0, y: y, width: bounds.width, height: 5), MeterColors.control)
        let cc = f.confidence > 0.6 ? MeterColors.green : (f.confidence > 0.3 ? MeterColors.amber : MeterColors.red)
        if c > 0 { ctx.fillBlock(CGRect(x: 0, y: y, width: max(6, bounds.width * c), height: 5), cc) }
        drawText(f.locked ? "Tempo locked" : "\(Int((f.confidence * 100).rounded()))% sure", at: CGPoint(x: 0, y: y + 8), font: captionFont, color: MeterColors.dim)
        let range = "\(Int(bpmRange.0))–\(Int(bpmRange.1))"
        let rangeW = NSAttributedString(string: range, attributes: [.font: captionFont]).size().width
        drawText(range, at: CGPoint(x: bounds.width - rangeW, y: y + 8), font: captionFont, color: MeterColors.dim)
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
        // A solid frame that thickens on the beat. No glow or tint over the picture.
        let a = CGFloat(exp(-frame0.clock.beatPhase(at: HostClock.now()) * 4.0))
        let lw = 2.5 + 2 * a
        let r = bounds.insetBy(dx: lw / 2, dy: lw / 2)
        let c = Theme.smallCorner - lw / 2
        ctx.setStrokeColor(MeterColors.playing.cgColor)
        ctx.setLineWidth(lw)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)); ctx.strokePath()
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
