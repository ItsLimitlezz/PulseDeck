import SwiftUI
import AppKit
import PulseCore

/// The output with its surfaces, points and masks, over the live picture. Cyan is what is selected, magenta the point
/// that moves.
struct MappingCanvas: View {
    let model: AppModel
    let screen: ScreenConfig
    let showPreview: Bool

    private enum Mode {
        case none
        case handle(MappingHandle, start: CGPoint)
        case mask(UUID, start: MappingSurface)
        case surface(UUID, start: MappingSurface)
    }

    private struct DragState {
        var mode: Mode
        var viewport: StageViewport
        /// Undo group: one drag is one step.
        var group: String
        var moved = false
    }

    private struct Guide: Hashable { var vertical: Bool; var value: Double }

    @State private var drag: DragState?
    @State private var guides: [Guide] = []

    private static let handleReach: CGFloat = 10, snapReach = 7.0

    private var surfaces: [MappingSurface] { screen.projection?.surfaces ?? [] }
    private var size: CGSize {
        let s = screen.contentPixelSize
        return CGSize(width: max(s.width, 1), height: max(s.height, 1))
    }

    private func viewport(_ area: CGSize) -> StageViewport {
        // Corners may lie outside the output; keep them in reach.
        let regions = surfaces.map { s -> StageRegion in
            let b = StageViewport.aabb(s.corners)
            return StageRegion(x: b.minX * size.width, y: b.minY * size.height, width: b.width * size.width, height: b.height * size.height)
        }
        return StageViewport(stageWidth: Int(size.width), stageHeight: Int(size.height), regions: regions, size: area)
    }

    private func toView(_ p: CGPoint, _ vp: StageViewport) -> CGPoint { vp.toView(CGPoint(x: p.x * size.width, y: p.y * size.height)) }
    private func toUnit(_ p: CGPoint, _ vp: StageViewport) -> CGPoint {
        let q = vp.toStage(p)
        return CGPoint(x: q.x / size.width, y: q.y / size.height)
    }

    var body: some View {
        GeometryReader { geo in
            let vp = drag?.viewport ?? viewport(geo.size)
            let rect = CGRect(x: vp.origin.x, y: vp.origin.y, width: size.width * vp.scale, height: size.height * vp.scale)
            ZStack(alignment: .topLeading) {
                Color.clear
                Rectangle().fill(Color.black)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                if showPreview {
                    PreviewHost(model: model)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                }
                Canvas { ctx, _ in draw(&ctx, vp: vp, rect: rect) }
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { g in dragChanged(g, viewport: vp) }
                    .onEnded { _ in drag = nil; guides = [] }
            )
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { g in addPoint(at: g.location, vp: vp) })
        }
        .accessibilityElement()
        .accessibilityLabel("Surfaces on \(screen.name)")
        .accessibilityHint("Tab selects a point, the arrow keys move it")
    }

    // MARK: Drawing

    private func path(_ points: [CGPoint], _ vp: StageViewport, closed: Bool = true) -> Path {
        var p = Path()
        p.addLines(points.map { toView($0, vp) })
        if closed { p.closeSubpath() }
        return p
    }

    private func draw(_ ctx: inout GraphicsContext, vp: StageViewport, rect: CGRect) {
        ctx.stroke(Path(rect), with: .color(Theme.strokeStrong), lineWidth: 1)
        ctx.draw(Text(verbatim: "\(screen.name), \(Int(size.width))×\(Int(size.height))").font(Theme.ui(11, .medium)).foregroundStyle(Theme.textBody),
                 at: CGPoint(x: rect.minX + 4, y: rect.minY - 10), anchor: .leading)

        let selected = model.mappingEditor?.surface
        for (i, s) in surfaces.enumerated() where s.id != selected {
            let outline = path(s.outline(), vp)
            ctx.stroke(outline, with: .color(s.enabled ? Theme.textBody : Theme.textDim), style: StrokeStyle(lineWidth: 1.5, dash: s.enabled ? [] : [5, 4]))
            name(&ctx, s, number: i + 1, fill: Theme.soft, vp: vp)
        }
        if let i = surfaces.firstIndex(where: { $0.id == selected }) { drawSelected(&ctx, surfaces[i], number: i + 1, vp: vp) }

        for g in guides {
            var p = Path()
            if g.vertical {
                let x = toView(CGPoint(x: g.value, y: 0), vp).x
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: 10_000))
            } else {
                let y = toView(CGPoint(x: 0, y: g.value), vp).y
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: 10_000, y: y))
            }
            ctx.stroke(p, with: .color(Theme.hot), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    private func name(_ ctx: inout GraphicsContext, _ s: MappingSurface, number: Int, fill: Color, vp: StageViewport) {
        guard let middle = SurfaceWarp(s)?.output(CGPoint(x: 0.5, y: 0.5)) else { return }
        let c = toView(middle, vp)
        let text = ctx.resolve(Text(verbatim: "\(number)  \(s.name)").font(Theme.ui(12, .semibold)).foregroundStyle(Theme.onAccent))
        let m = text.measure(in: CGSize(width: 10_000, height: 40))
        ctx.fill(Path(roundedRect: CGRect(x: c.x - m.width / 2 - 7, y: c.y - 11, width: m.width + 14, height: 22), cornerRadius: Theme.innerCorner), with: .color(fill))
        ctx.draw(text, at: c)
    }

    private func drawSelected(_ ctx: inout GraphicsContext, _ s: MappingSurface, number: Int, vp: StageViewport) {
        guard let warp = SurfaceWarp(s), let editor = model.mappingEditor else { return }
        /// A line on the surface's picture, bent like the picture.
        func line(_ from: CGPoint, _ to: CGPoint, pieces: Int) -> [CGPoint] {
            (0...pieces).compactMap { i in
                let t = CGFloat(i) / CGFloat(pieces)
                return warp.output(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            }
        }
        let pieces = s.mesh.isFlat ? 1 : 24
        for c in 1..<max(2, s.mesh.columns - 1) where s.mesh.columns > 2 {
            let x = CGFloat(c) / CGFloat(s.mesh.columns - 1)
            ctx.stroke(path(line(CGPoint(x: x, y: 0), CGPoint(x: x, y: 1), pieces: pieces), vp, closed: false), with: .color(Theme.accent.opacity(0.5)), lineWidth: 1)
        }
        for r in 1..<max(2, s.mesh.rows - 1) where s.mesh.rows > 2 {
            let y = CGFloat(r) / CGFloat(s.mesh.rows - 1)
            ctx.stroke(path(line(CGPoint(x: 0, y: y), CGPoint(x: 1, y: y), pieces: pieces), vp, closed: false), with: .color(Theme.accent.opacity(0.5)), lineWidth: 1)
        }
        ctx.stroke(path(s.outline(), vp), with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2.5, dash: s.enabled ? [] : [5, 4]))

        // Where the edge blends end.
        if screen.supportsEdgeBlend {
            let b = s.blend, dash = StrokeStyle(lineWidth: 1.5, dash: [3, 3])
            for (width, x) in [(b.left, b.left), (b.right, 1 - b.right)] where width > 0 {
                ctx.stroke(path(line(CGPoint(x: x, y: 0), CGPoint(x: x, y: 1), pieces: pieces), vp, closed: false), with: .color(Theme.text), style: dash)
            }
            for (width, y) in [(b.top, b.top), (b.bottom, 1 - b.bottom)] where width > 0 {
                ctx.stroke(path(line(CGPoint(x: 0, y: y), CGPoint(x: 1, y: y), pieces: pieces), vp, closed: false), with: .color(Theme.text), style: dash)
            }
        }
        for m in s.masks where m.points.count > 1 {
            let on = m.id == editor.mask
            ctx.stroke(path(maskOutline(m, line: line, bent: !s.mesh.isFlat), vp), with: .color(on ? Theme.accent : Theme.textBody),
                       style: StrokeStyle(lineWidth: on ? 2.5 : 1.5, dash: m.enabled ? [] : [5, 4]))
        }
        name(&ctx, s, number: number, fill: Theme.accent, vp: vp)

        for h in s.handles(mask: editor.mask) {
            guard let p = s.position(of: h).map({ toView($0, vp) }) else { continue }
            let active = h == editor.handle, r: CGFloat = active ? 7 : 5
            var isCorner = false
            if case .corner = h { isCorner = true }
            let box = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            let shape = isCorner ? Path(roundedRect: box, cornerRadius: 2) : Path(ellipseIn: box)
            ctx.fill(shape, with: .color(active ? Theme.hot : Theme.accent))
            ctx.stroke(shape, with: .color(Theme.onAccent), lineWidth: 1.5)
        }
    }

    private func maskOutline(_ m: MappingMask, line: (CGPoint, CGPoint, Int) -> [CGPoint], bent: Bool) -> [CGPoint] {
        m.points.indices.flatMap { i in line(m.points[i], m.points[(i + 1) % m.points.count], bent ? 8 : 1).dropLast() }
    }

    // MARK: Interaction

    private func hitTest(_ point: CGPoint, vp: StageViewport) -> Mode {
        let mask = model.mappingEditor?.mask
        if let s = model.mappingSurface {
            // The nearest point in reach, so close neighbours can both be caught.
            var near: (handle: MappingHandle, at: CGPoint, distance: CGFloat)?
            for h in s.handles(mask: mask) {
                guard let at = s.position(of: h) else { continue }
                let d = StageGeometry.dist(toView(at, vp), point)
                if d <= Self.handleReach, d < near?.distance ?? .infinity { near = (h, at, d) }
            }
            if let near {
                model.selectMapping(surface: s.id, mask: mask, handle: near.handle)
                return .handle(near.handle, start: near.at)
            }
            if let mask, let m = model.mappingMask {
                if let warp = SurfaceWarp(s), StageGeometry.contains(m.points.compactMap(warp.output), toUnit(point, vp)) {
                    model.selectMapping(surface: s.id, mask: mask)
                    return .mask(mask, start: s)
                }
                // On its edge from outside: maybe the first half of a double-click (see `addPoint`).
                if edgePoint(of: mask, on: s, near: point, vp: vp) != nil { return .none }
                // A click beside the mask only leaves it, so the surface under it isn't moved by accident.
                model.selectMapping(surface: s.id)
                return .none
            }
        }
        for s in surfaces.reversed() where StageGeometry.contains(s.outline(), toUnit(point, vp)) {
            model.selectMapping(surface: s.id)
            return .surface(s.id, start: s)
        }
        model.selectMapping(surface: model.mappingEditor?.surface)
        return .none
    }

    private func dragChanged(_ g: DragGesture.Value, viewport live: StageViewport) {
        if drag == nil { drag = DragState(mode: hitTest(g.startLocation, vp: live), viewport: live, group: "drag \(UUID())") }
        guard var d = drag else { return }
        // A click must not move anything.
        if !d.moved {
            guard StageGeometry.dist(g.startLocation, g.location) > 2 else { return }
            d.moved = true
            drag = d
        }
        let scale = Double(d.viewport.scale)
        let dx = Double(g.location.x - g.startLocation.x) / scale / Double(size.width), dy = Double(g.location.y - g.startLocation.y) / scale / Double(size.height)
        let reachX = Self.snapReach / scale / Double(size.width), reachY = Self.snapReach / scale / Double(size.height)
        let snaps = !NSEvent.modifierFlags.contains(.command)
        var lines: [Guide] = []

        switch d.mode {
        case .none:
            return
        case let .handle(h, start):
            var p = CGPoint(x: Double(start.x) + dx, y: Double(start.y) + dy)
            if snaps, case .corner(let i) = h, let m = screen.projection, let id = model.mappingEditor?.surface {
                let t = MappingSnap.targets(m, surface: id, corner: i)
                if let s = MappingSnap.best([Double(p.x)], t.xs, threshold: reachX) { p.x = s.target; lines.append(Guide(vertical: true, value: s.target)) }
                if let s = MappingSnap.best([Double(p.y)], t.ys, threshold: reachY) { p.y = s.target; lines.append(Guide(vertical: false, value: s.target)) }
            }
            model.editSurface(group: d.group) { $0.move(h, to: p) }
        case let .mask(id, start):
            var s = start
            s.translate(mask: id, dx: dx, dy: dy)
            guard let points = s.masks.first(where: { $0.id == id })?.points else { return }
            model.editMask(id, group: d.group) { $0.points = points }
        case let .surface(id, start):
            var x = dx, y = dy
            if snaps, let m = screen.projection {
                let t = MappingSnap.targets(m, surface: id, corner: nil), b = StageViewport.aabb(start.corners)
                if let s = MappingSnap.best([Double(b.minX) + x, Double(b.maxX) + x], t.xs, threshold: reachX) { x += s.delta; lines.append(Guide(vertical: true, value: s.target)) }
                if let s = MappingSnap.best([Double(b.minY) + y, Double(b.maxY) + y], t.ys, threshold: reachY) { y += s.delta; lines.append(Guide(vertical: false, value: s.target)) }
            }
            var s = start
            s.translate(mask: nil, dx: x, dy: y)
            model.editSurface(id, group: d.group) { $0.corners = s.corners }
        }
        if guides != lines { guides = lines }
    }

    /// `s` with one more point where the outline of `mask` passes `point`; nil when it doesn't.
    private func edgePoint(of mask: UUID, on s: MappingSurface, near point: CGPoint, vp: StageViewport) -> (surface: MappingSurface, handle: MappingHandle)? {
        var after = s
        guard let h = after.insertMaskPoint(mask: mask, near: toUnit(point, vp)), let p = after.position(of: h),
              StageGeometry.dist(toView(p, vp), point) <= 14 else { return nil }
        return (after, h)
    }

    /// Double-click near a mask's outline: a new point there.
    private func addPoint(at point: CGPoint, vp: StageViewport) {
        guard let s = model.mappingSurface, let mask = model.mappingEditor?.mask,
              let new = edgePoint(of: mask, on: s, near: point, vp: vp) else { return }
        // Not on top of a point that is already there.
        for h in s.handles(mask: mask) {
            if let p = s.position(of: h), StageGeometry.dist(toView(p, vp), point) <= Self.handleReach { return }
        }
        model.editSurface { $0 = new.surface }
        model.selectMapping(surface: s.id, mask: mask, handle: new.handle)
    }
}
