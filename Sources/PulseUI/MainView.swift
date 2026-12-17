import SwiftUI
import PulseCore

/// The PulseDeck control surface.
public struct MainView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            AudioBanner(meter: model.meter)
            GeometryReader { geo in
                let rightWidth = min(max(geo.size.width * 0.29, 400), 600)
                Group {
                    if model.stageEditorOpen {
                        StageEditorView(model: model)
                    } else {
                        HStack(alignment: .top, spacing: 10) {
                            CenterColumn(model: model)
                            RightColumn(model: model)
                                .frame(width: rightWidth)
                        }
                    }
                }
                .padding(10)
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1280, minHeight: 800)
        .navigationTitle(model.windowTitle)
        .background(WindowReader { model.controlWindow = $0 })
        .onAppear { model.bootstrap() }
        .alert("PulseDeck", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

// MARK: - Centre: grid + inspector

private struct CenterColumn: View {
    let model: AppModel

    var body: some View {
        GeometryReader { geo in
            let headerWidth: CGFloat = geo.size.width > 1500 ? 184 : 156
            let pad: CGFloat = 10
            let sp = ClipGridView.spacing
            let cellW = max(56, (geo.size.width - 2 * pad - headerWidth - sp * CGFloat(Show.columnCount)) / CGFloat(Show.columnCount))
            // 16:9 cells, but never let the grid eat more than ~58% of the height.
            let maxGridH = geo.size.height * 0.58
            let maxCellH = (maxGridH - 2 * pad - 34 - sp * CGFloat(Show.layerCount)) / CGFloat(Show.layerCount)
            let cellH = max(58, min(cellW * 9 / 16, maxCellH))
            VStack(spacing: 10) {
                ClipGridView(model: model, headerWidth: headerWidth, cellSize: CGSize(width: cellW, height: cellH))
                    .padding(pad)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.corner + 2, style: .continuous)
                            .fill(Theme.panel)
                            .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                    )
                    .overlay(RoundedRectangle(cornerRadius: Theme.corner + 2, style: .continuous).strokeBorder(Theme.stroke))
                InspectorView(model: model)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Right column

private struct RightColumn: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            PreviewPanel(model: model)
            MasterStrip(model: model)
            PillPicker(options: RightPanelTab.allCases.map { ($0, $0.title) }, selection: $model.rightTab, height: 28)
            ScrollView(.vertical) {
                Group {
                    switch model.rightTab {
                    case .fx: FXPanel(model: model)
                    case .looks: LooksPanel(model: model)
                    case .autoVJ: AutoVJPanel(model: model)
                    case .screens: ScreensPanel(model: model)
                    case .system: SystemPanel(model: model)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
        }
    }
}

/// Reports the hosting NSWindow (used to keep fullscreen outputs off the control display).
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = WindowReportingView()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowReportingView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
