import SwiftUI
import PulseCore

/// Where tempo and beat come from: audio analysis or (experimental) PRO DJ LINK players on the network.
/// Opened from the status line under the audio source.
struct TempoSourcePanel: View {
    let model: AppModel

    var body: some View {
        let external = model.show.audio.tempoSource != .audio
        Panel("Tempo source", systemImage: "metronome", tone: .accent) {
            if external { Text("Experimental").font(Theme.label).foregroundStyle(Theme.onAccent) }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                PillPicker(options: [(TempoSourceKind.audio, "Audio"), (.proDJLink, "PRO DJ LINK (experimental)")],
                           selection: model.binding(\.audio.tempoSource))
                if external {
                    ProDJLinkDetail(model: model, meter: model.meter)
                } else {
                    note("PulseDeck finds the tempo by listening to the audio source.")
                }
            }
        }
    }
}

@MainActor private func note(_ text: String) -> some View {
    Text(text)
        .font(Theme.caption)
        .foregroundStyle(Theme.textDim)
        .fixedSize(horizontal: false, vertical: true)
}

private struct ProDJLinkDetail: View {
    let model: AppModel
    let meter: MeterModel

    var body: some View {
        let status = meter.tempoSource
        VStack(alignment: .leading, spacing: 8) {
            // Magenta while a player drives the tempo; amber or red when it does not.
            Text(status.summary)
                .font(Theme.ui(12, .semibold))
                .foregroundStyle(Theme.onAccent)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(status.color))
            if let message = status.message {
                Text(message)
                    .font(Theme.caption)
                    .foregroundStyle(status.failed ? Theme.amber : Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let pane = status.permissionPane {
                Button { pane.open() } label: { Label("Open settings", systemImage: "gearshape") }
                    .buttonStyle(ChipButtonStyle())
                    .help("Opens \(pane.title)")
            }
            if !status.failed {
                FieldRow(label: "Follow", labelWidth: 48) { followMenu(status) }
                if !status.players.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(status.players) { PlayerRow(player: $0, followed: $0.id == status.followedID) }
                    }
                }
            }
            note("Listens only and sends nothing. Players don't broadcast who the tempo master is, so Automatic picks the player that is on air, then the one at the mixer's tempo. Bands, kick and song sections still come from the audio source.")
        }
    }

    private func followMenu(_ status: TempoSourceStatus) -> some View {
        let picked = model.show.audio.proDJLinkPlayer
        let found = Dictionary(uniqueKeysWithValues: status.players.map { ($0.id, $0.name) })
        return DarkMenu(title: picked.map { "Player \($0)" } ?? "Automatic", flexible: true) {
            Button("Automatic") { model.show.audio.proDJLinkPlayer = nil }
            Divider()
            ForEach(1...6, id: \.self) { n in
                Button(found[n].map { "Player \(n)  (\($0))" } ?? "Player \(n)") { model.show.audio.proDJLinkPlayer = n }
            }
        }
    }
}

private struct PlayerRow: View {
    let player: TempoPlayer
    let followed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(Theme.ui(11, .semibold))
                .foregroundStyle(followed ? Theme.onAccent : Theme.textDim)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.ui(12, .semibold)).foregroundStyle(followed ? Theme.onAccent : Theme.text)
                Text(player.name).font(Theme.caption).foregroundStyle(followed ? Theme.onAccent : Theme.textDim)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if player.role == .player {
                Text(player.isPlaying ? "Playing" : "No beats").font(Theme.caption)
                    .foregroundStyle(followed ? Theme.onAccent : (player.isPlaying ? Theme.text : Theme.textDim))
                if player.onAir == true { Badge(text: "On air", color: followed ? Theme.hotText : Theme.hot, dot: true, inverted: followed) }
            }
            Text(player.bpm.map { String(format: "%.2f", $0) } ?? "–")
                .font(Theme.mono(11))
                .foregroundStyle(followed ? Theme.onAccent : (player.isPlaying ? Theme.text : Theme.textDim))
                .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(followed ? Theme.accent : Theme.panelRaised))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(followed ? "\(title), followed" : title)
    }

    private var title: String {
        switch player.role {
        case .player: "Player \(player.id)"
        case .mixer: "Mixer"
        case .other: "Device \(player.id)"
        }
    }

    private var icon: String {
        switch player.role {
        case .player: followed ? "checkmark.circle.fill" : "opticaldisc"
        case .mixer: "slider.vertical.3"
        case .other: "laptopcomputer"
        }
    }
}

extension TempoSourceStatus {
    var color: Color {
        if failed { return Theme.red }
        switch clock {
        case .following: return Theme.hot
        case .holding, .locked, .searching: return Theme.amber
        case .off: return Theme.soft
        }
    }

    /// One line saying what drives the visuals right now.
    var summary: String {
        if failed { return "Not connected. Tempo comes from audio" }
        let who = followedID.map { "Player \($0)" } ?? "player"
        switch clock {
        case .following: return "Following \(who)" + (followReason.map { " (\($0))" } ?? "")
        case .holding: return "Beats stopped. Holding the tempo of \(who)"
        case .locked: return "Tempo locked. Players are ignored"
        case .searching, .off: return "No beats. Tempo comes from audio"
        }
    }

    /// For the top bar's status line; nil while audio is the chosen source.
    var shortLabel: String? {
        guard kind != .audio else { return nil }
        switch clock {
        case .following, .holding: return followedID.map { "Tempo: player \($0)" }
        case .locked: return "Tempo: locked"
        case .searching, .off: return "Tempo: audio"
        }
    }
}
