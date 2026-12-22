import SwiftUI
import AppKit
import PulseCore

/// Hosts the render engine's preview view. The engine's NSView is created
/// once (by `AppModel.sharedPreviewView()`) and re-parented if SwiftUI ever
/// rebuilds this representable.
struct PreviewHost: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView {
        let container = PassthroughContainerView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        attach(to: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if model.sharedPreviewView().superview !== nsView { attach(to: nsView) }
    }

    private func attach(to container: NSView) {
        let v = model.sharedPreviewView()
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            v.topAnchor.constraint(equalTo: container.topAnchor),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

/// The preview is display-only: mouse events fall through to SwiftUI (e.g. the
/// Stage editor's drag gestures drawn on top of it).
final class PassthroughContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct PreviewPanel: View {
    let model: AppModel
    var maxPictureHeight: CGFloat? = nil

    var body: some View {
        let screen = model.show.screens.first { $0.id == model.previewScreenID }
        let isStage = model.previewScreenID == AppModel.stagePreviewID
        // Cyan while you are only looking; the whole block turns magenta once this output is on air.
        let live = screen?.isLive == true
        Panel("Preview", systemImage: "play.display", tone: live ? .hot : .accent) {
            HStack(spacing: 6) {
                if let screen {
                    if live { Badge(text: "Live", color: Theme.hotText, dot: true, inverted: true) }
                    FullscreenButton(model: model, screen: screen, compact: true)
                }
                DarkMenu(title: isStage ? "Stage" : (screen?.name ?? "No screen"), systemImage: "rectangle.on.rectangle") {
                    Button("Stage — all screens" + String("  ·  \(model.show.stage.width)×\(model.show.stage.height)\(model.show.stage.enabled ? "" : "  (off)")")) {
                        model.previewScreenID = AppModel.stagePreviewID
                    }
                    Divider()
                    ForEach(model.show.screens) { s in
                        Button("\(s.name)  ·  \(s.width)×\(s.height)\(s.wall.enabled ? "  · wall \(s.wall.columns)×\(s.wall.rows)" : "")") {
                            model.previewScreenID = s.id
                        }
                    }
                }
            }
        } content: {
            ZStack {
                Color.black
                PreviewHost(model: model)
                    .aspectRatio(CGFloat(isStage ? model.show.stage.aspect : previewAspect(screen)), contentMode: .fit)
                if model.show.fx.blackout {
                    Badge(text: "Blackout is on", color: Theme.red, systemImage: "moon.fill")
                }
                if screen == nil && !isStage {
                    Text("Add a screen to see a preview").font(Theme.ui(12)).foregroundStyle(Theme.textBody)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                if let screen { FPSBadge(meter: model.meter, id: screen.id).padding(6) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: maxPictureHeight)
        }
    }

    private func previewAspect(_ screen: ScreenConfig?) -> Double {
        guard let screen else { return 16.0 / 9.0 }
        if screen.wall.enabled {
            let c = WallLayout.canvasSize(tileWidth: screen.width, tileHeight: screen.height, wall: screen.wall)
            return Double(c.width) / Double(max(c.height, 1))
        }
        return screen.aspect
    }
}

private struct FPSBadge: View {
    let meter: MeterModel
    let id: UUID
    var body: some View {
        if let fps = meter.renderStats.fps[id] {
            StatusText(text: "\(Int(fps.rounded())) fps", color: fps >= 55 ? Theme.green : Theme.amber, onBlock: true)
        }
    }
}

/// Blackout / Flash / master brightness: always visible under the preview.
struct MasterStrip: View {
    let model: AppModel

    var body: some View {
        let blackout = model.show.fx.blackout
        HStack(spacing: 8) {
            Button { model.toggleBlackout() } label: {
                VStack(spacing: 3) {
                    Image(systemName: blackout ? "moon.fill" : "moon")
                    KeyCapLabel(title: "Blackout", key: "B")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ChipButtonStyle(color: Theme.red, isOn: blackout, height: 54, fontSize: 13, fill: true))
            .help("Blackout all outputs (B)")

            FlashButton(model: model)

            VStack(spacing: 6) {
                BarSlider("Master", value: model.binding(\.fx.brightness), range: 0...2, defaultValue: 1,
                          format: BarSlider.percent)
                    .frame(height: 24)
                BarSlider("Hue shift", value: model.binding(\.fx.hueShift), range: 0...1, defaultValue: 0,
                          format: { "\(Int(($0 * 360).rounded()))°" })
                    .frame(height: 24)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct FlashButton: View {
    let model: AppModel
    @State private var pressedAt: Date?

    var body: some View {
        Button {
            model.flash()
            pressedAt = Date()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "bolt.fill")
                KeyCapLabel(title: "Flash", key: "F")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ChipButtonStyle(color: pressedAt == nil ? Theme.hot : .white, isOn: true, height: 54, fontSize: 13, fill: true))
        .task(id: pressedAt) {
            guard pressedAt != nil else { return }
            try? await Task.sleep(for: .milliseconds(160))
            pressedAt = nil
        }
        .help("Momentary white flash (F) — still limited by the strobe limiter")
    }
}
