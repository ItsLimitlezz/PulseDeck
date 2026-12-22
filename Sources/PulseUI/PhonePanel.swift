import SwiftUI
import AppKit
import CoreImage
import PulseCore
import PulseRemote

/// Phone companion: the switch, pairing by QR code, and the list of paired phones.
struct PhonePanel: View {
    let phone: PhoneControl

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Panel("Phone", systemImage: "iphone", tone: phone.isOn ? .accent : .plain) {
                status
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    SwitchRow(title: "Control from a phone", isOn: Binding(get: { phone.isOn }, set: { phone.setOn($0) }))
                    Text("Run the show from anywhere in the room: clips, looks, effects, tap tempo, Auto VJ, flash and blackout. It works in the phone's browser on the same Wi-Fi, with no app and no internet.")
                        .font(Theme.caption).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .failed(let message) = phone.state { NoticeBlock(text: message) }
                    if let problem = phone.problem { NoticeBlock(text: problem) }
                    if case .on = phone.state, phone.addresses.isEmpty {
                        NoticeBlock(text: "This Mac is not on a network. Join the same Wi-Fi as the phone.")
                    }
                }
            }
            if phone.url != nil { PairingPanel(phone: phone) }
            if !phone.phones.isEmpty { PairedPanel(phone: phone) }
            Panel("Good to know") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Only paired phones can control the show. Codes work once, for two minutes, and are never sent over the network.")
                    Text("The connection is not encrypted. Others on the Wi-Fi may be able to see what is playing, and someone able to tamper with the network could interfere while the page loads. Use a network you trust, or your own hotspot, and switch this off when you don't need it.")
                    Text("Phones can't change the strobe limiter, and what they do counts toward it. If a phone that switched on blackout disconnects, the lights come back after a few seconds.")
                }
                .font(Theme.caption).foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var status: some View {
        let connected = phone.phones.filter(\.connected).count
        switch phone.state {
        case .off: EmptyView()
        case .starting: StatusText(text: "Starting", color: Theme.amber, onBlock: true)
        case .on: StatusText(text: connected == 0 ? "Ready" : "\(connected) connected", color: connected == 0 ? Theme.green : Theme.hot, onBlock: true)
        case .failed: StatusText(text: "Not running", color: Theme.red, onBlock: true)
        }
    }
}

// MARK: - Pairing

private struct PairingPanel: View {
    let phone: PhoneControl

    var body: some View {
        Panel("Pair a phone", systemImage: "qrcode", tone: phone.pairing == nil ? .accent : .hot) {
            VStack(alignment: .leading, spacing: 10) {
                if let pairing = phone.pairing, let link = phone.pairingURL {
                    Text("Scan this with the phone's camera and open the link.")
                        .font(Theme.label).foregroundStyle(Theme.text)
                    if let code = QRCode.image(link) {
                        Image(nsImage: code)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 240)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("Pairing code for a phone's camera")
                    }
                    HStack(spacing: 8) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = max(0, Int(pairing.expires.timeIntervalSince(context.date).rounded(.up)))
                            Text("Works once, for another \(left / 60):\(String(format: "%02d", left % 60))")
                                .font(Theme.label).foregroundStyle(Theme.textBody)
                        }
                        Spacer(minLength: 0)
                        Button("Cancel") { phone.cancelPairing() }.buttonStyle(ChipButtonStyle())
                    }
                } else {
                    Button("Pair a phone") { phone.beginPairing() }
                        .buttonStyle(ChipButtonStyle(isOn: true, height: 32, fill: true))
                        .disabled(phone.addresses.isEmpty)
                }
                if phone.addresses.count > 1 {
                    FieldRow(label: "Address", labelWidth: 56) {
                        DarkMenu(title: phone.host ?? "", flexible: true) {
                            ForEach(phone.addresses) { a in
                                Button("\(a.host) (\(a.detail))") { phone.pickedHost = a.host }
                            }
                        }
                    }
                }
                Text(hint)
                    .font(Theme.caption).foregroundStyle(Theme.textDim)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var hint: String {
        let named = phone.host?.hasSuffix(".local") == true
        return "A paired phone can reopen \(phone.url ?? "")"
            + (named ? " any time. Some Android phones can't open .local names; pick a number address for those."
                     : " any time. If this Mac gets another address, pair again. On iPhones the .local address avoids that.")
    }
}

/// Black on near-white, which every camera reads.
enum QRCode {
    static func image(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage else { return nil }
        // One pixel per module, scaled up without smoothing by the view. The quiet zone is four modules wide.
        let area = code.extent.insetBy(dx: -4, dy: -4)
        let padded = code.composited(over: CIImage(color: .white).cropped(to: area))
        guard let cg = CIContext().createCGImage(padded, from: area) else { return nil }
        return NSImage(cgImage: cg, size: area.size)
    }
}

// MARK: - Paired phones

private struct PairedPanel: View {
    let phone: PhoneControl

    var body: some View {
        // Magenta while someone is in control from a phone.
        Panel("Paired phones", tone: phone.phones.contains(where: \.connected) ? .hot : .plain) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(phone.phones) { p in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: p.name).font(Theme.label).foregroundStyle(Theme.text).lineLimit(1)
                            if p.connected {
                                StatusText(text: "Connected", color: Theme.hot)
                            } else {
                                Text("Last seen \(p.lastSeen.formatted(date: .abbreviated, time: .shortened))")
                                    .font(Theme.caption).foregroundStyle(Theme.textDim)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Remove") { phone.revoke(p.id) }
                            .buttonStyle(ChipButtonStyle())
                            .help("Disconnects this phone. It has to be paired again to come back.")
                            .accessibilityLabel("Remove \(p.name)")
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous).fill(Theme.panelRaised))
                }
            }
        }
    }
}
