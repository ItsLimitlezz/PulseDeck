import SwiftUI
import UniformTypeIdentifiers
import PulseCore

/// Bank tabs above the clip grid. Clicking one only changes what the grid shows.
struct BankBar: View {
    let model: AppModel

    static let height: CGFloat = 26

    var body: some View {
        let show = model.show
        let live = Set(model.play.effectiveColumns.compactMap { $0.map(Bank.index(ofColumn:)) })
        HStack(spacing: 6) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(Array(show.banks.enumerated()), id: \.element.id) { i, bank in
                            BankTab(model: model, index: i, name: bank.name, isVisible: i == show.visibleBank, isLive: live.contains(i))
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: show.visibleBank) { _, i in
                    if model.show.banks.indices.contains(i) { scroller.scrollTo(model.show.banks[i].id) }
                }
            }
            Button { model.addBank() } label: { Image(systemName: "plus") }
                .buttonStyle(ChipButtonStyle(height: Self.height))
                .disabled(show.banks.count >= Show.maxBankCount)
                .help("Add a bank of \(Show.columnCount) columns")
                .accessibilityLabel("Add bank")
        }
        .frame(height: Self.height)
    }
}

private struct BankTab: View {
    let model: AppModel
    let index: Int
    let name: String
    let isVisible: Bool
    let isLive: Bool
    @State private var dropTargeted = false

    var body: some View {
        Button { model.showBank(index) } label: {
            HStack(spacing: 5) {
                if isLive {
                    // Magenta: something in this bank is on the screens, also when another bank is shown.
                    Image(systemName: "play.fill")
                        .font(Theme.ui(9, .semibold))
                        .foregroundStyle(isVisible ? Theme.onAccent : Theme.hotText)
                        .accessibilityLabel("Playing")
                }
                Text(name)
            }
        }
        .buttonStyle(ChipButtonStyle(isOn: isVisible, minWidth: 44, height: BankBar.height))
        .overlay {
            if dropTargeted { RoundedRectangle(cornerRadius: Theme.smallCorner).strokeBorder(Theme.accent, lineWidth: 2) }
        }
        // Hold a dragged clip over a tab to open that bank, then drop it on a cell.
        .onDrop(of: [.fileURL, .plainText], isTargeted: $dropTargeted) { _ in false }
        .task(id: dropTargeted) {
            guard dropTargeted, (try? await Task.sleep(for: .milliseconds(450))) != nil else { return }
            model.showBank(index)
        }
        .rightClickMenu {
            let model = self.model, index = self.index
            return [
                .action("Rename bank…", symbol: "pencil") { model.promptRenameBank(index) },
                .action("Add bank", symbol: "plus", enabled: model.show.banks.count < Show.maxBankCount) { model.addBank() },
                .separator,
                .action("Delete bank…", symbol: "trash", destructive: true, enabled: model.show.banks.count > 1) {
                    model.confirmRemoveBank(index)
                },
            ]
        }
        .help("Show \(name)\(index < 9 ? " (⌘\(index + 1))" : ""). What is playing does not change. Right-click to rename or delete.")
    }
}

/// On/off chips for every layer of the show (screen masks, Auto VJ pool). Wraps when there are many.
struct LayerChips: View {
    let count: Int
    var color: Color = Theme.accent
    let isOn: (Int) -> Bool
    let onChange: (Int, Bool) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                ChipToggle(title: "L\(i + 1)", isOn: Binding(get: { isOn(i) }, set: { onChange(i, $0) }), color: color, minWidth: 40)
            }
        }
    }
}
