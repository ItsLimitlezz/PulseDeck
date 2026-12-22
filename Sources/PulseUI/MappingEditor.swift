import SwiftUI
import AppKit
import PulseCore

// Projection mapping: the editor's state and edits. The mapping itself is part of the show (`ScreenConfig.projection`);
// what is selected and what helps aligning on the real output (`MappingAlignment`) is not, and ends with the editor.

/// Undo for the output being mapped.
struct MappingHistory {
    static let limit = 100

    var undo: [ProjectionMapping?] = []
    var redo: [ProjectionMapping?] = []
    /// The mapping after the last edit made here. Anything else changed it: the steps no longer fit.
    var current: ProjectionMapping?
    /// Edits of one kind in quick succession (a slider, held arrow keys) are one step.
    var group: String?
    var time = 0.0
}

extension AppModel {
    var mappingScreen: ScreenConfig? {
        guard let id = mappingEditor?.screen else { return nil }
        return show.screens.first { $0.id == id }
    }

    var mappingSurface: MappingSurface? {
        guard let id = mappingEditor?.surface else { return nil }
        return mappingScreen?.projection?.surfaces.first { $0.id == id }
    }

    var mappingMask: MappingMask? {
        guard let id = mappingEditor?.mask else { return nil }
        return mappingSurface?.masks.first { $0.id == id }
    }

    // MARK: Open and close

    /// Opens the editor for an output, in place of the stage editor. Changes nothing on the outputs.
    public func openMappingEditor(screenID: UUID) {
        guard let screen = show.screens.first(where: { $0.id == screenID }) else { return }
        if mappingEditor == nil { stageOpenBeforeMapping = stageEditorOpen }
        stageEditorOpen = true
        mappingEditor = MappingAlignment(screen: screenID, surface: screen.projection?.surfaces.first?.id)
        mappingHistory = MappingHistory()
        mappingHistory.current = screen.projection
        previewScreenID = screenID
    }

    /// Also ends every alignment aid.
    public func closeMappingEditor() {
        guard mappingEditor != nil else { return }
        mappingEditor = nil
        mappingHistory = MappingHistory()
        previewScreenID = Self.stagePreviewID   // what the stage editor shows, and replaces when it closes
        if !stageOpenBeforeMapping { stageEditorOpen = false }
    }

    /// Keeps the selection and the undo steps valid after any change of the outputs.
    func reconcileMappingEditor() {
        guard var e = mappingEditor else { return }
        guard let screen = mappingScreen else { return closeMappingEditor() }
        if screen.projection != mappingHistory.current {
            mappingHistory = MappingHistory()
            mappingHistory.current = screen.projection
        }
        let surfaces = screen.projection?.surfaces ?? []
        if !surfaces.contains(where: { $0.id == e.surface }) {
            e.surface = surfaces.last?.id
            e.mask = nil
            e.handle = nil
        }
        let surface = surfaces.first { $0.id == e.surface }
        if let m = e.mask, surface?.masks.contains(where: { $0.id == m }) != true { e.mask = nil; e.handle = nil }
        if let h = e.handle, surface?.position(of: h) == nil { e.handle = nil }
        if e != mappingEditor { mappingEditor = e }
    }

    // MARK: Selection

    func selectMapping(surface: UUID?, mask: UUID? = nil, handle: MappingHandle? = nil) {
        guard var e = mappingEditor else { return }
        e.surface = surface
        e.mask = mask
        e.handle = handle
        if e != mappingEditor { mappingEditor = e }
        mappingHistory.group = nil
    }

    func stepMappingHandle(_ step: Int) {
        guard let e = mappingEditor, let handles = mappingSurface?.handles(mask: e.mask), !handles.isEmpty else { return }
        let i = e.handle.flatMap { handles.firstIndex(of: $0) }
        let next = i.map { ($0 + step + handles.count) % handles.count } ?? (step > 0 ? 0 : handles.count - 1)
        selectMapping(surface: e.surface, mask: e.mask, handle: handles[next])
    }

    // MARK: Edits

    /// Every change goes through here, so it can be undone.
    func editMapping(group: String? = nil, _ change: (inout ProjectionMapping) -> Void) {
        guard let screen = mappingScreen else { return }
        let old = screen.projection
        var new = old ?? ProjectionMapping()
        change(&new)
        new = new.sanitized(layers: Set(show.layers.map(\.id)))
        let result: ProjectionMapping? = new.surfaces.isEmpty ? nil : new
        guard result != old else { return }
        let now = HostClock.now()
        if group == nil || group != mappingHistory.group || now - mappingHistory.time > 1.2 {
            mappingHistory.undo.append(old)
            if mappingHistory.undo.count > MappingHistory.limit { mappingHistory.undo.removeFirst() }
        }
        mappingHistory.redo = []
        mappingHistory.group = group
        mappingHistory.time = now
        setMapping(result, on: screen.id)
    }

    private func setMapping(_ m: ProjectionMapping?, on id: UUID) {
        mappingHistory.current = m      // before the show: its observer compares
        updateScreen(id: id) { $0.projection = m }
    }

    func editSurface(_ id: UUID? = nil, group: String? = nil, _ change: (inout MappingSurface) -> Void) {
        guard let id = id ?? mappingEditor?.surface else { return }
        editMapping(group: group) { m in
            guard let i = m.surfaces.firstIndex(where: { $0.id == id }) else { return }
            change(&m.surfaces[i])
        }
    }

    func editMask(_ id: UUID, group: String? = nil, _ change: (inout MappingMask) -> Void) {
        editSurface(group: group) { s in
            guard let i = s.masks.firstIndex(where: { $0.id == id }) else { return }
            change(&s.masks[i])
        }
    }

    public var canUndoMapping: Bool { !mappingHistory.undo.isEmpty }
    public var canRedoMapping: Bool { !mappingHistory.redo.isEmpty }

    public func undoMapping() {
        guard let screen = mappingScreen, let old = mappingHistory.undo.popLast() else { return }
        mappingHistory.redo.append(screen.projection)
        mappingHistory.group = nil
        setMapping(old, on: screen.id)
    }

    public func redoMapping() {
        guard let screen = mappingScreen, let next = mappingHistory.redo.popLast() else { return }
        mappingHistory.undo.append(screen.projection)
        mappingHistory.group = nil
        setMapping(next, on: screen.id)
    }

    /// The first surface fills the output, so adding it changes nothing on the wall; more start in the middle.
    public func addMappingSurface() {
        guard let screen = mappingScreen else { return }
        let count = screen.projection?.surfaces.count ?? 0
        guard count < ProjectionMapping.maxSurfaces else { return }
        var s = MappingSurface(name: "Surface \(count + 1)")
        if count > 0 { s.corners = PinQuad.full.map { CGPoint(x: 0.25 + $0.x * 0.5, y: 0.25 + $0.y * 0.5) } }
        editMapping { $0.surfaces.append(s) }
        selectMapping(surface: s.id)
    }

    func duplicateMappingSurface(_ id: UUID) {
        guard let p = mappingScreen?.projection, p.surfaces.count < ProjectionMapping.maxSurfaces,
              let i = p.surfaces.firstIndex(where: { $0.id == id }) else { return }
        var s = p.surfaces[i]
        s.id = UUID()
        s.name += " copy"
        for m in s.masks.indices { s.masks[m].id = UUID() }
        s.corners = PinQuad.translated(s.corners, dx: 0.04, dy: 0.04)
        editMapping { $0.surfaces.insert(s, at: i + 1) }
        selectMapping(surface: s.id)
    }

    func removeMappingSurface(_ id: UUID) { editMapping { $0.surfaces.removeAll { $0.id == id } } }

    /// Later surfaces are in front.
    func moveMappingSurface(_ id: UUID, by step: Int) {
        editMapping { m in
            guard let i = m.surfaces.firstIndex(where: { $0.id == id }), m.surfaces.indices.contains(i + step) else { return }
            m.surfaces.swapAt(i, i + step)
        }
    }

    func addMappingMask(ellipse: Bool) {
        guard let s = mappingSurface, let size = mappingScreen?.contentPixelSize, s.masks.count < MappingSurface.maxMasks else { return }
        var mask = MappingMask()
        if ellipse { mask.points = MappingMask.ellipse(proportions: s.proportions(width: Double(size.width), height: Double(size.height))) }
        editSurface { $0.masks.append(mask) }
        selectMapping(surface: s.id, mask: mask.id)
    }

    /// The selected mask point; a mask keeps at least three.
    func removeMappingPoint() {
        guard case .mask(let id, let i)? = mappingEditor?.handle, let m = mappingMask, m.points.count > 3 else { return }
        editMask(id) { if $0.points.indices.contains(i) { $0.points.remove(at: i) } }
        selectMapping(surface: mappingEditor?.surface, mask: id, handle: .mask(id, min(i, m.points.count - 2)))
    }

    /// Moves the selected point, or else the mask or surface, by whole output pixels.
    public func nudgeMapping(dx: Double, dy: Double, large: Bool = false) {
        guard let e = mappingEditor, let size = mappingScreen?.contentPixelSize else { return }
        let k = large ? 10.0 : 1
        let x = dx * k / Double(max(size.width, 1)), y = dy * k / Double(max(size.height, 1))
        editSurface(group: "nudge") { s in
            if let h = e.handle {
                guard let p = s.position(of: h) else { return }
                s.move(h, to: CGPoint(x: Double(p.x) + x, y: Double(p.y) + y))
            } else {
                s.translate(mask: e.mask, dx: x, dy: y)
            }
        }
    }

    /// Blend widths from where this output overlaps its neighbours on the stage.
    func matchStageOverlap() {
        guard let id = mappingEditor?.screen, let o = EdgeBlend.stageOverlap(of: id, in: show) else { return }
        editSurface { s in
            s.blend.left = o.left
            s.blend.right = o.right
            s.blend.top = o.top
            s.blend.bottom = o.bottom
        }
    }

    // MARK: Keys

    /// Arrows, Tab, Delete and undo while the editor is open. Everything else keeps its meaning.
    func handleMappingKey(_ event: NSEvent) -> Bool {
        guard mappingEditor != nil else { return false }
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.charactersIgnoringModifiers?.lowercased() == "z", mods.contains(.command), mods.isDisjoint(with: [.control, .option]) {
            if mods.contains(.shift) { redoMapping() } else { undoMapping() }
            return true
        }
        guard mods.isDisjoint(with: [.command, .control, .option]) else { return false }
        if let dir = StageNudge(keyCode: event.keyCode) {
            nudgeMapping(dx: dir.dx, dy: dir.dy, large: mods.contains(.shift))
            return true
        }
        switch event.keyCode {
        case 48:            // Tab
            stepMappingHandle(mods.contains(.shift) ? -1 : 1)
            return true
        case 51, 117:       // Delete: never the selected clip, which is out of sight
            removeMappingPoint()
            return true
        default:
            return false
        }
    }

    // MARK: Bindings

    func alignmentBinding<T>(_ kp: WritableKeyPath<MappingAlignment, T>, fallback: T) -> Binding<T> {
        Binding(get: { self.mappingEditor?[keyPath: kp] ?? fallback }, set: { self.mappingEditor?[keyPath: kp] = $0 })
    }

    /// A field of the selected surface. `name` keeps the steps of one slider together for undo.
    func surfaceBinding<T>(_ kp: WritableKeyPath<MappingSurface, T>, _ name: String, fallback: T) -> Binding<T> {
        Binding(get: { self.mappingSurface?[keyPath: kp] ?? fallback },
                set: { v in self.editSurface(group: name) { $0[keyPath: kp] = v } })
    }

    func maskBinding<T>(_ id: UUID, _ kp: WritableKeyPath<MappingMask, T>, _ name: String, fallback: T) -> Binding<T> {
        Binding(get: { self.mappingSurface?.masks.first { $0.id == id }?[keyPath: kp] ?? fallback },
                set: { v in self.editMask(id, group: "\(name) \(id)") { $0[keyPath: kp] = v } })
    }
}

/// Snapping on the canvas, in output units.
enum MappingSnap {
    /// The target within `threshold` that is nearest to one of `edges`, and how far to move to reach it.
    static func best(_ edges: [Double], _ targets: [Double], threshold: Double) -> (delta: Double, target: Double)? {
        var found: (delta: Double, target: Double)?
        for e in edges {
            for t in targets where abs(t - e) <= threshold && abs(t - e) < abs(found?.delta ?? .infinity) { found = (t - e, t) }
        }
        return found
    }

    /// The output's edges and the corners of the other surfaces, plus the other corners of this one for `corner`.
    static func targets(_ m: ProjectionMapping, surface: UUID, corner: Int?) -> (xs: [Double], ys: [Double]) {
        var xs = [0.0, 1.0], ys = [0.0, 1.0]
        for s in m.surfaces where s.enabled || s.id == surface {
            for (i, p) in s.corners.enumerated() where s.id != surface || (corner != nil && corner != i) {
                xs.append(Double(p.x))
                ys.append(Double(p.y))
            }
        }
        return (xs, ys)
    }
}
