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

    var body: some View {
        let screen = model.show.screens.first { $0.id == model.previewScreenID }
        let isStage = model.previewScreenID == AppModel.stagePreviewID
        Panel("Preview", systemImage: "play.display") {
            HStack(spacing: 6) {
                if let screen {
                    FPSBadge(meter: model.meter, id: screen.id)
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
                    Text("BLACKOUT")
                        .font(Theme.ui(13, .black)).tracking(2)
                        .foregroundStyle(Theme.red)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(.black.opacity(0.7)))
                        .overlay(Capsule().strokeBorder(Theme.red))
                }
                if screen == nil && !isStage {
                    Text("Add a screen to see a preview").font(Theme.ui(12)).foregroundStyle(Theme.textFaint)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.strokeStrong))
            .frame(maxWidth: .infinity)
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
            Text("\(Int(fps.rounded())) FPS")
                .font(Theme.ui(9.5, .heavy).monospacedDigit())
                .foregroundStyle(fps >= 55 ? Theme.green : Theme.amber)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: Theme.smallCorner).fill(Theme.well))
        }
    }
}

/// BLACKOUT / FLASH / master brightness: always visible under the preview.
struct MasterStrip: View {
    let model: AppModel

    var body: some View {
        let blackout = model.show.fx.blackout
        HStack(spacing: 8) {
            Button { model.toggleBlackout() } label: {
                VStack(spacing: 1) {
                    Image(systemName: blackout ? "moon.fill" : "moon")
                    KeyCapLabel(title: "BLACKOUT", key: "B").font(Theme.ui(11, .black))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ChipButtonStyle(color: Theme.red, isOn: blackout, height: 52, fontSize: 14, fill: true))
            .help("Blackout all outputs (B)")

            FlashButton(model: model)

            VStack(spacing: 6) {
                BarSlider("Master", value: model.binding(\.fx.brightness), range: 0...2, defaultValue: 1, color: Theme.text,
                          format: BarSlider.percent)
                    .frame(height: 23)
                BarSlider("Hue shift", value: model.binding(\.fx.hueShift), range: 0...1, defaultValue: 0, color: Theme.soft,
                          format: { "\(Int(($0 * 360).rounded()))°" })
                    .frame(height: 23)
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
            VStack(spacing: 1) {
                Image(systemName: "bolt.fill")
                KeyCapLabel(title: "FLASH", key: "F").font(Theme.ui(11, .black))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ChipButtonStyle(color: .white, isOn: pressedAt.map { Date().timeIntervalSince($0) < 0.15 } ?? false,
                                     height: 52, fontSize: 14, fill: true))
        .task(id: pressedAt) {
            guard pressedAt != nil else { return }
            try? await Task.sleep(for: .milliseconds(160))
            pressedAt = nil
        }
        .help("Momentary white flash (F) — still limited by the strobe limiter")
    }
}
