import SwiftUI
import PulseCore

struct TopBar: View {
    enum Style { case full, noSpectrum, twoRows }

    let model: AppModel
    var style: Style = .full

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                AudioSourceBlock(model: model)
                    .frame(width: 256)
                divider
                MeterView<TempoReadoutNSView>(frames: model.audio.frames) { [range = (model.show.audio.bpmMin, model.show.audio.bpmMax)] v in
                    if v.bpmRange != range { v.bpmRange = range }
                }
                .frame(width: 156, height: 80)
                MeterView<BeatLightsNSView>(frames: model.audio.frames)
                    .frame(width: 156, height: 70)
                divider
                if style != .twoRows {
                    TempoControls(model: model, singleRow: false)
                        .fixedSize(horizontal: true, vertical: false)
                    divider
                }
                AutoVJBlock(model: model)
                    .frame(width: 104)
                if style == .noSpectrum {
                    Spacer(minLength: 0)
                } else {
                    divider
                    SpectrumMeter(frames: model.audio.frames)
                        .frame(minWidth: 96, maxWidth: .infinity)
                }
            }
            .frame(height: 88)
            if style == .twoRows {
                TempoControls(model: model, singleRow: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    private var divider: some View {
        Rectangle().fill(Theme.stroke).frame(width: 1).padding(.vertical, 4)
    }
}

// MARK: - Audio source

private struct AudioSourceBlock: View {
    let model: AppModel

    var body: some View {
        let audio = model.show.audio
        let running = model.isAudioRunning
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DarkMenu(title: audio.source.displayName, systemImage: icon(audio.source), width: 150) {
                    ForEach(AudioSourceKind.allCases) { k in
                        Button { model.show.audio.source = k; if k == .inputDevice || k == .microphone { model.refreshInputDevices() } } label: {
                            Label(k.displayName, systemImage: icon(k))
                        }
                    }
                }
                Button {
                    running ? model.stopAudio() : model.startAudio()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: running ? "stop.fill" : "play.fill")
                        Text(running ? "Stop" : "Start")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipButtonStyle(isOn: !running, height: 26, fill: true))
                .help(running ? "Stop audio analysis" : "Start audio analysis")
            }
            sourceDetail(audio)
                .frame(height: 24)
            StatusLine(model: model, meter: model.meter, isMic: audio.source == .microphone)
                .frame(height: 20)
        }
    }

    @ViewBuilder private func sourceDetail(_ audio: AudioSettings) -> some View {
        switch audio.source {
        case .processTap, .screenCapture:
            PillPicker(options: TapTarget.allCases.map { ($0, $0 == .spotify ? "Spotify only" : "All system") },
                       selection: model.binding(\.audio.tapTarget))
        case .inputDevice:
            HStack(spacing: 6) {
                let name = model.inputDevices.first { $0.id == audio.inputDeviceUID }?.name
                    ?? (audio.inputDeviceUID == nil ? "Default input" : "Unavailable device")
                DarkMenu(title: name, systemImage: "cable.connector", width: 218) {
                    Button("Default input") { model.show.audio.inputDeviceUID = nil }
                    Divider()
                    ForEach(model.inputDevices) { d in
                        Button("\(d.name)  (\(d.inputChannels) ch)") { model.show.audio.inputDeviceUID = d.id }
                    }
                }
                Button { model.refreshInputDevices() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(ChipButtonStyle(height: 24))
                    .help("Refresh input devices")
            }
        case .microphone:
            MicControls(model: model)
        case .file:
            HStack(spacing: 6) {
                Button { model.chooseAudioFile() } label: { Label("Choose…", systemImage: "folder") }
                    .buttonStyle(ChipButtonStyle(height: 24))
                Text(audio.file?.fileName ?? "No file chosen")
                    .font(Theme.ui(11, .medium))
                    .foregroundStyle(audio.file == nil ? Theme.textDim : Theme.text)
                    .lineLimit(1).truncationMode(.middle)
            }
        case .testBeat:
            HStack(spacing: 6) {
                Text("Test BPM").font(Theme.label).foregroundStyle(Theme.textDim)
                TextField("BPM", value: model.binding(\.audio.testBPM), format: .number.precision(.fractionLength(0...1)))
                    .darkField()
                    .frame(width: 64)
                Stepper("", value: model.binding(\.audio.testBPM), in: 40...300, step: 1).labelsHidden()
            }
        }
    }

    private func icon(_ k: AudioSourceKind) -> String {
        switch k {
        case .processTap: "app.badge"
        case .screenCapture: "rectangle.dashed.badge.record"
        case .inputDevice: "cable.connector"
        case .microphone: "mic.fill"
        case .file: "doc.richtext"
        case .testBeat: "metronome.fill"
        }
    }
}

/// What the engine hears, and where the tempo comes from (opens the tempo source settings).
private struct StatusLine: View {
    let model: AppModel
    let meter: MeterModel
    /// A room always has some signal: say "No music" instead.
    var isMic = false
    @State private var showTempoSource = false

    var body: some View {
        let st = meter.status
        let silent = st.state == .running && !meter.hasSignal
        let tempo = meter.tempoSource.shortLabel
        HStack(spacing: 6) {
            Circle().fill(silent ? Theme.amber : color(st.state)).frame(width: 7, height: 7)
            Text(silent ? (isMic ? "No music" : "No signal") : label(st))
                .font(Theme.ui(11, .medium))
                .foregroundStyle(silent ? Theme.amber : Theme.textBody)
                .lineLimit(1)
                .help(label(st))
            Spacer(minLength: 0)
            Button { showTempoSource = true } label: {
                HStack(spacing: 4) {
                    Text(tempo ?? "Tempo: audio")
                    Image(systemName: "chevron.down").font(Theme.ui(8, .semibold))
                }
            }
            .buttonStyle(ChipButtonStyle(color: meter.tempoSource.clock == .following ? Theme.hot : Theme.amber, isOn: tempo != nil,
                                         height: 20, fontSize: 11))
            .layoutPriority(1)
            .help("Tempo source: the audio, Ableton Link, or PRO DJ LINK players on the network")
            .popover(isPresented: $showTempoSource, arrowEdge: .bottom) {
                TempoSourcePanel(model: model).frame(width: 360).background(Theme.panel)
            }
        }
    }

    private func label(_ st: AudioStatus) -> String {
        // "Spotify (process tap)" → "Spotify"; the menu above already says how it is captured.
        let name = st.sourceName.components(separatedBy: " (").first ?? st.sourceName
        let src = name.isEmpty ? "" : ", \(name)"
        switch st.state {
        case .stopped: return "Stopped" + src
        case .starting: return "Starting" + src
        case .running:
            let sr = st.sampleRate > 0 ? String(format: ", %.0f kHz", st.sampleRate / 1000) : ""
            return "Running" + src + sr
        case .failed: return "Failed" + src
        }
    }

    private func color(_ s: AudioStatus.State) -> Color {
        switch s {
        case .stopped: Theme.textDim
        case .starting: Theme.amber
        case .running: Theme.green
        case .failed: Theme.red
        }
    }
}

// MARK: - Tempo controls

private struct TempoControls: View {
    let model: AppModel
    @State private var customRange = false

    /// One wide row instead of two stacked ones (the top bar's narrow form).
    let singleRow: Bool

    var body: some View {
        Group {
            if singleRow {
                HStack(spacing: 10) { buttons; settings }
            } else {
                VStack(alignment: .leading, spacing: 7) { buttons; settings }
            }
        }
        .popover(isPresented: $customRange, arrowEdge: .bottom) { customRangeEditor }
    }

    private var buttons: some View {
        HStack(spacing: 5) {
            Button { model.tapTempo() } label: { KeyCapLabel(title: "Tap", key: "T") }
                .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: true, minWidth: 54, height: 30, fontSize: 13))
                .help("Tap tempo (T) — each tap also sets the downbeat")
            Button("×2") { model.doubleTempo() }.buttonStyle(ChipButtonStyle(minWidth: 34, height: 30)).help("Double tempo")
            Button("×½") { model.halveTempo() }.buttonStyle(ChipButtonStyle(minWidth: 34, height: 30)).help("Halve tempo")
            Button { model.nudge(beats: -0.02) } label: { Image(systemName: "backward.fill") }
                .buttonStyle(ChipButtonStyle(minWidth: 30, height: 30)).help("Nudge phase earlier")
            Button { model.nudge(beats: 0.02) } label: { Image(systemName: "forward.fill") }
                .buttonStyle(ChipButtonStyle(minWidth: 30, height: 30)).help("Nudge phase later")
            LockButton(model: model)
            Button { model.resyncDownbeat() } label: { KeyCapLabel(title: "1", key: "Space") }
                .buttonStyle(ChipButtonStyle(color: Theme.hot, isOn: true, minWidth: 34, height: 30, fontSize: 14))
                .help("Resync downbeat — make the nearest beat the “1” (Space)")
        }
    }

    private var settings: some View {
        HStack(spacing: 6) {
            BarSlider("Latency", value: model.binding(\.audio.latencyMs), range: -200...500, defaultValue: 0,
                      bipolar: true, height: 26, format: { "\(Int($0.rounded())) ms" })
                .frame(minWidth: 184, maxWidth: singleRow ? .infinity : 184)
            rangeMenu
        }
    }

    private static let ranges: [(String, Double, Double)] = [
        ("80–160", 80, 160), ("120–200 DnB", 120, 200), ("140–185 Hardstyle", 140, 185), ("60–120", 60, 120),
    ]

    private var rangeMenu: some View {
        let a = model.show.audio
        let current = Self.ranges.first { $0.1 == a.bpmMin && $0.2 == a.bpmMax }?.0 ?? "\(Int(a.bpmMin))–\(Int(a.bpmMax))"
        return DarkMenu(title: current, systemImage: "arrow.left.and.right", width: 132) {
            ForEach(Self.ranges, id: \.0) { r in
                Button(r.0 + " BPM") { model.show.audio.bpmMin = r.1; model.show.audio.bpmMax = r.2 }
            }
            Divider()
            Button("Custom…") { customRange = true }
        }
        .help("Tempo search range")
    }

    private var customRangeEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Custom BPM range").font(Theme.panelTitle)
            HStack {
                TextField("Min", value: model.binding(\.audio.bpmMin), format: .number).darkField().frame(width: 70)
                Text("–")
                TextField("Max", value: model.binding(\.audio.bpmMax), format: .number).darkField().frame(width: 70)
                Text("BPM").foregroundStyle(Theme.textDim)
            }
            if model.show.audio.bpmMin >= model.show.audio.bpmMax {
                Text("Min must be lower than max").font(Theme.caption).foregroundStyle(Theme.red)
            }
            HStack {
                Spacer()
                Button("Done") { fixRange(); customRange = false }.buttonStyle(ChipButtonStyle(isOn: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    private func fixRange() {
        var a = model.show.audio
        a.bpmMin = min(max(a.bpmMin, 30), 299)
        a.bpmMax = min(max(a.bpmMax, a.bpmMin + 1), 300)
        model.show.audio = a
    }
}

private struct LockButton: View {
    let model: AppModel
    var body: some View {
        let locked = model.meter.locked
        Button { model.toggleLock() } label: {
            HStack(spacing: 3) {
                Image(systemName: locked ? "lock.fill" : "lock.open")
                Text("Lock")
            }
        }
        .buttonStyle(ChipButtonStyle(color: Theme.amber, isOn: locked, minWidth: 62, height: 30))
        .help("Lock the tempo (ignore detection)")
        .accessibilityAddTraits(locked ? .isSelected : [])
    }
}

// MARK: - Spectrum

struct SpectrumMeter: View {
    let frames: AudioFrameBus

    var body: some View {
        MeterView<SpectrumNSView>(frames: frames)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.well))
    }
}

// MARK: - Banner

struct AudioBanner: View {
    let meter: MeterModel

    var body: some View {
        let st = meter.status
        if st.message != nil || st.permissionPane != nil {
            HStack(spacing: 10) {
                Image(systemName: st.permissionPane != nil ? "hand.raised.fill" : (st.state == .failed ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                    .font(Theme.ui(15, .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    // While running, a pane only means "nothing heard": the music may simply be paused.
                    Text(st.state == .running ? "No audio coming in" : (st.permissionPane != nil ? "Permission needed" : (st.state == .failed ? "Audio problem" : "Audio")))
                        .font(Theme.ui(12.5, .semibold))
                    Text(st.message ?? "PulseDeck needs access to \(st.permissionPane?.title ?? "audio") to hear the music.")
                        .font(Theme.ui(12.5, .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let pane = st.permissionPane {
                    Button { pane.open() } label: {
                        Label("Open settings", systemImage: "gearshape.fill")
                    }
                    .buttonStyle(ChipButtonStyle(height: 28))
                    .fixedSize()
                    .help("Opens \(pane.title)")
                }
            }
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(st.state == .failed || st.permissionPane != nil ? Theme.amber : Theme.accent)
        }
    }
}

// MARK: - Auto VJ + fullscreen escape

private struct AutoVJBlock: View {
    let model: AppModel

    var body: some View {
        let on = model.show.autopilot.enabled
        VStack(spacing: 6) {
            if model.anyFullscreen {
                Button { model.exitAllFullscreen() } label: {
                    Text("Exit fullscreen").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChipButtonStyle(color: Theme.hot, isOn: true, height: 34, fill: true))
                .help("Leave fullscreen on every output (Esc or ⌘.)")
            }
            Button { model.show.autopilot.enabled.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("Auto VJ")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ChipButtonStyle(color: Theme.accent, isOn: on, height: model.anyFullscreen ? 26 : 34, fontSize: 12, fill: true))
            .help("Auto VJ rotates the clips, FX and layers you pre-selected (Auto VJ tab)")
            if !model.anyFullscreen {
                Text(countdown)
                    .font(Theme.ui(11, .semibold))
                    .foregroundStyle(on ? Theme.textBody : Theme.textDim)
                    .lineLimit(1)
                    .onTapGesture { model.rightTab = .autoVJ }
            }
        }
    }

    private var countdown: String {
        guard model.show.autopilot.enabled else { return "Set up" }
        guard let n = model.autoVJBarsToNextChange else { return "On" }
        return n <= 1 ? "Changes next bar" : "Change in \(n) bars"
    }
}
