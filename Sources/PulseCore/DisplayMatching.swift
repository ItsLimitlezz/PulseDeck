import Foundation

/// Finds the physical display a saved output belongs to.
///
/// `CGDirectDisplayID`s are handed out by macOS at run time and get reused: after a
/// reboot or re-plug, the id that meant one monitor can mean another. The display UUID
/// stays with the monitor, so it decides; the id alone is never trusted over it.
public enum DisplayMatching {
    /// - With a saved UUID, only the display with that UUID matches.
    /// - Without one (older show files), the id counts only if the name agrees; then the name alone.
    /// - Returns nil when the display is not connected. Never falls through to another monitor.
    public static func find(id: UInt32?, uuid: String?, name: String?, in displays: [DisplayInfo]) -> DisplayInfo? {
        if let uuid { return displays.first { $0.uuid == uuid } }
        let name = (name?.isEmpty ?? true) ? nil : name
        if let id, let d = displays.first(where: { $0.id == id }), name == nil || d.name == name { return d }
        if let name { return displays.first { $0.name == name } }
        return nil
    }

    /// Refreshes the saved ids / names / UUIDs of every output after displays changed or a show was loaded.
    /// Outputs whose display is not connected keep their assignment, so they come back with the monitor.
    public static func relink(_ screens: [ScreenConfig], displays: [DisplayInfo]) -> [ScreenConfig] {
        var out = screens
        var claimed: Set<UInt32> = []
        for s in screens {
            if let d = s.assignedDisplay(in: displays) { claimed.insert(d.id) }
            for i in s.wall.tileDisplayIDs.indices {
                if let d = s.wall.tileDisplay(i, in: displays) { claimed.insert(d.id) }
            }
        }
        for i in out.indices {
            if let d = out[i].assignedDisplay(in: displays) {
                out[i].assign(display: d)
            } else if out[i].displayUUID != nil, let name = out[i].displayName {
                // Monitors without a serial number can get a new UUID on another port: accept a
                // same-named display, but only an unambiguous one that no other output uses.
                let named = displays.filter { $0.name == name }
                if named.count == 1, claimed.insert(named[0].id).inserted { out[i].assign(display: named[0]) }
            }
            for t in out[i].wall.tileDisplayIDs.indices {
                if let d = out[i].wall.tileDisplay(t, in: displays) { out[i].wall.assign(display: d, toTile: t) }
            }
        }
        return out
    }
}

extension ScreenConfig {
    /// True when the output was given a display (connected or not); false = normal window.
    public var hasDisplay: Bool { displayID != nil || displayUUID != nil }

    /// The connected display this output belongs to, if any.
    public func assignedDisplay(in displays: [DisplayInfo]) -> DisplayInfo? {
        DisplayMatching.find(id: displayID, uuid: displayUUID, name: displayName, in: displays)
    }

    /// Sets (or with nil clears) the output's display.
    public mutating func assign(display d: DisplayInfo?) {
        displayID = d?.id
        displayName = d?.name
        displayUUID = d?.uuid
    }

    /// Turns the resolution sideways when the output is portrait and `d` is landscape, or vice versa.
    public mutating func matchOrientation(of d: DisplayInfo) {
        let o = outputPixelSize
        guard o.width != o.height, d.pixelWidth != d.pixelHeight else { return }
        if (d.pixelHeight > d.pixelWidth) != (o.height > o.width) { swap(&width, &height) }
    }
}

extension WallSettings {
    public func tileDisplay(_ tile: Int, in displays: [DisplayInfo]) -> DisplayInfo? {
        DisplayMatching.find(id: tileDisplayIDs.indices.contains(tile) ? tileDisplayIDs[tile] : nil,
                             uuid: tileDisplayUUIDs.indices.contains(tile) ? tileDisplayUUIDs[tile] : nil,
                             name: nil, in: displays)
    }

    public mutating func assign(display d: DisplayInfo?, toTile tile: Int) {
        fitTiles()
        guard tileDisplayIDs.indices.contains(tile) else { return }
        tileDisplayIDs[tile] = d?.id
        tileDisplayUUIDs[tile] = d?.uuid
    }

    /// Makes the per-tile arrays match `tileCount`.
    public mutating func fitTiles() {
        func fit<T>(_ a: [T?]) -> [T?] { Array((a + Array(repeating: nil, count: max(0, tileCount - a.count))).prefix(tileCount)) }
        tileDisplayIDs = fit(tileDisplayIDs)
        tileDisplayUUIDs = fit(tileDisplayUUIDs)
    }
}
