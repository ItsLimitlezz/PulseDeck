// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PulseDeck",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "PulseDeck", targets: ["PulseDeck"]),
    ],
    targets: [
        // Lock-free primitives (SPSC ring buffer, seqlock, atomics) in C11 so the
        // real-time audio callback never allocates or locks.
        .target(name: "CPulseAtomics"),

        // Shared contracts: data models, AudioFrame/BeatClock, engine protocols.
        .target(name: "PulseCore", dependencies: ["CPulseAtomics"]),

        // Audio capture + analysis + tempo tracking.
        .target(name: "PulseAudio", dependencies: ["PulseCore", "CPulseAtomics"]),

        // Metal visual engine + output windows.
        .target(name: "PulseRender", dependencies: ["PulseCore"]),

        // Phone companion: local web server, pairing and the page it serves.
        .target(name: "PulseRemote", dependencies: ["PulseCore"]),

        // SwiftUI control surface + AppModel.
        .target(name: "PulseUI", dependencies: ["PulseCore", "PulseRemote"]),

        // App entry point: wires the concrete engines into the UI.
        .executableTarget(
            name: "PulseDeck",
            dependencies: ["PulseCore", "PulseAudio", "PulseRender", "PulseUI"]
        ),

        .testTarget(name: "PulseAudioTests", dependencies: ["PulseAudio", "PulseCore"]),
        .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "PulseRenderTests", dependencies: ["PulseRender", "PulseCore"]),
        .testTarget(name: "PulseRemoteTests", dependencies: ["PulseRemote", "PulseCore"]),
        .testTarget(name: "PulseUITests", dependencies: ["PulseUI", "PulseCore", "PulseRemote"]),
    ],
    swiftLanguageModes: [.v6]
)
