import SwiftUI
import AppKit
import PulseCore

/// The microphone row of the audio source block: device, level meter, gain.
struct MicControls: View {
    let model: AppModel
    @State private var showGain = false

    var body: some View {
        let audio = model.show.audio
        HStack(spacing: 6) {
            DarkMenu(title: deviceName(audio), systemImage: "mic.fill", width: 128) {
                Button("Automatic (built-in mic)") { model.show.audio.micDeviceUID = nil }
                Divider()
                ForEach(model.inputDevices) { d in
                    Button(d.name) { model.show.audio.micDeviceUID = d.id }
                }
                Divider()
                Button("Refresh list") { model.refreshInputDevices() }
            }
            .help("Microphone. Automatic uses the Mac's own mic, or the default input if it has none")
            MeterView<MicLevelNSView>(frames: model.audio.frames)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .help("Microphone level. The end turns red when the input clips")
            Button { showGain = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(ChipButtonStyle(height: 24))
                .help("Microphone gain")
                .accessibilityLabel("Microphone gain")
                .popover(isPresented: $showGain, arrowEdge: .bottom) { MicGainEditor(model: model) }
        }
    }

    private func deviceName(_ audio: AudioSettings) -> String {
        guard let uid = audio.micDeviceUID else { return "Automatic" }
        return model.inputDevices.first { $0.id == uid }?.name ?? "Unavailable"
    }
}

private struct MicGainEditor: View {
    let model: AppModel

    var body: some View {
        let auto = model.show.audio.micAutoGain
        VStack(alignment: .leading, spacing: 10) {
            Text("Microphone gain")
                .font(Theme.ui(13, .bold))
                .foregroundStyle(Theme.text)
            MeterView<MicLevelNSView>(frames: model.audio.frames)
                .frame(height: 24)
            HStack(spacing: 6) {
                BarSlider("Gain", value: model.binding(\.audio.micGainDb), range: -20...40, defaultValue: 0,
                          bipolar: true, height: 26, format: { String(format: "%+.0f dB", $0) })
                    .disabled(auto)
                    .opacity(auto ? 0.4 : 1)
                ChipToggle(title: "Auto", isOn: model.binding(\.audio.micAutoGain))
                    .help("Follow the music level slowly. The beat detection does not depend on it")
            }
            // Only while the popover is open; the values change slowly.
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let f = model.audio.frames.latest()
                let clipped = MicLevelNSView.isClipping(f, HostClock.now())
                Text(hint(clipped: clipped, auto: auto, gainDb: f.inputGainDb))
                    .font(Theme.ui(11, .medium))
                    .foregroundStyle(clipped ? Theme.red : Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            }
        }
        .padding(14)
        .frame(width: 280)
        .background(Theme.panel)
    }

    private func hint(clipped: Bool, auto: Bool, gainDb: Float) -> String {
        if clipped {
            return "The input is clipping. Lower its input volume in System Settings › Sound, or move the mic away from the speakers."
        }
        if auto { return String(format: "Auto gain is at %+.0f dB.", gainDb) }
        return "Raise the gain if quiet music is not picked up."
    }
}

/// Horizontal level bar, −60...0 dBFS after gain, with a clip lamp at the end.
final class MicLevelNSView: DisplayLinkedView {
    static let floorDb: Float = -60
    /// Seconds the clip lamp stays on.
    static let clipHold = 1.5
    private var lastKey = ""

    override var maxFPS: Float { 30 }

    static func isClipping(_ f: AudioFrame, _ now: Double) -> Bool {
        f.inputClipTime > 0 && now - f.inputClipTime < clipHold
    }

    private func fraction(_ f: AudioFrame) -> CGFloat {
        CGFloat(min(1, max(0, 1 - f.inputPeakDb / Self.floorDb)))
    }

    override func shouldRedraw() -> Bool {
        let f = frame0
        let key = "\(Int(fraction(f) * bounds.width))|\(Self.isClipping(f, HostClock.now()))"
        defer { lastKey = key }
        return key != lastKey
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let f = frame0
        let lampWidth: CGFloat = 6, gap: CGFloat = 3, barHeight: CGFloat = 8
        let y = (bounds.height - barHeight) / 2
        let bar = CGRect(x: 0, y: y, width: max(0, bounds.width - lampWidth - gap), height: barHeight)
        ctx.setFillColor(MeterColors.well.cgColor)
        ctx.fill(bar)
        let level = fraction(f)
        // Amber from −6 dBFS: close to the top, still fine.
        let color = f.inputPeakDb > -6 ? MeterColors.amber : MeterColors.green
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * level, height: bar.height))
        ctx.setStrokeColor(MeterColors.stroke.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(bar.insetBy(dx: 0.5, dy: 0.5))
        let lamp = CGRect(x: bounds.width - lampWidth, y: y, width: lampWidth, height: barHeight)
        ctx.setFillColor(Self.isClipping(f, HostClock.now()) ? MeterColors.red.cgColor : MeterColors.well.cgColor)
        ctx.fill(lamp)
        ctx.stroke(lamp.insetBy(dx: 0.5, dy: 0.5))
    }
}
