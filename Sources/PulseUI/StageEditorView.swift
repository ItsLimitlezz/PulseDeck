import SwiftUI
import AppKit
import PulseCore

/// Big Stage map editor: one shared canvas, every screen a (rotatable) patch of it.
/// Replaces the centre + right columns while `model.stageEditorOpen`.
struct StageEditorView: View {
    @Bindable var model: AppModel
    @State private var showPreview = true

    var body: some View {
        VStack(spacing: 10) {
            header
            HStack(alignment: .top, spacing: 10) {
                StageCanvas(model: model, showPreview: showPreview)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                            .fill(Theme.well)
                    )
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.stroke))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                ScrollView(.vertical) {
                    StageSidebar(model: model, showPreview: $showPreview)
                        .padding(.bottom, 8)
                }
                .frame(width: 340)
            }
        }
    }

    private var header: some View {
        let stage = model.show.stage
        return HStack(spacing: 10) {
            Image(systemName: "rectangle.3.group").font(Theme.ui(14, .bold)).foregroundStyle(Theme.accent)
            Text("STAGE MAP").font(Theme.display(16)).tracking(0.3).foregroundStyle(Theme.text)
            ChipToggle(title: stage.enabled ? "Stage ON" : "Stage OFF", isOn: model.binding(\.stage.enabled),
                       color: Theme.green, systemImage: "power")
            Text(verbatim: "\(stage.width)×\(stage.height) px · \(model.show.screens.filter { $0.stageRegion != nil }.count) of \(model.show.screens.count) screens mapped")
                .font(Theme.ui(11.5, .medium).monospacedDigit())
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {   // titles when there is room, icons with tooltips when not
                arrangeButtons.labelStyle(.titleAndIcon)
                arrangeButtons.labelStyle(.iconOnly)
            }
            Button { model.stageEditorOpen = false } label: { Label("Done", systemImage: "checkmark") }
                .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: true, minWidth: 80, height: 28))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.stroke))
    }

    private var arrangeButtons: some View {
        HStack(spacing: 10) {
            ForEach(AppModel.StageArrangeMode.allCases) { mode in
                Button { model.autoArrangeStage(mode) } label: { Label(mode.title, systemImage: icon(mode)) }
                    .buttonStyle(ChipButtonStyle(height: 28))
                    .help(help(mode))
            }
            Button { model.matchRealWorldSize() } label: { Label("Match real-world size", systemImage: "ruler") }
                .buttonStyle(ChipButtonStyle(height: 28))
                .help("Scale the screens by their physical size and gaps, keeping their current arrangement")
            Button { model.setIdentifyAll(!model.testPattern.isOn) } label: { Label("Identify", systemImage: "viewfinder") }
                .buttonStyle(ChipButtonStyle(isOn: model.testPattern.isOn, height: 28))
                .help("Show a test pattern with each screen's number and one continuous grid on the outputs (⇧⌘I)")
        }
    }

    private func icon(_ m: AppModel.StageArrangeMode) -> String {
        switch m {
        case .fitToScreens: "arrow.up.left.and.down.right.magnifyingglass"
        case .sideBySide: "rectangle.split.3x1"
        case .displayArrangement: "display.2"
        }
    }

    private func help(_ m: AppModel.StageArrangeMode) -> String {
        switch m {
        case .fitToScreens: "Keep the current layout, add unmapped screens on the right and size the stage to fit"
        case .sideBySide: "All enabled screens left to right at native size, bottom-aligned"
        case .displayArrangement: "Place screens like System Settings → Displays (uses each screen's target display)"
        }
    }
}

// MARK: - Palette

enum StagePalette {
    static let colors: [Color] = [Theme.accent, Theme.hot, Theme.amber, Theme.green, Theme.soft,
                                  Color(red: 0.35, green: 0.6, blue: 1), Color(red: 1, green: 0.45, blue: 0.2)]
    static func color(_ index: Int) -> Color { colors[((index % colors.count) + colors.count) % colors.count] }
}

// MARK: - Geometry helpers

/// Maps stage pixels ↔ view points.
struct StageViewport: Equatable {
    var scale: CGFloat
    var origin: CGPoint   // view position of stage (0, 0)

    init(stageWidth: Int, stageHeight: Int, regions: [StageRegion], size: CGSize, padding: CGFloat = 28) {
        var bounds = CGRect(x: 0, y: 0, width: max(stageWidth, 1), height: max(stageHeight, 1))
        for r in regions { bounds = bounds.union(Self.aabb(r.corners)) }
        let sx = (size.width - 2 * padding) / bounds.width
        let sy = (size.height - 2 * padding) / bounds.height
        scale = max(0.0001, min(sx, sy))
        origin = CGPoint(x: (size.width - bounds.width * scale) / 2 - bounds.minX * scale,
                         y: (size.height - bounds.height * scale) / 2 - bounds.minY * scale)
    }

    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }
    func toStage(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) }

    static func aabb(_ pts: [CGPoint]) -> CGRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .zero }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// Pure editing math used by the Stage canvas (public so it can be tested headlessly).
public enum StageEditMath {
    /// Normalizes degrees to −180...180.
    public static func normalize(_ a: Double) -> Double {
        var x = a.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }
        if x <= -180 { x += 360 }
        return x
    }

    /// Snaps an angle: to 15° steps when `fine` (⇧), otherwise to 0/±90/180 within 4°.
    public static func snapAngle(_ a: Double, fine: Bool) -> Double {
        if fine { return normalize((a / 15).rounded() * 15) }
        for c in [-180.0, -90, 0, 90, 180] where abs(a - c) <= 4 { return normalize(c) }
        return normalize(a)
    }

    /// Axis-aligned bounds of a (rotated) region.
    public static func bounds(_ r: StageRegion) -> CGRect { StageViewport.aabb(r.corners) }

    /// Snap targets: stage edges plus the bounds edges of `others`.
    public static func snapTargets(stage: StageSettings, others: [StageRegion]) -> (xs: [Double], ys: [Double]) {
        var xs: [Double] = [0, Double(stage.width)], ys: [Double] = [0, Double(stage.height)]
        for o in others {
            let b = bounds(o)
            xs += [b.minX, b.maxX]; ys += [b.minY, b.maxY]
        }
        return (xs, ys)
    }

    /// Moves `r` so its nearest bounds edge lands on a target within `threshold`
    /// (stage px), per axis. Returns the snapped region and the guide lines used.
    public static func snapMove(_ r: StageRegion, targets: (xs: [Double], ys: [Double]), threshold: Double)
        -> (region: StageRegion, snappedX: Double?, snappedY: Double?) {
        let b = bounds(r)
        var out = r
        func best(_ edges: [Double], _ ts: [Double]) -> (delta: Double, target: Double)? {
            var found: (delta: Double, target: Double)?
            for e in edges {
                for t in ts where abs(t - e) <= threshold && abs(t - e) < abs(found?.delta ?? .infinity) { found = (t - e, t) }
            }
            return found
        }
        let sx = best([b.minX, b.maxX], targets.xs)
        let sy = best([b.minY, b.maxY], targets.ys)
        if let sx { out.x += sx.delta }
        if let sy { out.y += sy.delta }
        return (out, sx?.target, sy?.target)
    }

    /// Corner resize in the region's own (rotated) frame: corner 0...3 = TL, TR, BR, BL
    /// follows `pointer`, the opposite corner stays fixed. With `lockAspect` the
    /// region keeps `aspect` (width / height).
    public static func resize(_ start: StageRegion, corner: Int, to pointer: CGPoint, lockAspect: Bool, aspect: Double,
                              minSize: Double = 16) -> StageRegion {
        let signs: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        let (sx, sy) = signs[((corner % 4) + 4) % 4]
        let fixed = start.corners[(corner + 2) % 4]
        let a = start.angle * .pi / 180
        let u = CGPoint(x: cos(a), y: sin(a)), v = CGPoint(x: -sin(a), y: cos(a))
        let d = CGPoint(x: pointer.x - fixed.x, y: pointer.y - fixed.y)
        var w = max(minSize, (d.x * u.x + d.y * u.y) * sx)
        var h = max(minSize, (d.x * v.x + d.y * v.y) * sy)
        if lockAspect, aspect > 0 {
            if w / aspect > h { h = w / aspect } else { w = h * aspect }
        }
        let cx = fixed.x + sx * w / 2 * u.x + sy * h / 2 * v.x
        let cy = fixed.y + sx * w / 2 * u.y + sy * h / 2 * v.y
        return StageRegion(x: cx - w / 2, y: cy - h / 2, width: w, height: h, angle: start.angle)
    }
}

enum StageGeometry {
    static func contains(_ pts: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = pts.count - 1
        for i in pts.indices {
            let a = pts[i], b = pts[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// Rotation handle position (view space): above the top edge, away from the centre.
    static func rotationHandle(viewCorners c: [CGPoint]) -> (handle: CGPoint, anchor: CGPoint) {
        let mid = CGPoint(x: (c[0].x + c[1].x) / 2, y: (c[0].y + c[1].y) / 2)
        let center = CGPoint(x: (c[0].x + c[2].x) / 2, y: (c[0].y + c[2].y) / 2)
        var d = CGPoint(x: mid.x - center.x, y: mid.y - center.y)
        let len = max(hypot(d.x, d.y), 0.001)
        d = CGPoint(x: d.x / len, y: d.y / len)
        return (CGPoint(x: mid.x + d.x * 26, y: mid.y + d.y * 26), mid)
    }
}

// MARK: - Canvas

private struct StageCanvas: View {
    let model: AppModel
    let showPreview: Bool

    enum Mode {
        case move(id: UUID, start: StageRegion, grab: CGPoint)
        case resize(id: UUID, corner: Int, start: StageRegion)
        case rotate(id: UUID, start: StageRegion)
        case none
    }

    struct DragState {
        var mode: Mode
        var viewport: StageViewport
    }

    struct Guide: Hashable { var vertical: Bool; var value: Double }

    @State private var drag: DragState?
    @State private var guides: [Guide] = []

    private var mapped: [(index: Int, screen: ScreenConfig, region: StageRegion)] {
        model.show.screens.enumerated().compactMap { i, s in s.stageRegion.map { (i, s, $0) } }
    }

    var body: some View {
        GeometryReader { geo in
            let stage = model.show.stage
            let items = mapped
            let vp = drag?.viewport ?? StageViewport(stageWidth: stage.width, stageHeight: stage.height,
                                                     regions: items.map(\.region), size: geo.size)
            let stageRect = CGRect(origin: vp.origin, size: CGSize(width: CGFloat(stage.width) * vp.scale,
                                                                   height: CGFloat(stage.height) * vp.scale))
            ZStack(alignment: .topLeading) {
                Color.clear
                Rectangle()
                    .fill(Color.black)
                    .frame(width: stageRect.width, height: stageRect.height)
                    .offset(x: stageRect.minX, y: stageRect.minY)
                if showPreview && stage.enabled {
                    PreviewHost(model: model)
                        .frame(width: stageRect.width, height: stageRect.height)
                        .offset(x: stageRect.minX, y: stageRect.minY)
                        .opacity(0.75)
                        .allowsHitTesting(false)
                }
                Canvas { ctx, _ in
                    draw(ctx: &ctx, vp: vp, stageRect: stageRect, items: items)
                }
                .allowsHitTesting(false)
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.3.group").font(Theme.ui(34, .light))
                        Text("No screens on the stage yet").font(Theme.ui(14, .semibold))
                        Text("Tick “On stage” for a screen, or use Side by side / Match macOS display arrangement.")
                            .font(Theme.ui(12))
                    }
                    .foregroundStyle(Theme.textDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { g in dragChanged(g, viewport: vp) }
                    .onEnded { _ in drag = nil; guides = [] }
            )
        }
    }

    // MARK: Drawing

    private func draw(ctx: inout GraphicsContext, vp: StageViewport, stageRect: CGRect, items: [(index: Int, screen: ScreenConfig, region: StageRegion)]) {
        let stage = model.show.stage
        // Grid every 1/8 of the stage + border
        var grid = Path()
        for i in 1..<8 {
            let x = stageRect.minX + stageRect.width * CGFloat(i) / 8
            let y = stageRect.minY + stageRect.height * CGFloat(i) / 8
            grid.move(to: CGPoint(x: x, y: stageRect.minY)); grid.addLine(to: CGPoint(x: x, y: stageRect.maxY))
            grid.move(to: CGPoint(x: stageRect.minX, y: y)); grid.addLine(to: CGPoint(x: stageRect.maxX, y: y))
        }
        ctx.stroke(grid, with: .color(.white.opacity(0.05)), lineWidth: 1)
        ctx.stroke(Path(stageRect), with: .color(stage.enabled ? Theme.accent.opacity(0.7) : Theme.textFaint),
                   style: StrokeStyle(lineWidth: 1.5, dash: stage.enabled ? [] : [6, 4]))
        ctx.draw(Text(verbatim: "STAGE \(stage.width)×\(stage.height)\(stage.enabled ? "" : " · OFF")")
                    .font(Theme.ui(10, .heavy)).foregroundStyle(Theme.textDim),
                 at: CGPoint(x: stageRect.minX + 4, y: stageRect.minY - 10), anchor: .leading)

        let selected = model.selectedStageScreenID
        let ordered = items.filter { $0.screen.id != selected } + items.filter { $0.screen.id == selected }
        for item in ordered {
            let color = StagePalette.color(item.index)
            let pts = item.region.corners.map { vp.toView($0) }
            var poly = Path()
            poly.addLines(pts); poly.closeSubpath()
            let isSel = item.screen.id == selected
            let on = item.screen.enabled
            ctx.fill(poly, with: .color(color.opacity(on ? (isSel ? 0.30 : 0.20) : 0.07)))
            ctx.stroke(poly, with: .color(color.opacity(on ? 1 : 0.5)),
                       style: StrokeStyle(lineWidth: isSel ? 2.5 : 1.5, dash: on ? [] : [5, 4]))
            // Top edge marker so orientation is visible when rotated.
            var top = Path(); top.move(to: pts[0]); top.addLine(to: pts[1])
            ctx.stroke(top, with: .color(color), lineWidth: isSel ? 4 : 3)

            let c = CGPoint(x: (pts[0].x + pts[2].x) / 2, y: (pts[0].y + pts[2].y) / 2)
            ctx.draw(Text(verbatim: "\(item.index + 1)  \(item.screen.name)").font(Theme.ui(13, .heavy)).foregroundStyle(.white),
                     at: CGPoint(x: c.x, y: c.y - 9))
            let r = item.region
            let px = item.screen.contentPixelSize
            var detail = "\(px.width)×\(px.height)"
            if abs(r.width - Double(px.width)) > 0.5 || abs(r.height - Double(px.height)) > 0.5 {
                detail += " → \(Int(r.width.rounded()))×\(Int(r.height.rounded()))"
            }
            if abs(r.angle) > 0.01 { detail += String(format: " · %.0f°", r.angle) }
            if !on { detail += " · off" }
            ctx.draw(Text(verbatim: detail).font(Theme.ui(10.5, .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8)),
                     at: CGPoint(x: c.x, y: c.y + 8))

            if isSel {
                let rh = StageGeometry.rotationHandle(viewCorners: pts)
                var stem = Path(); stem.move(to: rh.anchor); stem.addLine(to: rh.handle)
                ctx.stroke(stem, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                ctx.fill(Path(ellipseIn: CGRect(x: rh.handle.x - 6, y: rh.handle.y - 6, width: 12, height: 12)), with: .color(.white))
                ctx.stroke(Path(ellipseIn: CGRect(x: rh.handle.x - 6, y: rh.handle.y - 6, width: 12, height: 12)), with: .color(color), lineWidth: 2)
                for p in pts {
                    let hr = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                    ctx.fill(Path(roundedRect: hr, cornerRadius: Theme.smallCorner), with: .color(.white))
                    ctx.stroke(Path(roundedRect: hr, cornerRadius: Theme.smallCorner), with: .color(color), lineWidth: 2)
                }
            }
        }
        // Snap guides
        for g in guides {
            var p = Path()
            if g.vertical {
                let x = vp.toView(CGPoint(x: g.value, y: 0)).x
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: 10_000))
            } else {
                let y = vp.toView(CGPoint(x: 0, y: g.value)).y
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: 10_000, y: y))
            }
            ctx.stroke(p, with: .color(Theme.hot.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }

    // MARK: Interaction

    private func region(_ id: UUID) -> StageRegion? { model.show.screens.first { $0.id == id }?.stageRegion }

    private func dragChanged(_ g: DragGesture.Value, viewport live: StageViewport) {
        let shift = NSEvent.modifierFlags.contains(.shift)
        if drag == nil {
            drag = DragState(mode: hitTest(g.startLocation, vp: live), viewport: live)
        }
        guard let state = drag else { return }
        let vp = state.viewport
        let p = vp.toStage(g.location)
        let threshold = 8 / Double(vp.scale)
        switch state.mode {
        case .none:
            break
        case let .move(id, start, grab):
            var r = start
            r.x = start.x + (p.x - grab.x)
            r.y = start.y + (p.y - grab.y)
            let snapped = snapMove(r, excluding: id, threshold: threshold)
            guides = snapped.guides
            model.setStageRegion(screenID: id, snapped.region)
        case let .resize(id, corner, start):
            let r = resize(start, corner: corner, to: p, freeAspect: shift, screenID: id, threshold: threshold)
            model.setStageRegion(screenID: id, r)
        case let .rotate(id, start):
            let c = start.center
            let deg = atan2(p.y - c.y, p.x - c.x) * 180 / .pi + 90
            var r = start
            r.angle = StageEditMath.snapAngle(StageEditMath.normalize(deg), fine: shift)
            guides = []
            model.setStageRegion(screenID: id, r)
        }
    }

    private func hitTest(_ point: CGPoint, vp: StageViewport) -> Mode {
        // Handles of the selected region first.
        if let sel = model.selectedStageScreenID, let r = region(sel) {
            let pts = r.corners.map { vp.toView($0) }
            if StageGeometry.dist(StageGeometry.rotationHandle(viewCorners: pts).handle, point) <= 11 {
                return .rotate(id: sel, start: r)
            }
            if let i = pts.indices.first(where: { StageGeometry.dist(pts[$0], point) <= 9 }) {
                return .resize(id: sel, corner: i, start: r)
            }
        }
        // Topmost region under the pointer (selected one is drawn on top).
        let sel = model.selectedStageScreenID
        let items = mapped
        let ordered = items.filter { $0.screen.id != sel } + items.filter { $0.screen.id == sel }
        for item in ordered.reversed() where StageGeometry.contains(item.region.corners.map { vp.toView($0) }, point) {
            model.selectedStageScreenID = item.screen.id
            return .move(id: item.screen.id, start: item.region, grab: vp.toStage(point))
        }
        model.selectedStageScreenID = nil
        return .none
    }

    private func targets(excluding id: UUID) -> (xs: [Double], ys: [Double]) {
        StageEditMath.snapTargets(stage: model.show.stage, others: mapped.filter { $0.screen.id != id }.map(\.region))
    }

    private func snapMove(_ r: StageRegion, excluding id: UUID, threshold: Double) -> (region: StageRegion, guides: [Guide]) {
        let s = StageEditMath.snapMove(r, targets: targets(excluding: id), threshold: threshold)
        var gs: [Guide] = []
        if let x = s.snappedX { gs.append(Guide(vertical: true, value: x)) }
        if let y = s.snappedY { gs.append(Guide(vertical: false, value: y)) }
        return (s.region, gs)
    }

    /// Corner resize; the dragged corner snaps to edges when the region is unrotated.
    private func resize(_ start: StageRegion, corner: Int, to pointer: CGPoint, freeAspect: Bool, screenID: UUID, threshold: Double) -> StageRegion {
        var p = pointer
        var gs: [Guide] = []
        if abs(start.angle) < 0.01 {
            let t = targets(excluding: screenID)
            if let x = t.xs.min(by: { abs($0 - p.x) < abs($1 - p.x) }), abs(x - p.x) <= threshold { p.x = x; gs.append(Guide(vertical: true, value: x)) }
            if let y = t.ys.min(by: { abs($0 - p.y) < abs($1 - p.y) }), abs(y - p.y) <= threshold { p.y = y; gs.append(Guide(vertical: false, value: y)) }
        }
        guides = gs
        let screen = model.show.screens.first { $0.id == screenID }
        let aspect = screen.map { model.lockedAspect(of: $0, region: start) } ?? 16.0 / 9.0
        return StageEditMath.resize(start, corner: corner, to: p, lockAspect: !freeAspect, aspect: aspect)
    }
}

// MARK: - Sidebar

private struct StageSidebar: View {
    let model: AppModel
    @Binding var showPreview: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StageNoticeView(model: model)
            stagePanel
            screensPanel
            selectedPanel
            RealWorldPanel(model: model)
            VenueLayoutsPanel(model: model)
            Text("Drag to move · corner handles resize (⇧ = free aspect) · round handle rotates (snaps to 0/90/180, ⇧ = 15° steps) · arrow keys nudge (⇧ = ×10) · edges snap within 8 px.")
                .font(Theme.ui(10.5)).foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stagePanel: some View {
        let stage = model.show.stage
        return Panel("Stage canvas", systemImage: "rectangle.dashed") {
            VStack(alignment: .leading, spacing: 8) {
                FieldRow(label: "Size", labelWidth: 52) {
                    TextField("W", value: model.binding(\.stage.width), format: .number.grouping(.never)).darkField()
                    Text("×").foregroundStyle(Theme.textFaint)
                    TextField("H", value: model.binding(\.stage.height), format: .number.grouping(.never)).darkField()
                    Button("Fit") { model.fitStageToRegions() }
                        .buttonStyle(ChipButtonStyle(height: 24)).help("Size the stage to the bounding box of the regions")
                }
                if max(stage.width, stage.height) > StageSettings.maxSide {
                    Label("The renderer caps the longest side at \(String(StageSettings.maxSide)) px.", systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.ui(10.5, .semibold)).foregroundStyle(Theme.amber)
                }
                LabeledPills(label: "Fit", options: FitMode.allCases.map { ($0, $0.rawValue.capitalized) },
                             selection: model.binding(\.stage.fit), labelWidth: 52)
                HStack(spacing: 6) {
                    BarSlider("Pan X", value: model.binding(\.stage.panX), range: -1...1, defaultValue: 0, bipolar: true)
                    BarSlider("Pan Y", value: model.binding(\.stage.panY), range: -1...1, defaultValue: 0, bipolar: true)
                }
                BarSlider("Zoom", value: model.binding(\.stage.zoom), range: 1...4, defaultValue: 1, format: { String(format: "%.2f×", $0) })
                FieldRow(label: "Layers", labelWidth: 52) {
                    ForEach(0..<Show.layerCount, id: \.self) { i in
                        ChipToggle(title: "L\(i + 1)", isOn: Binding(
                            get: { model.show.stage.layerMask.indices.contains(i) ? model.show.stage.layerMask[i] : true },
                            set: { v in
                                var m = model.show.stage.layerMask
                                while m.count < Show.layerCount { m.append(true) }
                                m[i] = v
                                model.show.stage.layerMask = m
                            }), minWidth: 38)
                    }
                }
                ChipToggle(title: "Live stage preview behind regions", isOn: $showPreview, color: Theme.soft, systemImage: "play.display")
            }
        }
    }

    private var screensPanel: some View {
        Panel("Screens", systemImage: "display.2") {
            VStack(spacing: 4) {
                ForEach(Array(model.show.screens.enumerated()), id: \.element.id) { i, s in
                    let selected = model.selectedStageScreenID == s.id
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: Theme.smallCorner).fill(StagePalette.color(i)).frame(width: 12, height: 12)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: "\(i + 1)  \(s.name)").font(Theme.ui(12, .bold)).foregroundStyle(s.enabled ? Theme.text : Theme.textFaint)
                            Text(verbatim: "\(s.width)×\(s.height)\(s.enabled ? "" : " · output off")")
                                .font(Theme.ui(10, .medium).monospacedDigit()).foregroundStyle(Theme.textFaint)
                        }
                        Spacer()
                        IdentifyButton(model: model, screenID: s.id)
                        Toggle("On stage", isOn: Binding(
                            get: { s.stageRegion != nil },
                            set: { $0 ? model.addToStage(screenID: s.id) : model.removeFromStage(screenID: s.id) }))
                            .toggleStyle(.checkbox)
                            .font(Theme.ui(11, .semibold))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(selected ? Theme.panelRaised : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(selected ? StagePalette.color(i).opacity(0.7) : Color.clear))
                    .contentShape(Rectangle())
                    .onTapGesture { if s.stageRegion != nil { model.selectedStageScreenID = s.id } }
                }
            }
        }
    }

    @ViewBuilder private var selectedPanel: some View {
        if let id = model.selectedStageScreenID, let screen = model.show.screens.first(where: { $0.id == id }),
           let region = screen.stageRegion {
            Panel("Region · \(screen.name)", systemImage: "selection.pin.in.out") {
                VStack(alignment: .leading, spacing: 8) {
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow {
                            numberField("X", id, \.x); numberField("Y", id, \.y)
                        }
                        GridRow {
                            numberField("W", id, \.width); numberField("H", id, \.height)
                        }
                        GridRow {
                            numberField("Angle", id, \.angle, fraction: 1)
                            HStack(spacing: 4) {
                                ForEach([-90.0, 0, 90], id: \.self) { a in
                                    Button(a == 0 ? "0°" : (a > 0 ? "+90°" : "−90°")) {
                                        var r = region
                                        r.angle = a == 0 ? 0 : StageEditMath.normalize(r.angle + a)
                                        model.setStageRegion(screenID: id, r)
                                    }
                                    .buttonStyle(ChipButtonStyle(height: 24, fontSize: 10.5, fill: true))
                                }
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Button("Native size") {
                            var r = region
                            let c = r.center
                            let px = screen.contentPixelSize
                            r.width = Double(px.width); r.height = Double(px.height)
                            r.x = c.x - r.width / 2; r.y = c.y - r.height / 2
                            model.setStageRegion(screenID: id, r)
                        }
                        .buttonStyle(ChipButtonStyle(height: 24, fill: true))
                        .help("1 screen pixel = 1 stage pixel")
                        Button("Match aspect") {
                            var r = region
                            let c = r.center
                            let px = screen.contentPixelSize
                            r.height = r.width * Double(px.height) / Double(max(px.width, 1))
                            r.y = c.y - r.height / 2
                            model.setStageRegion(screenID: id, r)
                        }
                        .buttonStyle(ChipButtonStyle(height: 24, fill: true))
                        Button("Remove") { model.removeFromStage(screenID: id) }
                            .buttonStyle(ChipButtonStyle(color: Theme.red, height: 24, fill: true))
                    }
                    RealSizeFields(model: model, screen: screen, labelWidth: 52)
                    let aspectOff = abs(region.width / max(region.height, 1) - model.lockedAspect(of: screen, region: region)) > 0.01
                    if aspectOff {
                        Label("Region aspect differs from the screen — content will be stretched on this output.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.ui(10.5, .semibold)).foregroundStyle(Theme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
            Panel("Region", systemImage: "selection.pin.in.out") {
                Text("Click a screen on the canvas to edit its position, size and angle.")
                    .font(Theme.ui(11.5)).foregroundStyle(Theme.textFaint)
            }
        }
    }

    private func numberField(_ label: String, _ id: UUID, _ kp: WritableKeyPath<StageRegion, Double>, fraction: Int = 0) -> some View {
        HStack(spacing: 5) {
            Text(label).font(Theme.ui(11, .semibold)).foregroundStyle(Theme.textDim)
                .frame(width: 38, alignment: .leading)
            TextField(label, value: Binding<Double>(
                get: { model.show.screens.first { $0.id == id }?.stageRegion?[keyPath: kp] ?? 0 },
                set: { v in
                    guard var r = model.show.screens.first(where: { $0.id == id })?.stageRegion else { return }
                    r[keyPath: kp] = kp == \StageRegion.angle ? StageEditMath.normalize(v) : v
                    if kp == \StageRegion.width || kp == \StageRegion.height {
                        r.width = max(16, r.width); r.height = max(16, r.height)
                    }
                    model.setStageRegion(screenID: id, r)
                }), format: .number.precision(.fractionLength(0...fraction)).grouping(.never))
                .darkField()
        }
    }
}
