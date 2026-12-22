import SwiftUI
import PulseCore

/// Menu bar commands: File (New/Open/Save/Save As), Audio, Perform.
public struct PulseCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About PulseDeck") { AboutView.show() }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Show") { model.confirmNewShow() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Open Show…") { model.presentOpenPanel() }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Show") { model.save() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Save Show As…") { model.presentSavePanel() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }
        CommandMenu("Audio") {
            Button("Start Audio") { model.startAudio() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Stop Audio") { model.stopAudio() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Tap Tempo  (T)") { model.tapTempo() }
            Button("Double Tempo") { model.doubleTempo() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Halve Tempo") { model.halveTempo() }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("Nudge Earlier") { model.nudge(beats: -0.02) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Nudge Later") { model.nudge(beats: 0.02) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Toggle Tempo Lock") { model.toggleLock() }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Resync Downbeat  (Space)") { model.resyncDownbeat() }
        }
        CommandMenu("Perform") {
            Button("Flash  (F)") { model.flash() }
            Button("Toggle Blackout  (B)") { model.toggleBlackout() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Menu("Trigger Column") {
                ForEach(0..<Show.columnCount, id: \.self) { c in
                    Button("Column \(c + 1)  (\(c + 1))") { model.triggerColumn(bank: model.show.visibleBank, slot: c) }
                }
            }
            BankMenu(model: model)
            Button("Clear All Layers") {
                for i in model.show.layers.indices { model.clearLayer(i) }
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            Divider()
            Button("Exit All Fullscreen Outputs") { model.exitAllFullscreen() }
                .keyboardShortcut(".", modifiers: .command)
            Divider()
            Button("Toggle Auto VJ") { model.show.autopilot.enabled.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Auto VJ: Change Now") { model.autopilotStep() }
            Divider()
            Menu("Genre Look → Selected Column") {
                ForEach(GenreLook.all) { look in Button(look.name) { model.applyLook(look, toColumn: model.lookTargetColumn) } }
            }
            Button("Load Genre Bank…") { model.confirmApplyGenreBank() }
            Menu("FX Preset") {
                ForEach(FXPreset.all) { p in Button(p.name) { model.applyFXPreset(p) } }
            }
            Button("Stage Editor") { model.stageEditorOpen.toggle() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button(model.testPattern.isOn ? "Stop Identifying Screens" : "Identify Screens") { model.setIdentifyAll(!model.testPattern.isOn) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Menu("Apply Venue Layout") {
                ForEach(model.venueLayouts) { v in Button(v.name) { model.applyVenueLayout(id: v.id) } }
            }
            .disabled(model.venueLayouts.isEmpty)
            Menu("Add Output") {
                ForEach(ResolutionPreset.all) { p in Button(p.name) { model.addScreen(preset: p); model.rightTab = .screens } }
            }
        }
    }
}

/// Bank and layer items. A view of its own, so it follows the show's banks.
private struct BankMenu: View {
    let model: AppModel

    var body: some View {
        let show = model.show
        Menu("Bank") {
            ForEach(Array(show.banks.enumerated()), id: \.element.id) { i, bank in
                let title = (i == show.visibleBank ? "✓ " : "") + bank.name
                if i < 9 {
                    Button(title) { model.showBank(i) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                } else {
                    Button(title) { model.showBank(i) }
                }
            }
            Divider()
            Button("Next Bank") { model.stepBank(1) }.keyboardShortcut("]", modifiers: .command)
            Button("Previous Bank") { model.stepBank(-1) }.keyboardShortcut("[", modifiers: .command)
            Divider()
            Button("Add Bank") { model.addBank() }.disabled(show.banks.count >= Show.maxBankCount)
            Button("Rename Bank…") { model.promptRenameBank(show.visibleBank) }
            Button("Delete Bank…") { model.confirmRemoveBank(show.visibleBank) }.disabled(show.banks.count < 2)
        }
        Menu("Layers") {
            Button("Add Layer") { model.addLayer() }.disabled(!model.canAddLayer)
            Button("Remove Selected Layer…") { model.confirmRemoveLayer(model.selectedLayer) }.disabled(!model.canRemoveLayer)
        }
    }
}
