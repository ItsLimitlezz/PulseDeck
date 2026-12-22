import Foundation
import Observation
import PulseCore
import PulseRemote

/// Connects paired phones to the show: runs their commands on the model and sends them its state.
/// The server does its work on its own queue; only finished commands arrive here.
@MainActor @Observable public final class PhoneControl {
    public private(set) var state = PhoneServer.State.off
    /// The saved switch. The server may still be starting, or have a problem (see `state`).
    public private(set) var isOn = false
    public private(set) var phones: [PhoneInfo] = []
    public private(set) var addresses: [PhoneAddress] = []
    public private(set) var pairing: PhonePairing?
    public private(set) var problem: String?
    /// The address in the QR code, when the user picked one.
    public var pickedHost: String?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var server: PhoneServer?
    @ObservationIgnored private var timer: Timer?

    // What the phones were told last.
    @ObservationIgnored private var sentLayout: RemoteLayout?
    @ObservationIgnored private var sentLive: RemoteLive?
    @ObservationIgnored private var sentAt = 0.0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var generationIDs: [UUID] = []

    @ObservationIgnored private var flashGuard = RemoteFlashGuard()
    /// The phone that switched blackout on, while it is still its blackout.
    @ObservationIgnored private var blackoutOwner: UUID?
    /// When that phone was first seen missing.
    @ObservationIgnored private var ownerLostAt: Double?
    /// How long a phone may be gone (a Wi-Fi hiccup) before its blackout is lifted.
    static let blackoutGrace = 5.0

    init() {}

    // MARK: - Lifecycle

    /// Reads the paired phones from `file` and starts the server if it was left on.
    func open(_ file: URL, model: AppModel) {
        guard server == nil else { return }
        self.model = model
        let server = PhoneServer(config: .init(file: file, fonts: Self.fonts())) { [weak self] event in
            guard let self else { return }
            // `main.async` keeps the events in order.
            DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(event) } }
        }
        self.server = server
        server.load()
    }

    /// The app is quitting: stop serving and lift a phone's blackout.
    func shutdown() {
        server?.shutdown()
        stopTimer()
        releaseBlackout()
    }

    public func setOn(_ on: Bool) {
        isOn = on
        server?.setEnabled(on)
        if !on { releaseBlackout() }
    }

    public func beginPairing() { server?.beginPairing() }
    public func cancelPairing() { server?.cancelPairing() }

    public func revoke(_ id: UUID) {
        server?.revoke(id)
        if blackoutOwner == id { releaseBlackout() }
    }

    /// The address phones are sent to: the picked one while it exists, else the likeliest.
    public var host: String? {
        if let pickedHost, addresses.contains(where: { $0.host == pickedHost }) { return pickedHost }
        return addresses.first?.host
    }

    /// "http://192.168.1.20:7853/"
    public var url: String? {
        guard case .on(let port) = state, let host else { return nil }
        return "http://\(host):\(port)/"
    }

    /// The link in the QR code. The secret is in the fragment, which browsers never send.
    public var pairingURL: String? {
        guard let pairing, let url else { return nil }
        return url + "#p=" + pairing.code
    }

    private func handle(_ event: PhoneServer.Event) {
        switch event {
        case .loaded(let enabled): isOn = enabled
        case .state(let s):
            state = s
            if s == .off { stopTimer(); releaseBlackout() } else { startTimer() }
        case .addresses(let a): addresses = a
        case .phones(let p):
            let before = Set(phones.filter(\.connected).map(\.id))
            phones = p
            // A phone that just came in needs everything, even if nothing changed.
            if !Set(p.filter(\.connected).map(\.id)).isSubset(of: before) { sentLayout = nil; sentLive = nil }
        case .pairing(let p): pairing = p
        case .command(let command, let phone):
            guard isOn else { return }   // sent just before the switch went off
            if let text = apply(command, from: phone) { server?.note(text, to: phone) }
        case .saveProblem(let text): problem = text
        }
    }

    // MARK: - Commands

    /// Carries out one command. Returns a message for the phone when it could not.
    @discardableResult
    func apply(_ command: RemoteCommand, from phone: UUID, now: Double = HostClock.now()) -> String? {
        guard let model else { return nil }
        let safety = model.show.safety
        /// Room for a change under the strobe limiter. If not, the phones are told how things really stand.
        func allowed(_ cost: Int = 1) -> Bool {
            if flashGuard.allow(cost, now: now, safety: safety) { return true }
            sentLive = nil
            return false
        }
        let tooFast = "Held back by the strobe limiter."

        switch command {
        case .column(let column, let layout):
            guard isCurrent(layout), model.columnHasContent(column) else { return nil }
            guard allowed() else { return tooFast }
            model.triggerColumn(column)
        case .cell(let layer, let column, let layout):
            guard isCurrent(layout), model.clip(at: CellRef(layer: layer, column: column)) != nil else { return nil }
            guard allowed() else { return tooFast }
            model.triggerCell(layer: layer, column: column)
        case .clear(let layer, let layout):
            guard isCurrent(layout) else { return nil }
            guard allowed() else { return tooFast }
            model.clearLayer(layer)
        case .bank(let bank, let layout):
            guard isCurrent(layout) else { return nil }
            model.showBank(bank)
        case .look(let name):
            guard let look = GenreLook.named(name) else { return nil }
            let columns = model.show.columns(inBank: model.show.visibleBank)
            let existing = columns.first { c in
                model.show.columnLooks.indices.contains(c) && model.show.columnLooks[c] == name && model.columnHasContent(c)
            }
            // A phone never replaces clips: a new look only goes where nothing is.
            guard let column = existing ?? columns.first(where: { !model.columnHasContent($0) }) else {
                return "This bank has no empty column for \(name)."
            }
            guard allowed() else { return tooFast }
            if existing == nil {
                // Placing a look selects its column; the Mac's own selection stays where it was.
                let cell = model.selectedCell, layer = model.selectedLayer
                model.applyLook(look, toColumn: column)
                model.selectedCell = cell
                model.selectedLayer = layer
            }
            model.triggerColumn(column)
        case .preset(let name):
            guard let preset = FXPreset.all.first(where: { $0.name == name }) else { return nil }
            guard allowed() else { return tooFast }
            model.applyFXPreset(preset)
        case .fx(let field, let value):
            guard field.accepts(value) else { return nil }
            guard flashGuard.allowValue(field, from: field.value(in: model.show.fx), to: value, now: now, safety: safety) else {
                sentLive = nil
                return nil   // no message: a slider would show dozens
            }
            field.set(value, in: &model.show.fx)
        case .autoVJ(let on):
            if model.show.autopilot.enabled != on { model.show.autopilot.enabled = on }
        case .blackout(let on):
            guard model.show.fx.blackout != on else { return nil }
            if on {
                flashGuard.note(1, now: now)   // going dark is never refused
                blackoutOwner = phone
                ownerLostAt = nil
            } else {
                guard allowed() else { return tooFast }
                blackoutOwner = nil
            }
            model.show.fx.blackout = on
        case .flash:
            guard allowed(2) else { return tooFast }
            model.flash()   // and the renderer's own limiter still applies
        case .tap:
            model.tapTempo()
        }
        return nil
    }

    private func isCurrent(_ layout: Int) -> Bool {
        updateGeneration()
        return layout == generation
    }

    /// Counts up whenever banks or layers are added, removed or replaced, which moves every column and layer number.
    private func updateGeneration() {
        guard let show = model?.show else { return }
        let ids = show.banks.map(\.id) + show.layers.map(\.id)
        if ids != generationIDs {
            generationIDs = ids
            generation += 1
        }
    }

    // MARK: - Blackout

    /// Losing a phone must never leave the room dark. Called ten times a second.
    func checkBlackout(now: Double) {
        guard let owner = blackoutOwner else { return }
        if model?.show.fx.blackout != true { blackoutOwner = nil; ownerLostAt = nil; return }   // lifted elsewhere
        if phones.contains(where: { $0.id == owner && $0.connected }) { ownerLostAt = nil; return }
        guard let lost = ownerLostAt else { ownerLostAt = now; return }
        if now - lost >= Self.blackoutGrace { releaseBlackout() }
    }

    private func releaseBlackout() {
        guard blackoutOwner != nil else { return }
        blackoutOwner = nil
        ownerLostAt = nil
        if model?.show.fx.blackout == true { model?.show.fx.blackout = false }
    }

    // MARK: - State for the phones

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    private func tick() {
        let now = HostClock.now()
        checkBlackout(now: now)
        guard phones.contains(where: \.connected), let layout = layout(), let live = live() else { return }
        // Once a second even without changes: it keeps the beat in step and tells the phone the line is alive.
        guard layout != sentLayout || live != sentLive || now - sentAt >= 1 else { return }
        server?.publish(layout: layout != sentLayout ? layout : nil, live: live, beat: beatInBar(now))
        sentLayout = layout
        sentLive = live
        sentAt = now
    }

    private func beatInBar(_ now: Double) -> Double {
        guard let bar = model?.audio.frames.latest().clock.bar(at: now), bar.isFinite else { return 0 }
        return (bar - bar.rounded(.down)) * 4
    }

    func layout() -> RemoteLayout? {
        guard let show = model?.show else { return nil }
        updateGeneration()
        let columns = show.columns(inBank: show.visibleBank)
        return RemoteLayout(
            generation: generation, bank: show.visibleBank, banks: show.banks.map(\.name), layers: show.layers.map(\.name),
            cells: show.layers.map { layer in columns.map { c in layer.clip(at: c).map { Self.cell($0) } } },
            looks: columns.map { show.columnLooks.indices.contains($0) ? show.columnLooks[$0] : nil })
    }

    /// Short names, as on the Mac: the column already shows the look. Generators show their own colour; videos blue and images violet.
    private nonisolated static func cell(_ clip: Clip) -> RemoteLayout.Cell {
        switch clip.content {
        case .generator: .init(name: CellView.shortName(clip), hue: Double(clip.params.hue1), saturation: Double(clip.params.saturation))
        case .video: .init(name: clip.name, hue: 0.56, saturation: 0.8)
        case .image: .init(name: clip.name, hue: 0.78, saturation: 0.8)
        }
    }

    func live() -> RemoteLive? {
        guard let model else { return nil }
        let frame = model.audio.frames.latest()
        return RemoteLive(play: model.play.effectiveColumns, fx: model.show.fx, preset: model.matchingFXPresetName,
                          bpm: frame.bpm.isFinite ? frame.bpm : 0, hasTempo: frame.hasTempo, autoVJ: model.show.autopilot.enabled,
                          next: model.autoVJBarsToNextChange, safety: model.show.safety)
    }

    // MARK: - Fonts

    /// The app's own font files, from the bundle or, for a binary run out of the package folder, from `Resources`.
    private static func fonts() -> [String: Data] {
        let names = Theme.Face.allCases.map { $0.rawValue + ".ttf" }
        var folders = [Bundle.main.resourceURL?.appendingPathComponent("Fonts")].compactMap { $0 }
        var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            guard let d = dir, d.path != "/" else { break }
            folders.append(d.appendingPathComponent("Resources/Fonts"))
            dir = d.deletingLastPathComponent()
        }
        for folder in folders {
            let files = names.compactMap { name in (try? Data(contentsOf: folder.appendingPathComponent(name))).map { (name, $0) } }
            if files.count == names.count { return Dictionary(uniqueKeysWithValues: files) }
        }
        return [:]   // phones fall back to their system font
    }

    // MARK: - Tests

    /// Connects the model without a server or a file.
    func attach(_ model: AppModel, phones: [PhoneInfo] = []) {
        self.model = model
        self.phones = phones
    }
}
