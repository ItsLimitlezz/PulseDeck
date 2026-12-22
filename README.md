<img src="docs/icon.png" width="112" alt="PulseDeck icon: a cyan and a magenta light beam crossing">

# PulseDeck

**Your music. Every screen. Locked in.** By LIMITLEZZ ·
[Twitch](https://www.twitch.tv/its_limitlezz) · [Kick](https://kick.com/itslimitlezz) ·
[Instagram](https://www.instagram.com/its_limitlezz) · [YouTube](https://www.youtube.com/@Its_limitlezz)

A native macOS club visualizer / VJ app. PulseDeck plays your video clips and audio-reactive generators across any number of
screens (landscape, vertical, rotated LED panels, multi-monitor walls, projectors on real objects), listens to what your Mac is
playing or to the music in the room, detects the BPM and beat phase, and locks everything to it.

Swift 6 · SwiftUI control surface · AppKit + Metal outputs · Core Audio process taps · [Ableton Link](https://github.com/Ableton/link) built in · no packages to download.
Requires **macOS 14.2+ on Apple Silicon**; building needs Xcode 16 or newer.

![The control window: clip grid, tempo, preview and effects](docs/app.png)

![Ten of the built-in genre looks, each in landscape and portrait](docs/looks.jpg)

**Projection mapping.** Pull a surface into place and bend it to fit; on the right, what a projector shows: two sides of a box with
different layers, and a round mask.

<p>
<img src="docs/mapping.png" width="49%" alt="The projection mapping editor with a bent surface over the picture">
<img src="docs/mapping-output.png" width="49%" alt="Projector output: two faces of a box with different visuals, and a round one">
</p>

**One picture across several screens.** The stage editor places each screen on a shared canvas.

![The stage editor with two screens sharing one picture](docs/stage.png)

**The show on your phone.** Clips, looks and effects, with flash and blackout always in reach.

![The phone companion: clips, looks and effects](docs/phone.png)

> ⚠️ **Flashing lights.** PulseDeck can produce strobes and fast flashes that may trigger seizures in people with
> photosensitive epilepsy. A limiter caps flashes at 3 per second by default; see *Safety* below before raising it.

## Download

Get the DMG from the [latest release](https://github.com/ItsLimitlezz/PulseDeck/releases/latest), drag PulseDeck onto
Applications and open it. It is signed and notarized by Apple. Needs an Apple Silicon Mac (M1 or newer) with macOS 14.2 or newer.

---

## Build & run

```bash
scripts/bundle.sh            # release build → build/PulseDeck.app (signed, bundle id com.pulsedeck.app)
open build/PulseDeck.app
```

- `INSTALL=1 scripts/bundle.sh` also installs (or updates) `/Applications/PulseDeck.app`.
- `CONFIG=debug scripts/bundle.sh` for a debug build.
- Signing: the script uses your **Apple Development** certificate if one is in the keychain, otherwise ad-hoc. Both keep the
  bundle id `com.pulsedeck.app` stable; with a real certificate macOS also keeps the privacy grants across rebuilds. Force
  ad-hoc with `SIGN_IDENTITY="-" scripts/bundle.sh`.
- Always launch the **.app** (not the bare binary in `.build/`): macOS ties privacy permissions to the signed bundle.

Sharing a copy: `scripts/package.sh` builds `build/dist/PulseDeck-<version>.dmg`, signed with your **Developer ID** (hardened
runtime) with a drag-to-Applications layout and a *Read Me First* for the recipient. Add notarization (no Gatekeeper prompt
on their Mac) after a one-time `xcrun notarytool store-credentials pulsedeck --apple-id <apple-id> --team-id <team>`:
`NOTARY_PROFILE=pulsedeck scripts/package.sh`.

Tests:

```bash
swift test
```

`PulseAudioTests` synthesizes onset envelopes at 90–150 BPM (and 174 BPM in a 120–200 range) and checks BPM ±0.6 and phase
error < 0.08 beat. `PulseCoreTests` covers the lock-free ring buffer, seqlock, beat clock, wall geometry and the strobe limiter.

Self-tests on the built app:

```bash
build/PulseDeck.app/Contents/MacOS/PulseDeck --selftest-tempo 126
```

```bash
build/PulseDeck.app/Contents/MacOS/PulseDeck --acceptance build/acceptance
```

Live tempo diagnostics (Spotify must be playing): `build/PulseDeck.app/Contents/MacOS/PulseDeck --monitor-tempo 60`
prints BPM / confidence / bar twice a second from the Spotify tap (add `system` for all system audio).

`--selftest-tempo` runs the built-in test beat headless and prints PASS/FAIL for "reads 125.5–126.5 within 6 s" and "beat phase
lands on the kicks". `--acceptance` drives the full app (test clips, generators, a 1080×1920 output, FX, light mode, LED look,
a 2×1 wall) and writes PNG snapshots and a log to the folder. Generate the test clips first with
`swift scripts/make-test-clips.swift build/testclips`.

## Permissions (grant once)

| Audio source | Permission | Where |
|---|---|---|
| **App audio tap** (default) | *System Audio Recording* | System Settings → Privacy & Security → **Screen & System Audio Recording** → *System Audio Recording Only* → enable **PulseDeck** |
| **ScreenCaptureKit** | *Screen & System Audio Recording* | System Settings → Privacy & Security → **Screen & System Audio Recording** → enable **PulseDeck** (relaunch after granting) |
| **Microphone** / **Input device** | *Microphone* | System Settings → Privacy & Security → **Microphone** → enable **PulseDeck** |
| Audio file / Test beat | none | — |
| Phone companion, Ableton Link, PRO DJ LINK (not audio sources) | *Local Network* | System Settings → Privacy & Security → **Local Network** → enable **PulseDeck** |

macOS asks the first time you start a source. If you denied it, PulseDeck shows a banner with an **Open System Settings**
button that jumps to the right pane. A denied process tap often just delivers silence, so PulseDeck also warns when the tap
has been silent for a few seconds.

## Audio routing options

By default PulseDeck captures the audio your Mac is **already playing**, in parallel with your speakers or audio interface.
Pick a source in the top bar:

1. **App audio tap (recommended)** — Core Audio process tap (`CATapDescription` + private aggregate device, macOS 14.2+).
   - *Spotify only*: taps `com.spotify.client` and its helper processes. Spotify keeps playing to your output normally; other apps
     (notifications, YouTube) don't disturb the BPM tracker. Spotify must be running and playing.
   - *All system audio*: everything the Mac plays, except PulseDeck itself.
2. **ScreenCaptureKit** — fallback for when taps are unavailable. Captures Spotify's or the whole display's audio; video frames
   are discarded. Needs the Screen Recording permission.
3. **Microphone** — follows the music in the room when there is no cable or app to listen to. The gain sets itself, or adjust
   it by hand; the meter shows the level. Beat tracking copes with echo and crowd noise. It works best with a clear
   kick drum (house, techno); in very echoey rooms, and with hip-hop, it can take longer or pick half or double tempo.
4. **Input device** — any Core Audio input: BlackHole / Loopback virtual devices, or an audio interface's inputs (useful if you're
   playing from decks or a mixer into the interface). Choose the device in the picker.
5. **Audio file** — plays a file through the default output and analyses it (handy for testing).
6. **Test beat** — silent synthetic kick + offbeat hats at a chosen BPM, for checking tempo lock and visuals without music.

**Ableton Link.** Under *Tempo* in the top bar PulseDeck can join the Link session on your network. When other Link apps are
there, it follows the tempo and bar they share. It never sends the tempo it hears; **Set for everyone** is the only control that
changes the tempo for the other apps. While it is alone it keeps the empty session at the tempo and bar it hears, so an app that
joins later starts in time with the music. If the others leave, it holds their tempo for a few seconds and then goes back to audio.
Tap, nudge, ×2, ÷2 and 1 move only PulseDeck. Link's start/stop sync is not used. Bands, kick and song sections still come from the
audio source. Use Link on one PulseDeck at a time: two of them alone would
follow each other instead of the music. It has not been tested against Ableton Live yet.

**PRO DJ LINK (experimental).** Under *Tempo* in the top bar PulseDeck can take the tempo and beat from CDJs and compatible
players on the same network. It only listens and sends nothing; bands, kick and song sections still come from the audio source. It
is built from community research and has not been tried on real players yet. It can't run while rekordbox is using the network
on the same Mac, and controllers without a LINK port don't send anything to follow.

How the tracker behaves: it needs ~3 s of audio for a first estimate and reaches full confidence within ~6–10 s on a 4/4
track. In long breakdowns (no kick) confidence drops and the estimate can wander until the drop returns; press **LOCK** before
a breakdown to hold the tempo and phase, and unlock after the drop.

Tempo controls: **TAP** (median of recent taps; a tap also sets the downbeat), **×2 / ÷2**, **nudge − / +**, **LOCK**,
**"1"** (resync downbeat), **latency** (ms, compensates capture/projector delay — positive values make visuals later),
**BPM range** (80–160 default, 120–200 for drum & bass, 140–185 for hardstyle / rawstyle).

## Video codecs

PulseDeck decodes with AVFoundation / VideoToolbox in hardware and uploads zero-copy into Metal, one decoder per clip shared by
all screens.

| Codec | Recommendation |
|---|---|
| **HEVC (H.265)** 8-bit, `.mov`/`.mp4` | Best all-round choice: small files, hardware decode, fine at 4K60 on Apple Silicon. |
| **H.264** | Fully supported; use for ≤ 1080p or legacy clips. |
| **ProRes 422 / 422 LT / Proxy** | Best for instant scrubbing and **beat-jump** (every frame is a keyframe), at the cost of disk space. Apple Silicon has ProRes hardware. |
| HAP, DXV, VP9, AV1 (on older Macs) | Not supported — transcode to HEVC or ProRes. |

Tips: use short keyframe intervals (≤ 1 s) for H.264/HEVC clips you beat-jump; 30 or 60 fps; SDR Rec.709. Images (PNG, JPEG,
HEIC, TIFF) are supported too.

## Quick tour

- **Clip grid** — banks of 8 columns, on 4 to 8 layers. Drag videos/images from Finder into cells, or right-click → *Add generator / Add light*.
  Click a cell to trigger it, click a column header to trigger the whole column. Remove a clip with right-click → **Remove clip**,
  the **Delete** key (removes the selected cell's clip), or the trash button next to *Trigger* in the clip panel. The top row is the top layer.
- **Banks** — tabs above the grid, up to 32 per show. Flip between them without stopping what is playing: ⌘1–⌘9, or ⌘[ and ⌘].
- **Library** — drop in a folder of videos and images, then search, tag and drag them onto the grid.
- **Inspector** — clip speed, beat-jump, fit override, generator hues/speed/intensity, light parameters; layer opacity, blend
  mode, bypass/solo, audio modulation and auto-advance.
- **FX** — zoom pulse, RGB split, kaleidoscope, mirror, hue shift/spin, strobe, invert, trails, glitch, pump, vignette,
  brightness, blackout, **FLASH** and presets.
- **Screens** — add outputs (1080×1920 vertical, 4K, …), choose the display, fullscreen (Esc leaves it), rotation for sideways
  LED panels, test patterns that show which screen is which, fit/pan/zoom crop, per-layer mask, **LED-wall look**, and **Wall** mode (one canvas across a grid of monitors with
  bezel compensation in mm).
- **Stage** (Screens → *Stage editor*, ⇧⌘E) — map several screens onto ONE shared canvas so a single animation flows across
  them: e.g. a vertical 1080×1920 monitor on the left and a 2560×1440 one on the right become one 3640-px-wide stage. Click
  **Match macOS display arrangement** to lay the screens out exactly like System Settings → Displays, or **Side by side** /
  **Fit to screens**; then drag regions to move them, drag corners to resize (⇧ unlocks the aspect), use the round handle to
  rotate (⇧ = 15° steps), arrow keys to nudge. Each mapped screen still has its own output rotation and LED look. Pick
  *Stage — all screens* in the preview to see the whole canvas with the screen outlines. **Match real-world size** lines screens
  up by their physical size and the gaps between them, and each **venue** can keep its own saved layout.
- **Projection mapping** (*Edit mapping…* on an output's card) — fit visuals onto real objects. Pull the corners into place, bend
  the picture over curves, cut it to a shape with masks, put different layers on different surfaces, and blend overlapping
  projectors.
- **Phone companion** (Phone tab) — run the show from a phone on the same Wi-Fi: clips, looks, banks, effects, tap tempo, Auto VJ,
  flash and blackout. Switch it on and scan the code; no app or internet needed. Only paired phones can control the show, but the
  connection is not encrypted, so use a network you trust or your own hotspot.
- **Looks** — one-click genre styles: Tech House (dark haze + minimal pulse), Techno (monochrome strobes/oscilloscope),
  House, Deep House, Dubstep (green/purple wobble + glitch), Drum & Bass, Trance, Synthwave, Hardstyle, Chill, plus monochrome **Industrial**, **Warehouse** (box tunnel + barcode + flipping crosses) and
  **Hypnotic** (moiré + op-art waves). The *Techno* generator menu has Dot Matrix, Wireframe, Slash Bars, Scribble Sphere,
  Box Tunnel, Moiré, Barcode, Op Waves and Cross Grid. A look fills a
  column with layered generators and stores an FX *scene* for that column, so triggering the column switches the whole vibe.
  **Load genre bank** fills all 8 columns; **Use BPM range** sets the tempo search range for that genre (important for
  dubstep 135–150 and DnB 160–180).
- **Fullscreen** — the *Go fullscreen* button on a screen card, the output window's green button, ⌃⌘F, or a double-click
  on an output all toggle borderless fullscreen on that screen's display; **Esc** leaves it. Outputs remember the monitor itself,
  so they find it again after a reboot or re-plug; if it is not connected they stay a window instead of covering another screen.
- **Song dynamics** (Safety tab) — PulseDeck detects the structure of the track: **Groove → Breakdown → Build-up → DROP**
  (shown as a pill under the beat lights). By default the beat-driven FX and all flashes **stop in breakdowns and in the quiet
  gap before a drop**, ramp back in through the build-up, and **slam with a white hit + FX burst on the drop**. The tempo and
  beat grid are held through breakdowns (no kick to track) and the downbeat is re-aligned on the drop. Optional: switch to
  the next / a random column on every drop. **Strobe on the drop** (on by default) fires hard white hits locked to the beat
  (½ / 1 per beat / 8ths) for 1–8 bars after each drop; it stops at once if the track falls back into a breakdown and
  stays under the strobe limiter.
  **Quiet parts & stops** (also in the Auto VJ tab): as soon as the music goes quiet (~⅓ s) or stops, every strobe and flash
  cuts out; the silent gap right before a drop goes **black** so the drop slams back in; when the music stops (paused,
  between tracks) the screens **fade to black** after ~1.5 s and come back the instant it plays again. A quiet passage
  longer than ~4 s is treated as a breakdown (dim, not black). The pill under the beat lights shows QUIET / NO AUDIO.
- **Auto VJ** (top-bar toggle + Auto VJ tab) — hands-free mode that rotates what you pre-selected, always on bar lines:
  - *Clips*: **Whole columns** (click column headers to include/exclude) or **Mix layers** (click individual cells; each
    layer picks independently → new combinations), every 4/8/16/32 bars.
  - *FX*: tick the FX presets it may use (or let each column's Look scene drive the FX), on their own interval.
  - *Layers*: optionally shuffle which of the selected layers are visible (never all hidden).
  - *Order*: in order, random, or **Follow the energy** (calm picks in breakdowns, intense picks after drops).
  - Changes instantly on drops; manual triggering still works and resets the countdown.
- **Safety** — the strobe limiter caps all flashing effects at 3 flashes/second by default (photosensitivity). You can raise
  or disable it in the Safety section; do so only if your audience and venue allow it.

Keyboard: **1–8** trigger columns · **T** tap · **F** flash · **B** blackout · **Space** resync downbeat · **Delete** remove the selected clip ·
**Esc** or **⌘.** exit all fullscreen outputs (works from any PulseDeck window) · **⌃⌘F** / double-click an output to toggle its
fullscreen · **⇧⌘E** Stage editor.

Shows are JSON files (`.pulsedeck`) with media stored as bookmarks, so moved files are still found. PulseDeck autosaves to
`~/Library/Application Support/PulseDeck/` and restores the last state on launch.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the internals.

## Roadmap

Done:

- [x] **Nicer installer.** A designed DMG window with a clear drag-to-Applications layout.
- [x] **Microphone mode.** Follow the music in the room, with input gain and tracking that copes with echo and crowd noise.
- [x] **Way more clips.** Banks, up to eight layers, and a searchable media library.
- [x] **Better screen mapping.** Test patterns, real-world sizes and gaps, and saved layouts for each venue.
- [x] **Projection mapping.** Corner pinning, curves, masks, separate surfaces and projector blending.
- [x] **Phone companion.** Run the show from a paired phone on the same Wi-Fi.
- [x] **Ableton Link.** Follow the tempo and bar of Ableton Live and other Link apps on the same network, and set the tempo
      for everyone when you choose to. Still to do: test it against Ableton Live itself.

Exploring:

- [ ] **PRO DJ LINK (Pioneer DJ / AlphaTheta).** In the app as an experimental, listen-only tempo source. Still to do: test it on
      real players.

Ideas and bug reports are welcome in [Issues](https://github.com/ItsLimitlezz/PulseDeck/issues).

## License

Copyright © 2026 LIMITLEZZ (ItsLimitlezz). PulseDeck is free software under the [GNU General Public License](LICENSE), version 3 or
(at your option) any later version. You may use, change, share and sell it; if you pass on a copy or your own version, you must offer
its full source code under the same licence. It comes with no warranty. Versions up to 1.1 were released under the MIT License.

As section 7(e) of the licence allows, no trademark rights are granted: the LIMITLEZZ name, wordmark, ZZ mark and app icon identify
LIMITLEZZ, so if you ship your own version, use your own name and artwork (`Sources/PulseUI/Brand.swift`, `scripts/make-icon.swift`). The bundled font (Hanken Grotesk) is under the
[SIL Open Font License](Resources/Fonts/OFL.txt).

PulseDeck includes two unmodified third-party libraries, compiled into the app (see
[`Sources/CAbletonLink/vendor`](Sources/CAbletonLink/vendor/README.md)):

- [Ableton Link](https://github.com/Ableton/link) 4.1.1, © Ableton AG, under the
  [GNU GPL, version 2 or later](Sources/CAbletonLink/vendor/link/LICENSE.md). PulseDeck uses it under version 3 or later.
- [Asio](https://github.com/chriskohlhoff/asio), © Christopher M. Kohlhoff, under the
  [Boost Software License 1.0](Sources/CAbletonLink/vendor/asio/LICENSE_1_0.txt).

Both notices are also inside the app, in `Contents/Resources/Licenses`.
