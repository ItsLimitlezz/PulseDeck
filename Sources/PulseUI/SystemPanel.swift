import SwiftUI
import PulseCore

/// Safety (strobe limiter) + song dynamics + audio startup.
struct SystemPanel: View {
    let model: AppModel

    var body: some View {
        let safety = model.show.safety
        VStack(alignment: .leading, spacing: 10) {
            Panel(safety.strobeLimiterEnabled ? "Safety" : "Safety, limiter off", systemImage: "exclamationmark.shield",
                  tone: safety.strobeLimiterEnabled ? .accent : .warning) {
                VStack(alignment: .leading, spacing: 8) {
                    SwitchRow(title: "Strobe limiter", isOn: model.binding(\.safety.strobeLimiterEnabled), color: Theme.green)
                    BarSlider("Max flashes per second", value: model.binding(\.safety.maxFlashesPerSecond), range: 0.5...10, defaultValue: 3,
                              format: { String(format: "%.1f", $0) })
                        .opacity(safety.strobeLimiterEnabled ? 1 : 0.4)
                    let bpm = model.audio.frames.latest().bpm
                    let limited = Playback.limitedFlashesPerBeat(requested: 4, bpm: bpm, safety: safety)
                    Text("Applies to strobe FX, light strobes/blinders/chases, invert, colour flash, drop hits and Flash. At \(Int(bpm.rounded())) BPM a 1/16 strobe runs at \(rateText(limited)).")
                        .font(Theme.caption).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    if !safety.strobeLimiterEnabled {
                        NoticeBlock(text: "The limiter is off. Fast flashing can trigger seizures in people with photosensitive epilepsy. Keep flashes at or below 3 per second when an audience is present.")
                    }
                }
            }

            DynamicsPanel(model: model)

            Panel("Audio startup", systemImage: "power", tone: .accent) {
                SwitchRow(title: "Start audio on launch", isOn: model.binding(\.audio.autoStart))
            }
        }
    }

    private func rateText(_ perBeat: Double) -> String {
        if perBeat <= 0 { return "off (too fast)" }
        let bpm = model.audio.frames.latest().bpm
        return String(format: "%.1f flashes per second", perBeat * bpm / 60)
    }
}

/// Quiet-gap / music-stopped reactions (shown in Song dynamics and in the Auto VJ tab).
struct QuietToggles: View {
    let model: AppModel

    var body: some View {
        let d = model.show.dynamics
        VStack(alignment: .leading, spacing: 6) {
            SwitchRow(title: "Stop strobes and flashes when the music goes quiet or stops", isOn: model.binding(\.dynamics.quietStopsFlashes))
            SwitchRow(title: "Black out in the silent gap before a drop", isOn: model.binding(\.dynamics.blackoutGaps), color: Theme.hot)
            SwitchRow(title: "Fade to black when the music stops", isOn: model.binding(\.dynamics.blackoutOnSilence))
            if !d.enabled {
                NoticeBlock(text: "Song dynamics is off. Turn it on in the Safety tab for these to work.")
            }
        }
    }
}

/// Breakdown / build-up / drop reactions.
private struct DynamicsPanel: View {
    let model: AppModel

    var body: some View {
        let d = model.show.dynamics
        Panel("Song dynamics", systemImage: "waveform.badge.magnifyingglass", tone: d.enabled ? .hot : .plain) {
            VStack(alignment: .leading, spacing: 8) {
                SwitchRow(title: "React to the song", isOn: model.binding(\.dynamics.enabled), color: Theme.hot)
                Text("PulseDeck hears breakdowns, build-ups and drops and reacts: calm in the breakdown, rising tension, a hit on the drop.")
                    .font(Theme.caption).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                Group {
                    SubHeader(title: "Breakdowns and build-ups")
                    SwitchRow(title: "Stop FX in breakdowns and before drops", isOn: model.binding(\.dynamics.quietFX))
                    BarSlider("Breakdown brightness", value: model.binding(\.dynamics.breakdownBrightness), range: 0.2...1,
                              defaultValue: 0.65, format: BarSlider.percent)
                    SwitchRow(title: "Ramp up during build-ups", isOn: model.binding(\.dynamics.buildupRamp))
                    SubHeader(title: "On the drop")
                    SwitchRow(title: "Hit on the drop", isOn: model.binding(\.dynamics.dropHit), color: Theme.hot)
                    LabeledPills(label: "Hit for", options: [(1, "1 bar"), (2, "2 bars"), (4, "4 bars")],
                                 selection: model.binding(\.dynamics.dropBurstBars), color: Theme.hot, labelWidth: 62)
                        .opacity(d.dropHit ? 1 : 0.4)
                    SwitchRow(title: "Strobe on the drop", isOn: model.binding(\.dynamics.dropStrobe), color: Theme.hot)
                    LabeledPills(label: "Rate", options: [(0.5, "½"), (1.0, "1 per beat"), (2.0, "8ths")],
                                 selection: model.binding(\.dynamics.dropStrobeRate), color: Theme.hot, labelWidth: 62)
                        .opacity(d.dropStrobe ? 1 : 0.4)
                    LabeledPills(label: "Strobe for", options: [(1, "1 bar"), (2, "2 bars"), (4, "4 bars"), (8, "8 bars")],
                                 selection: model.binding(\.dynamics.dropStrobeBars), color: Theme.hot, labelWidth: 62)
                        .opacity(d.dropStrobe ? 1 : 0.4)
                        .disabled(!d.dropStrobe)
                    if d.dropStrobe && d.dropStrobeRate * model.audio.frames.latest().bpm / 60 > Double(model.show.safety.maxFlashesPerSecond)
                        && model.show.safety.strobeLimiterEnabled {
                        Text("At this BPM the strobe limiter slows the drop strobe to stay under \(model.show.safety.maxFlashesPerSecond) flashes per second.")
                            .font(Theme.caption).foregroundStyle(Theme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledPills(label: "Column", options: DropAction.allCases.map { ($0, $0.displayName) },
                                 selection: model.binding(\.dynamics.dropAction), color: Theme.hot, labelWidth: 62)
                    if model.show.autopilot.enabled && model.show.autopilot.changeOnDrop {
                        NoticeBlock(text: "Auto VJ is changing clips on drops, so this setting is paused.")
                    }
                    SubHeader(title: "Gaps and stops")
                    QuietToggles(model: model)
                }
                .opacity(d.enabled ? 1 : 0.45)
                .disabled(!d.enabled)
                SubHeader(title: "Detection")
                SwitchRow(title: "Hold the tempo in breakdowns", isOn: model.binding(\.audio.holdTempoInBreakdowns))
                BarSlider("Section sensitivity", value: model.binding(\.audio.sectionSensitivity), range: 0...1, defaultValue: 0.5,
                          format: BarSlider.percent)
            }
        }
    }
}
