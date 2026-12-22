import Foundation

/// A named setup for one venue: the stage canvas plus where every output goes and how it is mounted. Kept outside
/// show files (see `VenueLayoutFile`), so any show can use it.
public struct VenueLayout: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var savedAt: Date
    public var stage: StageSettings
    /// Full configs as they were when saved; `ScreenConfig.adoptSetup` decides what is taken from them.
    public var screens: [ScreenConfig]

    public init(name: String, show: Show, id: UUID = UUID(), savedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.savedAt = savedAt
        stage = show.stage
        screens = show.screens
        // Which layers a surface shows belongs to the show. An empty mapping says "none here", unlike a layout from
        // before projection mapping, which says nothing.
        for i in screens.indices { screens[i].projection = screens[i].projection?.withoutLayerChoices ?? ProjectionMapping() }
    }

    /// Tolerant decoding, like show files.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled venue"
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? .distantPast
        stage = try c.decodeIfPresent(StageSettings.self, forKey: .stage) ?? StageSettings()
        screens = try c.decodeIfPresent([ScreenConfig].self, forKey: .screens) ?? []
    }
}

extension ScreenConfig {
    /// Takes over everything that describes the installation. The look (layers, LED look), the name, on/off and
    /// fullscreen stay as they are.
    public mutating func adoptSetup(of s: ScreenConfig) {
        width = s.width
        height = s.height
        displayID = s.displayID
        displayName = s.displayName
        displayUUID = s.displayUUID
        rotation = s.rotation
        fit = s.fit
        panX = s.panX
        panY = s.panY
        zoom = s.zoom
        wall = s.wall
        physicalSize = s.physicalSize
        stageRegion = s.stageRegion
        if let p = s.projection { projection = p.surfaces.isEmpty ? nil : p.keepingLayerChoices(of: projection) }
    }
}

extension ProjectionMapping {
    /// This mapping with the layers `old` had chosen for the same surfaces.
    func keepingLayerChoices(of old: ProjectionMapping?) -> ProjectionMapping {
        var m = withoutLayerChoices
        for i in m.surfaces.indices {
            guard let s = old?.surfaces.first(where: { $0.id == m.surfaces[i].id }) else { continue }
            m.surfaces[i].layerIDs = s.layerIDs
            if s.source == .layers { m.surfaces[i].source = .layers }
        }
        return m
    }
}

/// What happened when a layout was applied, for the user.
public struct VenueApplyReport: Sendable, Equatable {
    public struct Assignment: Sendable, Equatable {
        public var screen: String
        public var display: String
        public init(screen: String, display: String) {
            self.screen = screen
            self.display = display
        }
    }

    /// Outputs the show did not have.
    public var added: [String] = []
    /// Added, but not opened because their display is missing.
    public var switchedOff: [String] = []
    /// Outputs of the show that the layout knows nothing about (taken off the stage, otherwise untouched).
    public var notInLayout: [String] = []
    /// The layout's display is not connected.
    public var missingDisplays: [Assignment] = []
    /// Another display with the same name was used, because the saved one was not found.
    public var matchedByName: [Assignment] = []
    /// Were fullscreen, and would have moved to another display.
    public var leftFullscreen: [String] = []

    public init() {}

    /// True when every screen and display was found.
    public var isExact: Bool { added.isEmpty && notInLayout.isEmpty && missingDisplays.isEmpty && matchedByName.isEmpty }

    public var messages: [String] {
        func list(_ a: [String]) -> String { a.map { "“\($0)”" }.joined(separator: ", ") }
        var out = missingDisplays.map { "“\($0.screen)”: \($0.display) is not connected. The output moves there once you plug it in." }
        out += matchedByName.map { "“\($0.screen)”: using \($0.display) because it has the same name. Check that it is the right one." }
        if !added.isEmpty { out.append("Added \(list(added)), which this show did not have.") }
        if !switchedOff.isEmpty { out.append("Switched off, because their display is missing: \(list(switchedOff)).") }
        if !notInLayout.isEmpty { out.append("Not in this layout and taken off the stage: \(list(notInLayout)).") }
        if !leftFullscreen.isEmpty { out.append("Left fullscreen because the display changed: \(list(leftFullscreen)).") }
        return out
    }
}

extension VenueLayout {
    /// Puts `show`'s outputs where this layout has them.
    ///
    /// Outputs are paired by identity, then by name, then by display; missing ones are added. Displays are looked up
    /// with `DisplayMatching`, never by their reusable id alone. Nothing is ever made fullscreen here: an output that
    /// already is stays so only if it remains on exactly the same connected display.
    public func apply(to show: Show, displays: [DisplayInfo]) -> (show: Show, report: VenueApplyReport) {
        var out = show
        var report = VenueApplyReport()

        // Pair layout screens with show screens.
        var match: [Int: Int] = [:]   // layout index → show index
        func pair(_ same: (ScreenConfig, ScreenConfig) -> Bool) {
            for l in screens.indices where match[l] == nil {
                let used = Set(match.values)
                if let s = show.screens.indices.first(where: { !used.contains($0) && same(screens[l], show.screens[$0]) }) { match[l] = s }
            }
        }
        pair { $0.id == $1.id }
        pair { $0.name.compare($1.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        pair { a, b in
            guard !a.wall.enabled, !b.wall.enabled, let d = a.assignedDisplay(in: displays) else { return false }
            return b.assignedDisplay(in: displays)?.id == d.id
        }

        var ids: [UUID: UUID] = [:]   // layout id → show id
        var touched: [(index: Int, before: ScreenConfig?)] = []
        for l in screens.indices {
            let saved = screens[l]
            if let s = match[l] {
                ids[saved.id] = show.screens[s].id
                out.screens[s].adoptSetup(of: saved)
                touched.append((s, show.screens[s]))
            } else {
                var new = saved
                if out.screens.contains(where: { $0.id == new.id }) { new.id = UUID() }
                new.fullscreen = false
                new.layerMask = ScreenConfig(name: "", width: 16, height: 16).layerMask
                new.projection = saved.projection.flatMap { $0.surfaces.isEmpty ? nil : $0.withoutLayerChoices }
                ids[saved.id] = new.id
                out.screens.append(new)
                touched.append((out.screens.count - 1, nil))
                report.added.append(new.name)
            }
        }
        for s in show.screens.indices where !match.values.contains(s) {
            if out.screens[s].stageRegion != nil { out.screens[s].stageRegion = nil }
            report.notInLayout.append(show.screens[s].name)
        }

        // A bare display id with nothing to check it against can mean any monitor by now: don't use it.
        for (i, _) in touched {
            if out.screens[i].displayUUID == nil, out.screens[i].displayName?.isEmpty ?? true, out.screens[i].displayID != nil {
                out.screens[i].assign(display: nil)
                if !out.screens[i].wall.enabled { report.missingDisplays.append(.init(screen: out.screens[i].name, display: "its display")) }
            }
            let wall = out.screens[i].wall
            for t in wall.tileDisplayIDs.indices where wall.tileDisplayIDs[t] != nil {
                if wall.tileDisplayUUIDs.indices.contains(t), wall.tileDisplayUUIDs[t] != nil { continue }
                out.screens[i].wall.assign(display: nil, toTile: t)
                if wall.enabled { report.missingDisplays.append(.init(screen: "\(out.screens[i].name), tile \(t + 1)", display: "its display")) }
            }
        }

        // Displays: relink refreshes ids and accepts a same-named monitor only when there is no doubt.
        let exact = out.screens
        out.screens = DisplayMatching.relink(out.screens, displays: displays)
        for (i, before) in touched {
            let sc = out.screens[i]
            for tile in 0..<sc.outputTiles {
                guard sc.hasDisplay(tile: tile) else { continue }
                let label = sc.wall.enabled ? "\(sc.name), tile \(tile + 1)" : sc.name
                if let d = sc.display(tile: tile, in: displays) {
                    if exact[i].display(tile: tile, in: displays) == nil { report.matchedByName.append(.init(screen: label, display: d.name)) }
                } else {
                    report.missingDisplays.append(.init(screen: label, display: sc.wall.enabled ? "its display" : (sc.displayName ?? "its display")))
                }
            }
            if sc.fullscreen, !(before.map { sc.isOnSameDisplays(as: $0, displays: displays) } ?? false) {
                out.screens[i].fullscreen = false
                report.leftFullscreen.append(sc.name)
            }
            // A new output without its display would only pop up a window over something else.
            if before == nil, sc.hasAnyDisplay, !(0..<sc.outputTiles).contains(where: { sc.display(tile: $0, in: displays) != nil }) {
                out.screens[i].enabled = false
                report.switchedOff.append(sc.name)
            }
        }

        // Stage, with gaps pointing at the paired outputs. Which layers it shows belongs to the show.
        let mask = show.stage.layerMask
        out.stage = stage
        out.stage.layerMask = mask
        out.stage.gaps = stage.gaps.compactMap { g in
            guard let a = ids[g.a], let b = ids[g.b] else { return nil }
            return StageGap(a, b, mm: g.mm)
        }
        return (out, report)
    }
}

private extension ScreenConfig {
    var outputTiles: Int { wall.enabled ? wall.tileCount : 1 }

    func hasDisplay(tile: Int) -> Bool {
        guard wall.enabled else { return hasDisplay }
        return (wall.tileDisplayIDs.indices.contains(tile) && wall.tileDisplayIDs[tile] != nil)
            || (wall.tileDisplayUUIDs.indices.contains(tile) && wall.tileDisplayUUIDs[tile] != nil)
    }

    var hasAnyDisplay: Bool { (0..<outputTiles).contains { hasDisplay(tile: $0) } }

    func display(tile: Int, in displays: [DisplayInfo]) -> DisplayInfo? {
        wall.enabled ? wall.tileDisplay(tile, in: displays) : assignedDisplay(in: displays)
    }

    func isOnSameDisplays(as other: ScreenConfig, displays: [DisplayInfo]) -> Bool {
        guard outputTiles == other.outputTiles, wall.enabled == other.wall.enabled else { return false }
        return (0..<outputTiles).allSatisfy { t in
            guard let d = display(tile: t, in: displays) else { return false }
            return d.id == other.display(tile: t, in: displays)?.id
        }
    }
}

/// The venue layouts on disk: one JSON file for all of them.
public enum VenueLayoutFile {
    public static let fileName = "Venue Layouts.json"

    private struct Contents: Codable {
        var version = 1
        var layouts: [VenueLayout]
    }

    public static func encode(_ layouts: [VenueLayout]) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(Contents(layouts: layouts))
    }

    public static func decode(_ data: Data) throws -> [VenueLayout] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(Contents.self, from: data).layouts
    }
}

extension Array where Element == VenueLayout {
    /// `name`, or "name 2", "name 3"… when another layout already has it.
    public func freeName(_ name: String, except id: UUID? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Venue" : trimmed
        func taken(_ n: String) -> Bool { contains { $0.id != id && $0.name.caseInsensitiveCompare(n) == .orderedSame } }
        var name = base, n = 2
        while taken(name) { name = "\(base) \(n)"; n += 1 }
        return name
    }
}
