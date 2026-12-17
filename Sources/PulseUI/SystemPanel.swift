import SwiftUI
import PulseCore

/// Safety (strobe limiter) + song dynamics + audio startup.
struct SystemPanel: View {
    let model: AppModel

    var body: some View {
        let safety = model.show.safety
        VStack(alignment: .leading, spacing: 10) {
            Panel("Safety", systemImage: "exclamationmark.shield") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ChipToggle(title: safety.strobeLimiterEnabled ? "Strobe limiter ON" : "Strobe limiter OFF",
                                   isOn: model.binding(\.safety.strobeLimiterEnabled), color: Theme.green,
                                   systemImage: safety.strobeLimiterEnabled ? "checkmark.shield.fill" : "shield.slash")
                        Spacer()
                    }
                    BarSlider("Max flashes / sec", value: model.binding(\.safety.maxFlashesPerSecond), range: 0.5...10, defaultValue: 3,
                              color: Theme.green, format: { String(format: "%.1f", $0) })
                        .opacity(safety.strobeLimiterEnabled ? 1 : 0.4)
                    let bpm = model.audio.frames.latest().bpm
                    let limited = Playback.limitedFlashesPerBeat(requested: 4, bpm: bpm, safety: safety)
                    Text("Applies to strobe FX, light strobes/blinders/chases, invert, colour flash, drop hits and FLASH. At \(Int(bpm.rounded())) BPM a 1/16 strobe runs at \(rateText(limited)).")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                    if !safety.strobeLimiterEnabled {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.black)
                            Text("Limiter disabled. Fast flashing can trigger seizures in people with photosensitive epilepsy. Keep flashes at or below 3 per second when an audience is present.")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.amber))
                    }
                }
            }

            DynamicsPanel(model: model)

            Panel("Audio startup", systemImage: "power") {
                ChipToggle(title: model.show.audio.autoStart ? "Start audio on launch" : "Manual audio start",
                           isOn: model.binding(\.audio.autoStart), color: Theme.green)
            }
        }
    }

    private func rateText(_ perBeat: Double) -> String {
        if perBeat <= 0 { return "off (too fast)" }
        let bpm = model.audio.frames.latest().bpm
        return String(format: "%.1f flashes/s", perBeat * bpm / 60)
    }
}

/// Quiet-gap / music-stopped reactions (shown in Song dynamics and in the Auto VJ tab).
struct QuietToggles: View {
    let model: AppModel

    var body: some View {
        let d = model.show.dynamics
        VStack(alignment: .leading, spacing: 6) {
            ChipToggle(title: "Stop strobes & flashes when the music goes quiet or stops",
                       isOn: model.binding(\.dynamics.quietStopsFlashes), color: Theme.green, systemImage: "bolt.slash.fill")
            ChipToggle(title: "Black out in the silent gap before a drop", isOn: model.binding(\.dynamics.blackoutGaps),
                       color: Theme.hot, systemImage: "moon.fill")
            ChipToggle(title: "Fade to black when the music stops", isOn: model.binding(\.dynamics.blackoutOnSilence),
                       color: Theme.violet, systemImage: "pause.circle.fill")
            if !d.enabled {
                Text("Song dynamics is off (Safety tab) — turn it on for these to work.")
                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Breakdown / build-up / drop reactions.
private struct DynamicsPanel: View {
    let model: AppModel

    var body: some View {
        let d = model.show.dynamics
        Panel("Song dynamics", systemImage: "waveform.badge.magnifyingglass") {
            ChipToggle(title: d.enabled ? "On" : "Off", isOn: model.binding(\.dynamics.enabled), color: Theme.green, minWidth: 44)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                Text("PulseDeck hears breakdowns, build-ups and drops and reacts: calm in the breakdown, rising tension, a hit on the drop.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                Group {
                    ChipToggle(title: "Stop FX in breakdowns & before drops", isOn: model.binding(\.dynamics.quietFX),
                               color: Theme.violet, systemImage: "moon.zzz")
                    BarSlider("Breakdown brightness", value: model.binding(\.dynamics.breakdownBrightness), range: 0.2...1,
                              defaultValue: 0.65, color: Theme.violet, format: BarSlider.percent)
                    ChipToggle(title: "Ramp up during build-ups", isOn: model.binding(\.dynamics.buildupRamp),
                               color: Theme.amber, systemImage: "chart.line.uptrend.xyaxis")
                    HStack(spacing: 6) {
                        ChipToggle(title: "Hit on the drop", isOn: model.binding(\.dynamics.dropHit), color: Theme.hot,
                                   systemImage: "bolt.fill")
                        PillPicker(options: [(1, "1 bar"), (2, "2 bars"), (4, "4 bars")],
                                   selection: model.binding(\.dynamics.dropBurstBars), color: Theme.hot)
                            .opacity(d.dropHit ? 1 : 0.4)
                    }
                    HStack(spacing: 6) {
                        ChipToggle(title: "Strobe on the drop", isOn: model.binding(\.dynamics.dropStrobe), color: Theme.hot,
                                   systemImage: "light.max")
                        PillPicker(options: [(0.5, "½"), (1.0, "1/beat"), (2.0, "8ths")],
                                   selection: model.binding(\.dynamics.dropStrobeRate), color: Theme.hot)
                            .opacity(d.dropStrobe ? 1 : 0.4)
                    }
                    LabeledPills(label: "Strobe for", options: [(1, "1 bar"), (2, "2 bars"), (4, "4 bars"), (8, "8 bars")],
                                 selection: model.binding(\.dynamics.dropStrobeBars), color: Theme.hot, labelWidth: 58)
                        .opacity(d.dropStrobe ? 1 : 0.4)
                        .disabled(!d.dropStrobe)
                    if d.dropStrobe && d.dropStrobeRate * model.audio.frames.latest().bpm / 60 > Double(model.show.safety.maxFlashesPerSecond)
                        && model.show.safety.strobeLimiterEnabled {
                        Text("At this BPM the strobe limiter slows the drop strobe to stay under \(model.show.safety.maxFlashesPerSecond) flashes/s.")
                            .font(.system(size: 10.5)).foregroundStyle(Theme.textFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    QuietToggles(model: model)
                    LabeledPills(label: "On drop", options: DropAction.allCases.map { ($0, $0.displayName) },
                                 selection: model.binding(\.dynamics.dropAction), color: Theme.hot, labelWidth: 58)
                    if model.show.autopilot.enabled && model.show.autopilot.changeOnDrop {
                        Text("Auto VJ is changing clips on drops — this setting is paused while it's on.")
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .opacity(d.enabled ? 1 : 0.45)
                .disabled(!d.enabled)
                SubHeader(title: "Detection (audio)")
                ChipToggle(title: "Hold tempo in breakdowns", isOn: model.binding(\.audio.holdTempoInBreakdowns),
                           color: Theme.green, systemImage: "lock.fill")
                BarSlider("Section sensitivity", value: model.binding(\.audio.sectionSensitivity), range: 0...1, defaultValue: 0.5,
                          color: Theme.green, format: BarSlider.percent)
            }
        }
    }
}
