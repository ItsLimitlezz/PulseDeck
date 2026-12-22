import Foundation
import AppKit
import PulseCore

// MARK: - Banks and layers
//
// Columns are flat across banks everywhere in the model (see PulseCore/Banks.swift).
// The grid, keys 1–8 and the Looks tab work on `show.visibleBank`; Auto VJ and drops
// work on `playingBank`, so looking at another bank never changes what is on screen.

public extension CellRef {
    /// A cell addressed by bank and position in the bank (0...7).
    init(layer: Int, bank: Int, slot: Int) { self.init(layer: layer, column: bank * Show.columnCount + slot) }
    var bank: Int { Bank.index(ofColumn: column) }
    var slot: Int { Bank.slot(ofColumn: column) }
}

extension AppModel {
    // MARK: Banks

    /// The bank a clip was last triggered from (Auto VJ and drop actions stay in it).
    public var playingBank: Int {
        if let b = lastTriggeredBank, show.banks.indices.contains(b) { return b }
        if let column = show.layers.compactMap(\.activeColumn).first { return Bank.index(ofColumn: column) }
        return show.visibleBank
    }

    public func bankIndex(id: UUID) -> Int? { show.banks.firstIndex { $0.id == id } }

    /// Shows a bank in the grid. What is playing does not change.
    public func showBank(_ bank: Int) {
        guard show.banks.indices.contains(bank), bank != show.visibleBank else { return }
        show.visibleBank = bank
    }

    /// Shows the next (+1) or previous (−1) bank, wrapping around.
    public func stepBank(_ delta: Int) {
        let n = show.banks.count
        showBank(((show.visibleBank + delta) % n + n) % n)
    }

    /// Triggers a column by its position in a bank (0...7), without showing that bank.
    public func triggerColumn(bank: Int, slot: Int) {
        guard show.banks.indices.contains(bank), (0..<Show.columnCount).contains(slot) else { return }
        triggerColumn(bank * Show.columnCount + slot)
    }

    /// Adds an empty bank and shows it. Returns its index, or nil at the limit.
    @discardableResult
    public func addBank(name: String? = nil) -> Int? {
        var s = show
        guard let i = s.addBank(name: name) else { return nil }
        s.visibleBank = i
        show = s
        return i
    }

    public func renameBank(_ bank: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard show.banks.indices.contains(bank), !name.isEmpty else { return }
        show.banks[bank].name = name
    }

    /// Deletes a bank and its clips (no confirmation). Clips playing from it stop.
    @discardableResult
    public func removeBank(_ bank: Int) -> Bool {
        var s = show
        guard s.removeBank(at: bank) else { return false }
        func moved(_ column: Int?) -> Int? { column.flatMap { Show.column($0, afterRemovingBank: bank) } }
        lastTriggeredColumn = moved(lastTriggeredColumn)
        lastAutoClipColumn = moved(lastAutoClipColumn)
        lastAutopilotColumn = moved(lastAutopilotColumn)
        if let b = lastTriggeredBank { lastTriggeredBank = b == bank ? nil : (b > bank ? b - 1 : b) }
        show = s
        return true
    }

    /// Asks first when the bank holds clips or looks.
    public func confirmRemoveBank(_ bank: Int) {
        guard show.banks.count > 1, show.banks.indices.contains(bank) else { return }
        if show.bankHasContent(bank) {
            let clips = show.clipCount(inBank: bank)
            let playing = play.effectiveColumns.contains { $0.map(Bank.index(ofColumn:)) == bank }
            guard confirm("Delete “\(show.banks[bank].name)”?",
                          "Its \(clips) clip\(clips == 1 ? "" : "s"), looks and FX scenes will be removed from the show. The files stay on disk."
                              + (playing ? " Clips playing from this bank will stop." : ""),
                          "Delete bank") else { return }
        }
        removeBank(bank)
    }

    public func promptRenameBank(_ bank: Int) {
        guard show.banks.indices.contains(bank) else { return }
        let id = show.banks[bank].id
        guard let name = promptText("Rename bank", show.banks[bank].name), let i = bankIndex(id: id) else { return }
        renameBank(i, to: name)
    }

    // MARK: Layers

    public var canAddLayer: Bool { show.layers.count < Show.maxLayerCount }
    public var canRemoveLayer: Bool { show.layers.count > Show.layerCount }

    /// Adds an empty layer on top of the others and selects it.
    @discardableResult
    public func addLayer() -> Int? {
        var s = show
        guard let i = s.addLayer() else { return nil }
        show = s
        select(CellRef(layer: i, bank: show.visibleBank, slot: selectedCell?.slot ?? 0))
        return i
    }

    /// Removes a layer and its clips in every bank (no confirmation). The other layers play on.
    @discardableResult
    public func removeLayer(_ index: Int) -> Bool {
        guard canRemoveLayer, show.layers.indices.contains(index) else { return false }
        restoreShuffledLayers()   // the remembered bypass states are by layer index
        var s = show
        guard s.removeLayer(at: index, bar: currentBar()) else { return false }
        // Follow the selected layer before the show changes (which clamps the selection).
        if selectedLayer > index { selectedLayer -= 1 }
        if let sel = selectedCell, sel.layer > index { selectedCell = CellRef(layer: sel.layer - 1, column: sel.column) }
        show = s
        return true
    }

    /// Asks first when the layer has clips in any bank.
    public func confirmRemoveLayer(_ index: Int) {
        guard canRemoveLayer, show.layers.indices.contains(index) else { return }
        let clips = show.layers[index].cells.filter { $0 != nil }.count
        if clips > 0 {
            guard confirm("Remove “\(show.layers[index].name)”?",
                          "Its \(clips) clip\(clips == 1 ? "" : "s") across all banks will be removed from the show. The files stay on disk.",
                          "Remove layer") else { return }
        }
        removeLayer(index)
    }

    /// Keeps the selection on an existing layer and in the bank on screen, so Delete and the
    /// inspector never act on a clip nobody can see.
    func reconcileSelection() {
        let top = show.layers.count - 1
        if selectedLayer > top { selectedLayer = max(0, top) }
        guard let sel = selectedCell else { return }
        let ref = CellRef(layer: min(sel.layer, max(0, top)), bank: show.visibleBank, slot: sel.slot)
        if ref != sel { selectedCell = ref }
    }

    // MARK: Copy and paste

    public func copyClip(at ref: CellRef) { copiedClip = clip(at: ref) }

    /// Pastes the copied clip as an independent clip (works across banks and layers).
    public func pasteClip(at ref: CellRef) {
        guard var c = copiedClip else { return }
        c.id = UUID()
        setCell(layer: ref.layer, column: ref.column, clip: c)
        select(ref)
    }

    /// First empty cell of the layer in the same bank, looking right from `ref` and then from the start.
    func nextEmptyCell(from ref: CellRef, includingStart: Bool = false) -> CellRef? {
        guard show.layers.indices.contains(ref.layer) else { return nil }
        let columns = show.columns(inBank: ref.bank)
        let order = columns.filter { $0 > ref.column || (includingStart && $0 == ref.column) } + columns.filter { $0 < ref.column }
        return order.first { show.layers[ref.layer].clip(at: $0) == nil }.map { CellRef(layer: ref.layer, column: $0) }
    }

    /// Duplicates a clip into the next empty cell of its layer in the same bank.
    public func duplicateClip(at ref: CellRef) {
        guard var c = clip(at: ref), let dst = nextEmptyCell(from: ref) else { return }
        c.id = UUID()
        setCell(layer: dst.layer, column: dst.column, clip: c)
    }

    // MARK: Dialogs

    static func runConfirm(title: String, info: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func runPrompt(title: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
