import Foundation

// MARK: - Clip banks
//
// A show's columns live in one flat list: bank 0 owns columns 0–7, bank 1 owns
// 8–15, and so on. `Layer.cells`, `Layer.activeColumn`, `Show.columnFX`,
// `Show.columnLooks` and the Auto VJ pools are all indexed by that flat column,
// so flipping banks only changes which eight columns the grid shows. Files from
// before banks (8 cells per layer) load as one bank.

/// A named page of `Show.columnCount` columns.
public struct Bank: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var name: String

    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Bank"
    }

    /// The bank that owns a flat column.
    public static func index(ofColumn column: Int) -> Int { column / Show.columnCount }
    /// Position of a flat column inside its bank (0...7).
    public static func slot(ofColumn column: Int) -> Int { column % Show.columnCount }
    /// Flat columns of a bank.
    public static func columns(_ bank: Int) -> Range<Int> {
        bank * Show.columnCount ..< (bank + 1) * Show.columnCount
    }
}

public extension Layer {
    /// The clip in a flat column (nil when empty or out of range).
    func clip(at column: Int) -> Clip? { cells.indices.contains(column) ? cells[column] : nil }
}

public extension Show {
    /// Columns in all banks together.
    var totalColumns: Int { banks.count * Show.columnCount }

    /// Flat columns of a bank, empty when there is no such bank.
    func columns(inBank bank: Int) -> Range<Int> {
        banks.indices.contains(bank) ? Bank.columns(bank) : 0..<0
    }

    func columnHasContent(_ column: Int) -> Bool { layers.contains { $0.clip(at: column) != nil } }

    /// Number of clips stored in a bank.
    func clipCount(inBank bank: Int) -> Int {
        let range = columns(inBank: bank)
        return layers.reduce(0) { n, l in n + range.filter { l.clip(at: $0) != nil }.count }
    }

    /// True if the bank holds anything deleting it would lose (clips, looks or FX scenes).
    func bankHasContent(_ bank: Int) -> Bool {
        columns(inBank: bank).contains { c in
            columnHasContent(c) || (columnFX.indices.contains(c) && columnFX[c] != nil)
                || (columnLooks.indices.contains(c) && columnLooks[c] != nil)
        }
    }

    /// Appends an empty bank and returns its index (nil at `maxBankCount`).
    @discardableResult
    mutating func addBank(name: String? = nil) -> Int? {
        guard banks.count < Show.maxBankCount else { return nil }
        var n = banks.count + 1
        while banks.contains(where: { $0.name == "Bank \(n)" }) { n += 1 }
        banks.append(Bank(name: name ?? "Bank \(n)"))
        self = normalized()
        return banks.count - 1
    }

    /// Deletes a bank with everything in it. Layers playing from it are cleared; later banks
    /// move down without restarting. The last bank cannot be deleted.
    @discardableResult
    mutating func removeBank(at bank: Int) -> Bool {
        guard banks.count > 1, banks.indices.contains(bank) else { return false }
        self = normalized()
        let gone = Bank.columns(bank)
        for i in layers.indices {
            layers[i].cells.removeSubrange(gone)
            guard let a = layers[i].activeColumn else { continue }
            layers[i].activeColumn = Show.column(a, afterRemovingBank: bank)
            if gone.contains(a) { layers[i].triggerSerial &+= 1 }
        }
        columnFX.removeSubrange(gone)
        columnLooks.removeSubrange(gone)
        autopilot.columnPool.removeSubrange(gone)
        for i in autopilot.cellPool.indices { autopilot.cellPool[i].removeSubrange(gone) }
        banks.remove(at: bank)
        if visibleBank > bank { visibleBank -= 1 }
        self = normalized()
        return true
    }

    /// Where a flat column ends up when a bank is deleted (nil if it was in that bank).
    static func column(_ column: Int, afterRemovingBank bank: Int) -> Int? {
        let gone = Bank.columns(bank)
        if gone.contains(column) { return nil }
        return column < gone.lowerBound ? column : column - Show.columnCount
    }

    // MARK: Layers

    /// Adds an empty layer on top and returns its index (nil at `maxLayerCount`).
    @discardableResult
    mutating func addLayer(name: String? = nil) -> Int? {
        guard layers.count < Show.maxLayerCount else { return nil }
        var n = layers.count + 1
        while layers.contains(where: { $0.name == "Layer \(n)" }) { n += 1 }
        layers.append(Layer(name: name ?? "Layer \(n)"))
        self = normalized()
        return layers.count - 1
    }

    /// Removes a layer, keeping every mask and pool lined up with the layers that stay.
    /// `bar` is the current bar: auto-advancing layers above carry on from the clip they are on.
    @discardableResult
    mutating func removeLayer(at index: Int, bar: Double) -> Bool {
        guard layers.count > Show.layerCount, layers.indices.contains(index) else { return false }
        self = normalized()
        for i in layers.indices where i > index {
            layers[i] = Playback.rebased(layer: layers[i], layerIndex: i, bar: bar)
        }
        layers.remove(at: index)
        for i in screens.indices { screens[i].layerMask.remove(at: index) }
        stage.layerMask.remove(at: index)
        autopilot.layerPool.remove(at: index)
        autopilot.cellPool.remove(at: index)
        self = normalized()
        return true
    }
}
