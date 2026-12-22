#!/usr/bin/env swift
// Dresses the installer DMG: draws the window background and writes the Finder layout (.DS_Store).
//
//   swift scripts/dmg-window.swift background [preview.png]   # redraws Resources/DMGBackground.tiff (1x + 2x)
//   swift scripts/dmg-window.swift layout <mounted volume>    # writes .DS_Store on a writable image
//   swift scripts/dmg-window.swift check  <mounted volume>    # exits 1 unless the finished image is styled
//
// package.sh runs `layout` and `check`. `background` is run by hand after a design change, like make-icon.swift, and
// needs Hanken Grotesk: in Resources/Fonts, or point HANKEN_FONT at a .ttf or .woff2.
//
// The .DS_Store is written directly instead of asking Finder over AppleScript: that needs an Automation grant and a
// logged-in desktop, and it can lose settings when the disk is ejected too early. The format is undocumented but has
// been stable for well over a decade; `check` has macOS itself resolve the background so a break cannot ship unseen.
import AppKit

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✗ dmg-window: \(message)\n".utf8))
    exit(1)
}

// MARK: - Geometry (points, from the top left of the window's content). The artwork and the icons share these.

let content = CGSize(width: 900, height: 520)
let titleBar: CGFloat = 32                        // Finder's saved window height includes it
let artHeight = content.height + 40               // spare ground, in case another macOS has a slimmer title bar
let iconSize: CGFloat = 128
let app = CGPoint(x: 136, y: 200), applications = CGPoint(x: 372, y: 200), readMe = CGPoint(x: 566, y: 200)
let items: [(name: String, at: CGPoint)] = [("PulseDeck.app", app), ("Applications", applications), ("Read Me First.txt", readMe)]
// Invisible already, but some people have Finder show hidden files: park these below the window.
let hidden = [".background", ".DS_Store", ".VolumeIcon.icns", ".fseventsd", ".Trashes"]
let backgroundPath = [".background", "background.tiff"]

// MARK: - Background

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
// The LIMITLEZZ design system's palette.
let void = rgb(0x0B0C0E), ink = rgb(0xF4F5F6), muted = rgb(0x949BA3), cyan = rgb(0x39E7FF), magenta = rgb(0xFF00B8)
// Finder picks the label colour itself, black or white depending on the macOS version and light or dark mode, and ignores
// the picture. These plates sit at the one brightness where both read equally well (about 4.6:1): magenta taken down
// slightly, and a neutral for the read-me.
let labelPlate = rgb(0xDD009F), quietPlate = rgb(0x70777F)

func fill(_ color: NSColor, _ points: [(CGFloat, CGFloat)]) {
    let p = NSBezierPath()
    for (i, q) in points.enumerated() {
        if i == 0 { p.move(to: NSPoint(x: q.0, y: q.1)) } else { p.line(to: NSPoint(x: q.0, y: q.1)) }
    }
    p.close(); color.setFill(); p.fill()
}

/// The ZZ mark on its 240-unit grid (limitlezz-mark-cyan.svg); `d` is the ring's outer diameter.
func drawMark(center c: CGPoint, diameter d: CGFloat) {
    let k = d / 197, r = 94 * k
    let ring = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    ring.lineWidth = 9 * k
    cyan.setStroke(); ring.stroke()
    let z: [(CGFloat, CGFloat)] = [(66, 85), (114, 85), (114, 99), (80, 141), (114, 141), (114, 155), (66, 155), (66, 141), (100, 99), (66, 99)]
    for dx in [CGFloat(0), 60] { fill(cyan, z.map { (c.x + ($0.0 + dx - 120) * k, c.y + ($0.1 - 120) * k) }) }
}

/// The outlined wordmark from limitlezz-lockup-night.svg: absolute M / L / H / V / Z only.
func drawWordmark(at o: CGPoint, height: CGFloat) {
    let limit = "M0 0H18.7V80.2H66.7V96H0ZM76.3 0H94.9V96H76.3ZM112 0H129.3L157.9 62H158.1L186.8 0H204.1V96H186.1V37.6H185.8L163.7 82.6H152.2L130.3 37.6H130V96H112ZM221.2 0H239.9V96H221.2ZM278.8 15.8H250.1V0H326.1V15.8H297.5V96H278.8Z"
    let lezz = "M335.7 0H354.4V80.2H402.4V96H335.7ZM411.3 0H480.7V15.8H429.9V40H476.7V55.5H429.9V80.2H480.7V96H411.3ZM488.9 81.2 538.1 15.9V15.6H490.3V0H560.5V14.8L511.3 80.1V80.4H560.5V96H488.9ZM568.7 81.2 618 15.9V15.6H570.1V0H640.3V14.8L591.1 80.1V80.4H640.3V96H568.7Z"
    let k = height / 96
    for (d, color) in [(limit, ink), (lezz, cyan)] {
        for shape in d.split(separator: "Z") {
            var points: [(CGFloat, CGFloat)] = [], at = CGPoint.zero
            let scanner = Scanner(string: String(shape))
            var mode = "M"
            while !scanner.isAtEnd {
                if let m = scanner.scanCharacters(from: .uppercaseLetters) { mode = m }
                guard let v = scanner.scanDouble() else { die("bad wordmark outline") }
                switch mode {
                case "H": at.x = v
                case "V": at.y = v
                default:
                    guard let y = scanner.scanDouble() else { die("bad wordmark outline") }
                    at = CGPoint(x: v, y: y)
                }
                points.append((o.x + at.x * k, o.y + at.y * k))
            }
            fill(color, points)
        }
    }
}

/// Hanken Grotesk at a weight, from the variable font or from static files.
func hanken(_ weight: Int, _ size: CGFloat) -> NSFont {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Resources/Fonts")
    let files = ProcessInfo.processInfo.environment["HANKEN_FONT"].map { [URL(fileURLWithPath: $0)] }
        ?? ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("HankenGrotesk") }
    let style = weight == 600 ? "SemiBold" : "Medium"
    for file in files {
        for d in CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? [] {
            let font = CTFontCreateWithFontDescriptor(d, size, nil)
            if CTFontCopyVariationAxes(font) != nil {
                let wght = 0x77676874
                return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(d, [kCTFontVariationAttribute: [wght: weight]] as CFDictionary), size, nil)
            }
            if (CTFontCopyPostScriptName(font) as String).hasSuffix("-" + style) { return font }
        }
    }
    die("Hanken Grotesk \(style) not found: add it to Resources/Fonts or set HANKEN_FONT")
}

/// Text with its baseline at `y`.
func drawText(_ s: String, _ weight: Int, _ size: CGFloat, _ color: NSColor, x: CGFloat, y: CGFloat, tracking: CGFloat = 0) {
    let font = hanken(weight, size)
    let text = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .kern: tracking * size])
    text.draw(with: NSRect(x: x, y: y, width: 0, height: 0), options: [])
}

func drawArtwork() {
    void.setFill(); NSRect(x: 0, y: 0, width: content.width, height: artHeight).fill()

    // One big thing: the ring, off the right edge and clear of the icons.
    drawMark(center: CGPoint(x: 978, y: content.height / 2), diameter: 600)

    let gutter: CGFloat = 48, k: CGFloat = 40 / 197        // lockup, on the logo's 240-unit grid
    drawMark(center: CGPoint(x: gutter + 20, y: 56), diameter: 40)
    drawWordmark(at: CGPoint(x: gutter + 20 + (292.91 - 120) * k, y: 56 - 48 * k), height: 96 * k)

    // The drag step on PulseDeck's own colour. The read-me stays off it, so it doesn't look like part of the drag.
    magenta.setFill()
    NSBezierPath(roundedRect: NSRect(x: gutter, y: 112, width: 412, height: 204), xRadius: 16, yRadius: 16).fill()
    let ax = (app.x + applications.x) / 2, ay = app.y
    fill(void, [(ax - 38, ay - 8), (ax + 6, ay - 8), (ax + 6, ay - 28), (ax + 38, ay), (ax + 6, ay + 28), (ax + 6, ay + 8), (ax - 38, ay + 8)])

    for (item, width, color) in [(app, CGFloat(104), labelPlate), (applications, 104, labelPlate), (readMe, 136, quietPlate)] {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: item.x - width / 2, y: item.y + iconSize / 2 + 7, width: width, height: 24), xRadius: 6, yRadius: 6).fill()
    }

    drawText("Drag it to Applications.", 600, 40, ink, x: gutter - 2, y: 384, tracking: -0.025)
    drawText("Then play something loud.", 600, 40, magenta, x: gutter - 2, y: 428, tracking: -0.025)
    drawText("First time? Read Me First covers setup and keys.", 500, 14, muted, x: gutter, y: 472)
}

func render(scale: CGFloat) -> NSBitmapImageRep {
    guard let ctx = CGContext(data: nil, width: Int(content.width * scale), height: Int(artHeight * scale), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { die("could not create a bitmap") }
    ctx.translateBy(x: 0, y: artHeight * scale)
    ctx.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    drawArtwork()
    NSGraphicsContext.current = nil
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = CGSize(width: content.width, height: artHeight)   // sets the DPI, which marks the second image as 2x
    return rep
}

func writeBackground(preview: String?) throws {
    let out = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Resources/DMGBackground.tiff").standardizedFileURL
    let reps = [render(scale: 1), render(scale: 2)]
    guard let tiff = NSBitmapImageRep.representationOfImageReps(in: reps, using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])
    else { die("could not encode the TIFF") }
    try tiff.write(to: out)
    if let preview { try reps[1].representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: preview)) }
    print("✓ \(out.path)")
}

// MARK: - Binary helpers

extension Data {
    mutating func be<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func ascii(_ s: String) { append(contentsOf: s.utf8) }
    mutating func utf16(_ s: String) { for u in s.utf16 { be(u) } }
    mutating func pad(to n: Int) {
        guard count <= n else { die("a layout block is \(count) bytes, over its \(n)") }
        append(Data(count: n - count))
    }
    /// Length-prefixed string in a fixed field.
    mutating func pascal(_ s: String, field: Int) {
        guard s.utf8.count < field else { die("\"\(s)\" is too long for the layout") }
        var d = Data([UInt8(s.utf8.count)]); d.ascii(s); d.pad(to: field)
        append(d)
    }
}

// MARK: - Alias to the background picture

/// A version 2 alias record. Written by hand because the system's bookmarks would put this Mac's user name and build
/// path in the DMG. It finds the picture by volume name and date, so it works wherever the disk is mounted.
func backgroundAlias(volume: URL) throws -> Data {
    let folder = volume.appendingPathComponent(backgroundPath[0]), file = folder.appendingPathComponent(backgroundPath[1])
    guard let name = try volume.resourceValues(forKeys: [.volumeNameKey]).volumeName else { die("the volume has no name") }
    func info(_ u: URL) throws -> (id: UInt32, created: Double) {
        let a = try FileManager.default.attributesOfItem(atPath: u.path)
        guard let id = a[.systemFileNumber] as? Int, let date = a[.creationDate] as? Date else { die("no file details for \(u.path)") }
        return (UInt32(id), date.timeIntervalSince1970 + 2_082_844_800)   // seconds since 1904
    }
    let v = try info(volume), d = try info(folder), f = try info(file)

    var r = Data()
    r.be(Int16(0))                                         // a file
    r.pascal(name, field: 28); r.be(UInt32(v.created)); r.ascii("H+"); r.be(Int16(5))   // 5: ejectable
    r.be(d.id); r.pascal(backgroundPath[1], field: 64); r.be(f.id); r.be(UInt32(f.created))
    r.append(Data(count: 8))                               // type, creator
    r.be(Int16(-1)); r.be(Int16(-1)); r.be(UInt32(0)); r.append(Data(count: 12))
    func tag(_ id: Int16, _ body: (inout Data) -> Void) {
        var b = Data(); body(&b)
        r.be(id); r.be(Int16(b.count)); r.append(b)
        if b.count % 2 == 1 { r.append(0) }
    }
    tag(0) { $0.ascii(backgroundPath[0]) }
    tag(16) { $0.be(UInt64(v.created * 65536)) }
    tag(17) { $0.be(UInt64(f.created * 65536)) }
    tag(1) { $0.be(d.id) }
    tag(2) { $0.ascii(([name] + backgroundPath).joined(separator: ":")) }
    tag(14) { $0.be(UInt16(backgroundPath[1].utf16.count)); $0.utf16(backgroundPath[1]) }
    tag(15) { $0.be(UInt16(name.utf16.count)); $0.utf16(name) }
    tag(18) { $0.ascii("/" + backgroundPath.joined(separator: "/")) }
    tag(19) { $0.ascii("/Volumes/" + name) }
    r.be(Int16(-1)); r.be(Int16(0))

    var out = Data(count: 4)
    out.be(Int16(r.count + 8)); out.be(Int16(2))
    return out + r
}

// MARK: - .DS_Store

/// Swift shuffles dictionary order on every run; a Foundation one filled in order gives the same bytes each time, so
/// `check` can compare the whole file.
func plist(_ d: [String: Any]) throws -> Data {
    let stable = NSMutableDictionary()
    for key in d.keys.sorted() { stable[key] = d[key] }
    return try PropertyListSerialization.data(fromPropertyList: stable, format: .binary, options: 0)
}

func dsStore(alias: Data) throws -> Data {
    var records: [(name: String, id: String, value: Data)] = []
    func add(_ name: String, _ id: String, blob: Data) {
        var v = Data(); v.ascii("blob"); v.be(UInt32(blob.count)); v.append(blob)
        records.append((name, id, v))
    }
    let size = "{\(Int(content.width)), \(Int(content.height + titleBar))}"
    add(".", "bwsp", blob: try plist([
        "WindowBounds": "{{200, 160}, \(size)}",
        "ShowToolbar": false, "ShowSidebar": false, "ContainerShowSidebar": false, "ShowStatusBar": false,
        "ShowPathbar": false, "ShowTabView": false, "PreviewPaneVisibility": false, "SidebarWidth": 0,
    ]))
    add(".", "icvp", blob: try plist([
        "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": Double(iconSize), "textSize": 13.0, "labelOnBottom": true,
        "showIconPreview": false, "showItemInfo": false, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "scrollPositionX": 0.0, "scrollPositionY": 0.0, "backgroundType": 2, "backgroundImageAlias": alias,
        "backgroundColorRed": 0.043, "backgroundColorGreen": 0.047, "backgroundColorBlue": 0.055,
    ]))
    var icon = Data(); icon.ascii("typeicnv")
    records.append((".", "icvl", icon))
    records.append((".", "vstl", icon))
    var version = Data(); version.ascii("long"); version.be(UInt32(1))
    records.append((".", "vSrn", version))
    let parked = hidden.enumerated().map { (name: $1, at: CGPoint(x: 100 + CGFloat($0) * 140, y: 900)) }
    for (name, at) in items + parked {
        var b = Data(); b.be(UInt32(at.x)); b.be(UInt32(at.y)); b.be(UInt32.max); b.be(UInt32(0xFFFF_0000))
        add(name, "Iloc", blob: b)
    }
    records.sort { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }

    // One B-tree leaf holds everything.
    var leaf = Data(); leaf.be(UInt32(0)); leaf.be(UInt32(records.count))
    for r in records {
        leaf.be(UInt32(r.name.utf16.count)); leaf.utf16(r.name); leaf.ascii(r.id); leaf.append(r.value)
    }
    leaf.pad(to: 0x1000)

    // Buddy allocator: header at 0x0, tree info at 0x20, block table at 0x800, leaf at 0x1000.
    // An address is the offset with log2(size) in its low bits.
    var table = Data()
    table.be(UInt32(3)); table.be(UInt32(0))
    for address in [0x800 | 11, 0x20 | 5, 0x1000 | 12] { table.be(UInt32(address)) }
    table.append(Data(count: (256 - 3) * 4))
    table.be(UInt32(1)); table.append(4); table.ascii("DSDB"); table.be(UInt32(1))
    for power in 0..<32 {                                  // what is left free, by block size
        if (6...10).contains(power) || (13...30).contains(power) { table.be(UInt32(1)); table.be(UInt32(1) << UInt32(power)) } else { table.be(UInt32(0)) }
    }
    table.pad(to: 0x800)

    var out = Data(); out.ascii("Bud1")
    for v in [0x800, 0x800, 0x800, 0x100C, 0x87, 0x200B, 0] { out.be(UInt32(v)) }
    for v in [2, 0, records.count, 1, 0x1000] { out.be(UInt32(v)) }   // root block, depth, records, nodes, page size
    out.pad(to: 0x800)
    var file = Data(); file.be(UInt32(1))
    return file + out + table + leaf
}

// MARK: - Check

/// Confirms the finished image holds exactly the layout this script would write, and that macOS resolves its background.
func check(volume: URL) throws {
    let fm = FileManager.default
    for item in items where (try? fm.attributesOfItem(atPath: volume.appendingPathComponent(item.name).path)) == nil { die("\(item.name) is missing") }
    let shown = try fm.contentsOfDirectory(atPath: volume.path).filter { !$0.hasPrefix(".") }
    let extra = Set(shown).subtracting(items.map(\.name))
    guard extra.isEmpty else { die("no position for \(extra.sorted().joined(separator: ", "))") }

    let picture = volume.appendingPathComponent(backgroundPath.joined(separator: "/"))
    let sizes = NSBitmapImageRep.imageReps(with: try Data(contentsOf: picture)).map(\.pixelsWide)
    guard sizes == [Int(content.width), Int(content.width) * 2] else { die("the background is not a 1x + 2x image (\(sizes))") }

    let alias = try backgroundAlias(volume: volume)
    guard try Data(contentsOf: volume.appendingPathComponent(".DS_Store")) == dsStore(alias: alias) else { die("the window layout does not match this disk") }
    guard let bookmark = CFURLCreateBookmarkDataFromAliasRecord(nil, alias as CFData)?.takeRetainedValue() as Data? else { die("macOS cannot read the background alias") }
    var stale = false
    let found = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
    guard found.resolvingSymlinksInPath().path == picture.resolvingSymlinksInPath().path else { die("the background alias points to \(found.path)") }
}

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())
let usage = "usage: dmg-window.swift background [preview.png] | layout <volume> | check <volume>"
guard let step = args.first else { die(usage) }
func volume() -> URL {
    guard args.count == 2 else { die(usage) }
    return URL(fileURLWithPath: args[1], isDirectory: true)
}
do {
    switch step {
    case "background": try writeBackground(preview: args.count > 1 ? args[1] : nil)
    case "layout": try dsStore(alias: backgroundAlias(volume: volume())).write(to: volume().appendingPathComponent(".DS_Store"))
    case "check": try check(volume: volume())
    default: die("unknown step \(step). \(usage)")
    }
} catch { die("\(step) failed: \(error.localizedDescription)") }
