# PulseDeck architecture

Native macOS VJ / club-visualizer. Swift 6 (language mode 6), SwiftPM, macOS 14.2+, Apple Silicon. One third-party dependency, vendored as
headers and compiled in: Ableton Link 4.1.1 with the standalone Asio it needs (`Sources/CAbletonLink/vendor/README.md`). No package downloads.

```
Sources/
  CPulseAtomics/   C11 lock-free primitives: SPSC float ring, seqlock, atomics
  CAbletonLink/    C++17: a small C API (`PDLink…`) over the vendored Ableton Link headers (vendor/link, vendor/asio)
  PulseCore/       Contracts: models (Show…), AudioFrame/BeatClock, engine protocols
  PulseAudio/      Capture (process tap, SCK, input device, file, test beat), analysis, TempoTracker,
                   external tempo sources (ExternalClock, AbletonLinkSource, PRO DJ LINK)
  PulseRender/     Metal engine: clip decoders, generators, compositor, master FX, LED look, outputs/walls
  PulseRemote/     Phone companion: local HTTP + WebSocket server, pairing, the embedded phone page
  PulseUI/         SwiftUI control surface + AppModel (state store, persistence, keyboard, autopilot)
                   Theme.swift = colours and type · Brand.swift = logo, title bar, About · ControlLayout (MainView.swift) =
                   how the window reflows, down to 960×680
  PulseDeck/       @main app: wires AudioEngine + RenderEngine into AppModel, self-test flags
Tests/
  PulseAudioTests/ TempoTracker XCTest (synthetic onset envelopes)
  PulseCoreTests/  ring buffer, seqlock, beat clock, playback helpers
scripts/bundle.sh  builds PulseDeck.app (Info.plist, signing, stable bundle id com.pulsedeck.app)
```

Module dependency graph: `PulseAudio`, `PulseRender` and `PulseRemote` each depend **only on `PulseCore`** (and
`CPulseAtomics`); `PulseAudio` also uses `CAbletonLink`, and `PulseUI` also uses `PulseRemote`. The engines never import each other; the app target connects them through the protocols in `PulseCore/Interfaces.swift`.

## Data flow

```
 capture callback (RT thread)            analysis thread                       render threads (one per output)
 ─────────────────────────────           ───────────────────────────           ───────────────────────────────
 Float32 buffers ──downmix──▶ SPSCFloatRing ──▶ 512-hop onset + FFT bands ──▶ AudioFrameBus (seqlock) ──▶ frame.clock.beat(at: presentTime)
   + clock anchor (sampleIndex, hostTime)        TempoTracker (DFT + PLL)                                   generators / FX / LED / wall tiles
                                                                                     ▲
 main actor:  AppModel (Show)  ── apply(show:) ──▶ RenderEngine (snapshot under lock) ┘
              AppModel        ── tapTempo()/lock/… ──▶ AudioEngine (command queue → analysis thread)
              AppModel ◀── polls status + frames.latest() at ~30 Hz for the UI
```

### Time base
Every timestamp is **host seconds** (`CACurrentMediaTime()` domain, see `HostClock`). Audio uses `AudioTimeStamp.mHostTime`
→ `HostClock.seconds(fromHostTime:)`; renderers use their display link's target presentation time. The renderer never uses the
analysis tick's `beat` directly; it evaluates `frame.clock.beat(at: presentationTime)` so motion is smooth and beat-exact.

`BeatClock.beat(at: t) = (t − t0 − offset) / period`; integer part = beat count, fraction = phase; `bar = (beat − barOffset)/4`.

### Threading rules
- **Capture callback**: no allocation, no locks, no ObjC/Swift ARC-heavy work. Only `SPSCFloatRing.writeDownmix…` plus an
  atomic/seqlock store of the clock anchor.
- **Analysis thread**: owns DSP + `TempoTracker`. Manual tempo commands from the main actor arrive via a small locked queue
  (locking is fine here, never in the capture callback). Publishes one `AudioFrame` per hop (single writer of `AudioFrameBus`).
- **Render**: one render loop per output window on its own thread (CAMetalLayer + CAMetalDisplayLink, or CVDisplayLink).
  Reads `AudioFrameBus.latest()` (lock-free) and the latest `Show` snapshot (short `os_unfair_lock`, never held across GPU work).
  Video decoders (`AVPlayer` + `AVPlayerItemVideoOutput` → `CVMetalTextureCache`) are **one per clip, shared by all screens**,
  so every screen shows the same frame.
- **Main actor**: SwiftUI, AppModel, engine control APIs, NSWindow management.

Swift 6 strict concurrency: engine control classes are `@MainActor`; real-time/render internals are `final class … : @unchecked Sendable`
with explicit synchronization documented at the declaration.

## Contracts (PulseCore)
- `Show` (Codable JSON): 4–8 `Layer`s (index 0 = bottom), each with 8 cells of `Clip?` per bank (`Banks.swift`, up to 32 banks), `FXSettings`, `[ScreenConfig]`, `AudioSettings`,
  `SafetySettings`, `AutopilotSettings`. Media is stored as `MediaRef` (path + bookmark).
- Triggering: AppModel sets `layer.activeColumn`, increments `layer.triggerSerial`, stores `triggerBar`. The renderer restarts a
  clip whenever `(activeColumn, triggerSerial)` changes. Auto-advance is computed deterministically with
  `Playback.effectiveColumn(layer:layerIndex:bar:)` by both renderer and UI.
- Layer opacity modulation: `Playback.modulation(...)`. Strobe limiter: `Playback.limitedFlashesPerBeat(...)` — applied to every
  flashing effect (strobe FX, light strobe/blinder, chase flashes, invert, color flash, FLASH).
- Walls: `WallLayout.canvasSize / tileRect` (bezel compensation in mm → pixels from panel active-area size).
- `AudioEngineProtocol`, `RenderEngineProtocol`: see `Interfaces.swift`.
- Stage (`Stage.swift`): one shared canvas rendered once per frame; screens with a `stageRegion` sample their (optionally
  rotated) patch via `StageLayout.uvTransform`. `fromDisplayArrangement` mirrors System Settings → Displays.
- Genre Looks (`GenreLooks.swift`): layered generator presets + a per-column FX scene (`Show.columnFX`) applied on trigger.
- Song sections (`AudioFrame.section/buildup/lastDropTime`, detected in `PulseAudio/SectionDetector.swift`) and the pure
  `Dynamics.evaluate` (`Dynamics.swift`) which every render loop applies at its presentation time (FX gating, drop hit).
- Auto VJ (`AutopilotSettings` pools + `PulseUI/AutoVJ.swift`): bar-line-driven rotation of columns/cells, FX and layers.

## Rendering pipeline (per screen, per frame)
1. Update shared decoders (once per vsync, cached by host time).
2. For each visible layer (bypass/solo/screen layerMask): draw its effective clip into the screen-sized layer texture
   (video/image with fit + pan/zoom, or generator shader), then composite with opacity × modulation and blend mode.
3. Master FX pass (one pass + ping-pong feedback texture for trails).
4. Optional LED-wall post-process.
5. Present: single screen → rotate into its drawable; wall → each tile window samples its sub-rect of the canvas.
**Projection mapping**: an output with an active `ScreenConfig.projection` draws its surfaces straight into the drawable in place of
the present pass (`EngineCore.projectionFrame`, `ProjectionRenderer`). Each surface is a spline mesh followed by a homography, sent as
homogeneous clip positions so the picture keeps its perspective. Surfaces that show other layers get extra pictures from
`CompositionRegistry`, keyed by framing owner and layer mask. `MappingAlignment` (outline, handles, test pattern) is live state and
is never saved.

All textures `.bgra8Unorm`, allocated once per resolution and reused. Shaders are compiled at runtime from Swift source strings
(`device.makeLibrary(source:options:)`) because SwiftPM does not compile `.metal` files.

## Phone companion
`PulseRemote` serves one embedded page and a WebSocket on the local network; all network state lives on one serial queue. `PhoneAuth`
handles pairing, sign-in and signed commands, `RemoteCommand` is the list of everything a phone may do, and `RemoteFlashGuard` keeps
one strobe budget across all phones. `PhoneControl` (PulseUI) applies commands on the main actor and publishes state at up to 10 Hz
with a 1 s heartbeat; layout generation numbers reject taps on a grid that has changed since. `Phones.json` (mode 0600) stores key
hashes only. Traffic is not encrypted.

## Ableton Link
`AudioSettings.tempoSource = .abletonLink` makes `AudioEngine` start an `AbletonLinkSource` next to the audio source. It owns one Link
session through `CAbletonLink` and reads it on its own queue every 25 ms, using Link's app (not audio-thread) functions with a
quantum of 4. Link's clock is the same host clock as `HostClock`, so readings need no conversion.

- **With other apps in the session** each reading (tempo, position in the bar) goes to the analysis thread as a
  `TimingObservation`, and `ExternalClock` turns it into the published `BeatClock`, as it does for PRO DJ LINK. Without reports it
  shows `.holding` after 2.5 beats and hands back to the audio tracker after 5 s. Tap, nudge, ×2, ÷2, 1 and LOCK act on
  `ExternalClock` only and never reach the session.
- **Alone**, it keeps an empty session at the audio tracker's tempo and bar (if the tracker's confidence is at least 0.7), so an app
  that switches Link on later starts in time. When two sessions meet, Link keeps the **older** one's tempo, so having no peers does
  not make a live session safe to write to. PulseDeck therefore never moves one: it leaves it and founds a new one, seeded before
  it goes on the network (`PDLinkSeed`). That happens when the session is off by more than 0.5 BPM or 0.15 beats (at most every
  5 s), and every 20 s anyway, so a session that a DJ brings along, or that returns after a dropout, is the older one and wins.
- **The session tempo** changes for everyone only through `AudioEngineProtocol.setSessionTempo` (the panel's *Set for everyone*),
  clamped to 20–400 BPM. Detected tempo is never sent. Start/stop sync and `forceBeatAtTime` are not used.

Audio analysis keeps running for bands, kick and sections. A Link session counts on when the music stops, so unlike CDJ beats it does
not count as "music is playing" (`AudioFrame.externalPlaying`) once the audio source has heard something: the silence settings still
work. Two PulseDecks alone in one session would follow each other and not the music; Link can't tell apps apart. Not yet tested against Ableton Live.

## App bundle & permissions
`scripts/bundle.sh` → `build/PulseDeck.app`, bundle id `com.pulsedeck.app`, signed with the Apple Development identity if present
(ad-hoc otherwise) so TCC grants survive rebuilds. Info.plist carries `NSAudioCaptureUsageDescription`,
`NSMicrophoneUsageDescription`, `NSScreenCaptureUsageDescription`, `NSLocalNetworkUsageDescription`. `bundle.sh` and `package.sh`
copy PulseDeck's licence to `Contents/Resources/LICENSE.txt` and the Link and Asio notices to `Contents/Resources/Licenses`.

## Self-test flags (app target)
- `--selftest-tempo <bpm>`: runs the test beat, prints BPM/confidence each second, exits 0 if 125.5–126.5 within 6 s (for 126).
- `--acceptance <dir>`: drives the full app through the acceptance scenarios and writes PNGs + a log.
- `--monitor-tempo [seconds] [spotify|system]`: logs live BPM / confidence / song section from the process tap.
