import Foundation

/// Which outputs show the identification test pattern instead of the show. Live state only: it is never part of a
/// show file, so a show can't open with the pattern on.
public struct TestPatternState: Sendable, Equatable {
    /// Every output, including ones added later.
    public private(set) var all = false
    public private(set) var screens: Set<UUID> = []

    public init() {}

    public var isOn: Bool { all || !screens.isEmpty }
    public func shows(_ id: UUID) -> Bool { all || screens.contains(id) }

    public mutating func setAll(_ on: Bool) {
        all = on
        screens = []
    }

    /// Forgets outputs that no longer exist, so `isOn` never refers to a removed one.
    public mutating func keep(_ ids: [UUID]) { screens.formIntersection(ids) }

    /// Switches one output; `ids` are the show's outputs.
    public mutating func toggle(_ id: UUID, of ids: [UUID]) {
        if all {
            all = false
            screens = Set(ids)
        }
        if screens.remove(id) == nil { screens.insert(id) }
    }
}

public enum TestPatternLayout {
    /// Grid spacing for one screen (or one wall tile), in its pixels: ten squares along the short side.
    public static func cell(width: Double, height: Double) -> Double { max(4, min(width, height) / 10) }

    /// One spacing for the whole stage, in stage pixels, so the grid runs on from screen to screen.
    /// The smallest mapped screen decides, so each one shows at least eight squares.
    public static func stageCell(_ show: Show) -> Double {
        let sides = show.screens.compactMap { s in s.stageRegion.map { min($0.width, $0.height) } }.filter { $0 > 0 }
        let short = sides.min() ?? Double(min(show.stage.width, show.stage.height))
        return max(4, short / 8)
    }

    /// Quarter turns (clockwise) from a screen's own top to the nearest upright direction on the stage. A monitor
    /// hung on its side has a region at 90°, and its labels must be turned to read upright in the room.
    public static func quarterTurns(regionAngle: Double) -> Int {
        guard regionAngle.isFinite else { return 0 }
        return ((Int((regionAngle / 90).rounded()) % 4) + 4) % 4
    }
}
