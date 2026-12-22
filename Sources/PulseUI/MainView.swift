import SwiftUI
import PulseCore

/// The PulseDeck control surface.
public struct MainView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { geo in
            let layout = ControlLayout(size: geo.size)
            VStack(spacing: 0) {
                TopBar(model: model, style: layout.topBar)
                AudioBanner(meter: model.meter)
                Group {
                    if model.stageEditorOpen {
                        StageEditorView(model: model)
                    } else if layout.isStacked {
                        // Tall and narrow (a portrait monitor): the grid gets the full width.
                        GeometryReader { area in
                            VStack(spacing: 10) {
                                GridPanel(model: model, available: area.size)
                                HStack(alignment: .top, spacing: 10) {
                                    InspectorView(model: model, axis: .vertical)
                                    RightColumn(model: model).frame(width: layout.rightWidth)
                                }
                            }
                        }
                    } else {
                        HStack(alignment: .top, spacing: 10) {
                            CenterColumn(model: model)
                            RightColumn(model: model).frame(width: layout.rightWidth)
                        }
                    }
                }
                .padding(10)
                .frame(maxHeight: .infinity)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .background(GridStage().ignoresSafeArea())
        .font(Theme.ui(13))
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .frame(minWidth: ControlLayout.minimum.width, minHeight: ControlLayout.minimum.height)
        .navigationTitle(model.windowTitle)
        .background(WindowReader { model.controlWindow = $0; Brand.dressWindow($0, model: model) })
        .onAppear { model.bootstrap() }
        .alert("PulseDeck", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

// MARK: - Responsive layout

/// How the control surface arranges itself for a window size. Nothing is ever clipped: as the window narrows the top
/// bar first drops the (decorative) spectrum and then wraps to a second row, the grid and panels shrink, and a
/// portrait window puts the grid on top of the panels.
struct ControlLayout: Equatable {
    static let minimum = CGSize(width: 960, height: 680)

    let size: CGSize

    var isStacked: Bool { size.width < 1180 && size.height >= 1150 }

    var topBar: TopBar.Style {
        if size.width >= 1256 { return .full }
        return size.width >= 1130 ? .noSpectrum : .twoRows
    }

    var rightWidth: CGFloat {
        if isStacked { return max(352, (size.width - 30) * 0.46) }
        return size.width < 1280 ? max(352, size.width * 0.3125) : min(max(size.width * 0.29, 400), 600)
    }
}

// MARK: - Centre: grid + inspector

private struct CenterColumn: View {
    let model: AppModel

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 10) {
                GridPanel(model: model, available: geo.size)
                InspectorView(model: model, axis: .horizontal)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

/// The clip grid, with cells sized to fill `available`.
private struct GridPanel: View {
    let model: AppModel
    let available: CGSize

    var body: some View {
        let headerWidth: CGFloat = available.width > 1500 ? 184 : (available.width > 760 ? 156 : 128)
        let pad: CGFloat = available.width > 700 ? 10 : 8
        let sp = ClipGridView.spacing
        let rows = CGFloat(model.show.layers.count), minCellH: CGFloat = 50
        // 16:9 cells, but never let the grid eat more than ~58% of the height (a little more with extra layers).
        let maxGridH = available.height * (rows > CGFloat(Show.layerCount) ? 0.64 : 0.58)
        let above = 2 * pad + BankBar.height + ClipGridView.columnHeaderHeight + 2 * sp   // everything but the layer rows
        let rowsH = max(maxGridH - above, CGFloat(Show.layerCount) * (minCellH + sp) - sp)
        // Layers that would be too thin scroll instead; leave room for the scroll bar.
        let scrolls = rows * (minCellH + sp) - sp > rowsH
        let width = available.width - 2 * pad - headerWidth - (scrolls ? 12 : 0)
        let cellW = max(40, (width - sp * CGFloat(Show.columnCount)) / CGFloat(Show.columnCount))
        let cellH = max(minCellH, min(max(cellW * 9 / 16, 58), (rowsH + sp) / rows - sp))
        ClipGridView(model: model, headerWidth: headerWidth, cellSize: CGSize(width: cellW, height: cellH), scrollHeight: scrolls ? rowsH : nil)
            .padding(pad)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.stroke))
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
            if model.rightTab == .library {
                LibraryPanel(model: model)   // has its own scrolling grid under a fixed search field
            } else {
            ScrollView(.vertical) {
                Group {
                    switch model.rightTab {
                    case .library: EmptyView()
                    case .fx: FXPanel(model: model)
                    case .looks: LooksPanel(model: model)
                    case .autoVJ: AutoVJPanel(model: model)
                    case .screens: ScreensPanel(model: model)
                    case .phone: PhonePanel(phone: model.phone)
                    case .system:
                        VStack(spacing: 10) {
                            SystemPanel(model: model)
                            TempoSourcePanel(model: model)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
            }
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
