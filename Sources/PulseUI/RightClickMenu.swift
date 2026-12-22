import AppKit
import SwiftUI

// MARK: - Native right-click menus
//
// SwiftUI's `.contextMenu` never appeared on the clip grid (the cells
// re-render ~30×/s for the live meters, and combined with tap/drag/drop
// modifiers the menu silently failed to open). This overlay is a plain
// NSView that only claims hit-testing for right-clicks / ⌃-clicks and pops
// a real NSMenu, so left clicks, drags and drops still reach SwiftUI.

/// One entry of a right-click menu.
@MainActor
enum RCItem {
    case action(String, symbol: String? = nil, destructive: Bool = false, enabled: Bool = true, help: String? = nil,
                _ run: @MainActor () -> Void)
    case submenu(String, symbol: String? = nil, [RCItem])
    case header(String)
    case separator
}

extension View {
    /// Attach a native right-click (and ⌃-click) menu built on demand.
    func rightClickMenu(_ items: @escaping @MainActor () -> [RCItem]) -> some View {
        overlay(RightClickCatcher(items: items))
    }
}

private struct RightClickCatcher: NSViewRepresentable {
    let items: @MainActor () -> [RCItem]

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.items = items
        return v
    }

    func updateNSView(_ nsView: CatcherView, context: Context) { nsView.items = items }

    final class CatcherView: NSView {
        var items: (@MainActor () -> [RCItem])?

        /// Only take part in hit-testing for the clicks that open a menu.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let ev = NSApp.currentEvent else { return nil }
            switch ev.type {
            case .rightMouseDown, .rightMouseUp:
                return super.hitTest(point)
            case .leftMouseDown where ev.modifierFlags.contains(.control):
                return super.hitTest(point)
            default:
                return nil
            }
        }

        override func rightMouseDown(with event: NSEvent) { popUp(event) }
        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { popUp(event) } else { super.mouseDown(with: event) }
        }
        override func menu(for event: NSEvent) -> NSMenu? { buildMenu() }

        private func popUp(_ event: NSEvent) {
            guard let menu = buildMenu() else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        private func buildMenu() -> NSMenu? {
            guard let items, case let list = items(), !list.isEmpty else { return nil }
            return RCMenuBuilder.menu(list)
        }
    }
}

@MainActor
enum RCMenuBuilder {
    static func menu(_ items: [RCItem]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for item in items { m.addItem(menuItem(item)) }
        return m
    }

    private static func menuItem(_ item: RCItem) -> NSMenuItem {
        switch item {
        case .separator:
            return .separator()
        case .header(let title):
            return .sectionHeader(title: title)
        case let .submenu(title, symbol, children):
            let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            mi.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            mi.submenu = menu(children)
            return mi
        case let .action(title, symbol, destructive, enabled, help, run):
            let mi = ClosureMenuItem(title: title, run: run)
            mi.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            mi.isEnabled = enabled
            mi.toolTip = help
            if destructive {
                mi.attributedTitle = NSAttributedString(string: title, attributes: [
                    .foregroundColor: NSColor(Theme.red), .font: NSFont.menuFont(ofSize: 0),
                ])
            }
            return mi
        }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Menu actions are always sent on the main thread.
    @objc private func fire() {
        let r = run
        MainActor.assumeIsolated { r() }
    }
}
