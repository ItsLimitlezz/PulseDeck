import SwiftUI
import AppKit
import PulseCore
import PulseAudio
import PulseRender
import PulseUI

/// Owns the concrete engines and the app model for the lifetime of the process.
@MainActor
final class AppContainer {
    static let shared = AppContainer()

    let audio: AudioEngine
    let render: RenderEngine?
    let model: AppModel?
    let startupError: String?

    /// Headless self-test: no control window, no autosave restore.
    static let isSelfTest = CommandLine.arguments.contains("--selftest-tempo")
        || CommandLine.arguments.contains("--monitor-tempo")
    static let isAcceptance = CommandLine.arguments.contains("--acceptance")

    private init() {
        audio = AudioEngine()
        do {
            let r = try RenderEngine(frames: audio.frames)
            render = r
            let m = AppModel(audio: audio, render: r)
            if AppContainer.isAcceptance {
                // Never touch the user's real autosave during acceptance runs.
                m.autosaveURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PulseDeck-acceptance-autosave.pulsedeck")
                try? FileManager.default.removeItem(at: m.autosaveURL)
            }
            model = m
            startupError = nil
        } catch {
            render = nil
            model = nil
            startupError = "PulseDeck could not start the Metal renderer:\n\(error)"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--selftest-tempo") {
                let bpm = i + 1 < args.count ? Double(args[i + 1]) ?? 126 : 126
                SelfTest.runTempo(bpm: bpm, audio: AppContainer.shared.audio)
                return
            }
            if let i = args.firstIndex(of: "--monitor-tempo") {
                let secs = i + 1 < args.count ? Double(args[i + 1]) ?? 60 : 60
                let target: TapTarget = args.contains("system") ? .allSystem : .spotify
                SelfTest.monitorTempo(seconds: secs, target: target, audio: AppContainer.shared.audio)
                return
            }
            if let i = args.firstIndex(of: "--acceptance") {
                let dir = i + 1 < args.count ? args[i + 1] : "build/acceptance"
                Acceptance.run(outDir: URL(fileURLWithPath: dir), container: AppContainer.shared)
                return
            }
            AppContainer.shared.model?.bootstrap()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PulseDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("PulseDeck") {
            if AppContainer.isSelfTest {
                Text("PulseDeck self-test running…").padding(40).preferredColorScheme(.dark)
            } else if let model = AppContainer.shared.model {
                MainView(model: model)
            } else {
                StartupErrorView(message: AppContainer.shared.startupError ?? "Unknown error")
            }
        }
        .defaultSize(width: 1600, height: 980)
        .commands {
            if let model = AppContainer.shared.model {
                PulseCommands(model: model)
            }
        }
    }
}

struct StartupErrorView: View {
    let message: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 48)).foregroundStyle(.orange)
            Text(message).font(.body.monospaced()).textSelection(.enabled)
        }
        .padding(40)
        .frame(minWidth: 600, minHeight: 300)
        .preferredColorScheme(.dark)
    }
}
