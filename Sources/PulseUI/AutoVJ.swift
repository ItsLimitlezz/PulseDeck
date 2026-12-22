import Foundation
import PulseCore

// MARK: - Auto VJ engine
//
// Rotates the user's pre-selected clips (whole columns or a per-layer mix),
// FX presets and layers. Everything happens on bar lines (floor(bar) crossings
// seen by the 30 Hz timer) or right on a detected drop. A manual trigger resets
// the clip countdown so the operator is never fought.

/// How Auto VJ leans when `order == .followEnergy`.
public enum AutoVJEnergy: Sendable, Equatable {
    case calm, neutral, intense

    /// Breakdowns / build-ups → calm; on a drop and for 4 bars after it → intense.
    public static func from(frame: AudioFrame, at t: Double) -> AutoVJEnergy {
        switch frame.section {
        case .breakdown, .buildup: return .calm
        case .drop: return .intense
        case .normal:
            if frame.lastDropTime > 0 {
                let since = frame.clock.beat(at: t) - frame.clock.beat(at: frame.lastDropTime)
                if since >= 0 && since < 16 { return .intense }
            }
            return .neutral
        }
    }
}

extension AppModel {
    // MARK: Settings changes

    func autoVJSettingsChanged(from old: AutopilotSettings) {
        let ap = show.autopilot
        if ap.enabled != old.enabled {
            autoClipAnchorBar = nil
            autoFXAnchorBar = nil
            autoShuffleAnchorBar = nil
            autoLastBar = nil
            if !ap.enabled {
                restoreShuffledLayers()
                autoVJBarsToNextChange = nil
            }
        }
        if (!ap.layerShuffle && old.layerShuffle) || ap.layerPool != old.layerPool { restoreShuffledLayers() }
        if ap.everyBars != old.everyBars { autoClipAnchorBar = autoLastBar }
        if ap.fxEveryBars != old.fxEveryBars { autoFXAnchorBar = autoLastBar }
        if ap.layerShuffleEveryBars != old.layerShuffleEveryBars { autoShuffleAnchorBar = autoLastBar }
    }

    /// A user trigger restarts the clip countdown.
    func noteManualTrigger() {
        guard !autoVJTriggering, show.autopilot.enabled else { return }
        let bar = Int(currentBar().rounded(.down))
        autoClipAnchorBar = bar
        updateAutoVJCountdown(bar: bar)
    }

    // MARK: Bar clock

    /// Advances Auto VJ to `barIndex` (= floor(clock.bar)). Acts only when the bar changes.
    public func autoVJTick(barIndex: Int, frame: AudioFrame) {
        let ap = show.autopilot
        guard ap.enabled else {
            autoLastBar = nil
            if autoVJBarsToNextChange != nil { autoVJBarsToNextChange = nil }
            return
        }
        guard let last = autoLastBar else {
            autoLastBar = barIndex
            if autoClipAnchorBar == nil { autoClipAnchorBar = barIndex }
            if autoFXAnchorBar == nil { autoFXAnchorBar = barIndex }
            if autoShuffleAnchorBar == nil { autoShuffleAnchorBar = barIndex }
            updateAutoVJCountdown(bar: barIndex)
            return
        }
        guard barIndex != last else { return }
        if barIndex < last {   // clock moved backwards (resync / new tempo): re-anchor, no change
            autoLastBar = barIndex
            autoClipAnchorBar = barIndex; autoFXAnchorBar = barIndex; autoShuffleAnchorBar = barIndex
            updateAutoVJCountdown(bar: barIndex)
            return
        }
        autoLastBar = barIndex

        if ap.hueDrift {
            let bars = Double(min(barIndex - last, 4))
            var h = show.fx.hueShift + Float(0.02 * bars)
            h -= h.rounded(.down)
            show.fx.hueShift = h
        }
        let energy = AutoVJEnergy.from(frame: frame, at: HostClock.now())
        if ap.changeColumns, barIndex - (autoClipAnchorBar ?? barIndex) >= max(1, ap.everyBars) {
            autoClipAnchorBar = barIndex
            autoVJChangeClips(energy: energy)
        }
        if ap.changeFX, barIndex - (autoFXAnchorBar ?? barIndex) >= max(1, ap.fxEveryBars) {
            autoFXAnchorBar = barIndex
            autoVJChangeFX(energy: energy)
        }
        if ap.layerShuffle, barIndex - (autoShuffleAnchorBar ?? barIndex) >= max(1, ap.layerShuffleEveryBars) {
            autoShuffleAnchorBar = barIndex
            autoVJShuffleLayers()
        }
        updateAutoVJCountdown(bar: barIndex)
    }

    /// Immediate clip + FX change ("Step now", drops).
    public func autoVJStep(frame: AudioFrame) {
        let energy = AutoVJEnergy.from(frame: frame, at: HostClock.now())
        let ap = show.autopilot
        if ap.changeColumns { autoVJChangeClips(energy: energy) }
        if ap.changeFX { autoVJChangeFX(energy: energy) }
        let bar = Int(currentBar().rounded(.down))
        if ap.enabled {
            autoClipAnchorBar = bar
            autoFXAnchorBar = bar
            updateAutoVJCountdown(bar: bar)
        }
    }

    func updateAutoVJCountdown(bar: Int) {
        let ap = show.autopilot
        let v: Int? = ap.enabled && ap.changeColumns
            ? max(0, (autoClipAnchorBar ?? bar) + max(1, ap.everyBars) - bar) : nil
        if v != autoVJBarsToNextChange { autoVJBarsToNextChange = v }
    }

    // MARK: Clips

    /// Columns the bank rule allows: the playing bank's, or every bank's.
    var autoVJColumns: Range<Int> {
        show.autopilot.bankMode == .all ? 0..<show.totalColumns : show.columns(inBank: playingBank)
    }

    /// Columns Auto VJ may trigger in `.columns` mode (in the pool and with content).
    public var autoVJColumnCandidates: [Int] {
        let pool = show.autopilot.columnPool
        return autoVJColumns.filter { (pool.indices.contains($0) ? pool[$0] : true) && columnHasContent($0) }
    }

    /// Cells a layer may play in `.mixLayers` mode (in the pool and non-empty).
    public func autoVJCellCandidates(layer: Int) -> [Int] {
        guard show.layers.indices.contains(layer) else { return [] }
        let pool = show.autopilot.cellPool.indices.contains(layer) ? show.autopilot.cellPool[layer] : []
        return autoVJColumns.filter {
            show.layers[layer].clip(at: $0) != nil && (pool.indices.contains($0) ? pool[$0] : true)
        }
    }

    /// Intensity of a column for `.followEnergy` (its Genre Look's, if any).
    func columnIntensity(_ c: Int) -> Float? {
        guard show.columnLooks.indices.contains(c), let name = show.columnLooks[c], let look = GenreLook.named(name) else { return nil }
        return look.intensity
    }

    /// Picks from `options` following `order`, avoiding `current` when possible.
    func autoPick<T: Equatable>(_ options: [T], current: T?, order: AutoOrder, energy: AutoVJEnergy,
                                intensity: (T) -> Float?) -> T? {
        guard !options.isEmpty else { return nil }
        switch order {
        case .sequential:
            if let current, let i = options.firstIndex(of: current) { return options[(i + 1) % options.count] }
            return options.first
        case .random, .followEnergy:
            var pool = options
            if order == .followEnergy, energy != .neutral {
                let rated = options.compactMap { o in intensity(o).map { (o, $0) } }
                if !rated.isEmpty {
                    let values = rated.map(\.1)
                    let target = energy == .calm ? values.min()! : values.max()!
                    let near = rated.filter { abs($0.1 - target) <= 0.15 }.map(\.0)
                    pool = near.count > 1 ? near.filter { $0 != current } : near
                    if pool.isEmpty { pool = near }
                }
            } else if pool.count > 1, let current {
                pool.removeAll { $0 == current }
            }
            return pool[min(max(randomIndex(pool.count), 0), pool.count - 1)]
        }
    }

    func autoVJChangeClips(energy: AutoVJEnergy) {
        let ap = show.autopilot
        autoVJTriggering = true
        defer { autoVJTriggering = false }
        switch ap.clipMode {
        case .columns:
            guard let col = autoPick(autoVJColumnCandidates, current: lastAutopilotColumn, order: ap.order, energy: energy,
                                     intensity: { self.columnIntensity($0) }) else { return }
            lastAutopilotColumn = col
            lastAutoClipColumn = col
            triggerColumn(col, applyScene: ap.preferColumnScenes)
        case .mixLayers:
            let bar = currentBar()
            var s = show
            var firstScene: Int?
            for li in s.layers.indices {
                let options = autoVJCellCandidates(layer: li)
                guard let col = autoPick(options, current: s.layers[li].activeColumn, order: ap.order, energy: energy,
                                         intensity: { self.columnIntensity($0) }) else { continue }
                s.layers[li].activeColumn = col
                s.layers[li].triggerSerial &+= 1
                s.layers[li].triggerBar = bar
                if firstScene == nil, s.columnFX.indices.contains(col), s.columnFX[col] != nil { firstScene = col }
            }
            if let bank = s.layers.compactMap(\.activeColumn).first.map(Bank.index(ofColumn:)), ap.bankMode == .all { lastTriggeredBank = bank }
            lastAutoClipColumn = firstScene ?? s.layers.first(where: { $0.activeColumn != nil })?.activeColumn
            show = s
        }
        lastAutopilotSwitchBar = currentBar()
    }

    // MARK: FX

    /// Presets Auto VJ may use (`fxPool`, or all when empty).
    public var autoVJFXCandidates: [FXPreset] {
        let pool = show.autopilot.fxPool
        let list = pool.isEmpty ? FXPreset.all : FXPreset.all.filter { pool.contains($0.name) }
        return list.isEmpty ? FXPreset.all : list
    }

    func autoVJChangeFX(energy: AutoVJEnergy) {
        let ap = show.autopilot
        var fx: FXSettings
        if ap.preferColumnScenes, let c = lastAutoClipColumn, let scene = show.fxForTriggeredColumn(c) {
            fx = scene
        } else {
            let presets = autoVJFXCandidates
            let currentName = matchingFXPresetName
            let current = presets.first { $0.name == currentName }
            let names = presets.map(\.name)
            guard let pick = autoPick(names, current: current?.name ?? (autoFXIndex >= 0 && autoFXIndex < names.count ? names[autoFXIndex] : nil),
                                      order: ap.order, energy: energy,
                                      intensity: { n in FXPreset.all.first { $0.name == n }?.intensity }),
                  let preset = presets.first(where: { $0.name == pick }) else { return }
            autoFXIndex = names.firstIndex(of: pick) ?? -1
            fx = preset.fx
        }
        fx.brightness = show.fx.brightness
        fx.blackout = show.fx.blackout          // never turns blackout on or lifts it
        if ap.hueDrift { fx.hueShift = show.fx.hueShift }
        show.fx = fx
    }

    // MARK: Layers

    func autoVJShuffleLayers() {
        let pool = show.autopilot.layerPool
        let members = show.layers.indices.filter { pool.indices.contains($0) ? pool[$0] : true }
        guard members.count >= 2 else { return }
        var hide = members.filter { _ in randomIndex(100) < 40 }
        if hide.count == members.count { hide.remove(at: min(max(randomIndex(hide.count), 0), hide.count - 1)) }
        var s = show
        for li in members {
            if autoBypassOriginal[li] == nil { autoBypassOriginal[li] = s.layers[li].bypass }
            s.layers[li].bypass = hide.contains(li)
        }
        show = s
    }

    /// Puts back the bypass states Auto VJ changed.
    func restoreShuffledLayers() {
        guard !autoBypassOriginal.isEmpty else { return }
        var s = show
        for (li, original) in autoBypassOriginal where s.layers.indices.contains(li) { s.layers[li].bypass = original }
        autoBypassOriginal = [:]
        show = s
    }

    // MARK: Pool editing

    public func toggleColumnInAutoPool(_ c: Int) {
        guard show.autopilot.columnPool.indices.contains(c) else { return }
        show.autopilot.columnPool[c].toggle()
    }

    public func toggleCellInAutoPool(_ ref: CellRef) {
        guard show.autopilot.cellPool.indices.contains(ref.layer),
              show.autopilot.cellPool[ref.layer].indices.contains(ref.column) else { return }
        show.autopilot.cellPool[ref.layer][ref.column].toggle()
    }

    public enum AutoPoolPreset: Sendable { case all, none, onlyWithContent }

    /// Quick pool presets for the bank on screen (both pools).
    public func setAutoPool(_ preset: AutoPoolPreset) {
        var ap = show.autopilot
        for c in show.columns(inBank: show.visibleBank) {
            let v: Bool = switch preset {
            case .all: true
            case .none: false
            case .onlyWithContent: columnHasContent(c)
            }
            if ap.columnPool.indices.contains(c) { ap.columnPool[c] = v }
            for l in show.layers.indices where ap.cellPool.indices.contains(l) && ap.cellPool[l].indices.contains(c) {
                ap.cellPool[l][c] = switch preset {
                case .all: true
                case .none: false
                case .onlyWithContent: show.layers[l].clip(at: c) != nil
                }
            }
        }
        show.autopilot = ap
    }

    public func isColumnInAutoPool(_ c: Int) -> Bool {
        show.autopilot.columnPool.indices.contains(c) ? show.autopilot.columnPool[c] : true
    }

    public func isCellInAutoPool(_ ref: CellRef) -> Bool {
        let p = show.autopilot.cellPool
        guard p.indices.contains(ref.layer), p[ref.layer].indices.contains(ref.column) else { return true }
        return p[ref.layer][ref.column]
    }
}
