# Ableton Link: licence and design research

> **Update, 22 December 2026:** PulseDeck moved from MIT to GPL v3 or later (option B). Link can now be built in, and the
> brand terms were reworded as suggested below. The rest of this page was written while PulseDeck was still MIT.
>
> **Built, 22 December 2026:** Ableton Link is now a tempo source in PulseDeck. Where it differs from this page:
>
> - Link is compiled into the app (target `CAbletonLink`, used by `PulseAudio/AbletonLinkSource.swift`). There is no helper
>   program and no pipe, so the scripts sign nothing extra. They copy the Link and Asio notices into the app.
> - Link 4.1.1 and its Asio are vendored as unmodified headers in `Sources/CAbletonLink/vendor`. No private
>   `ASIO_VERSION_NAMESPACE` is set.
> - *Set for everyone* (set the session tempo) is in the first version. Detected tempo is still never sent.
> - New: while PulseDeck is alone it keeps the empty session at the tempo and bar it hears, so an app that joins later starts
>   in time. It never moves a live session: it founds a new one, seeded before it goes on the network, and renews it every
>   20 s. Link keeps the older of two sessions, so a DJ's own session always wins. `forceBeatAtTime` is not used.
> - Tap, nudge, ×2, ÷2 and 1 stay enabled. They move only PulseDeck, and the panel says so.
> - Link is one of three choices under *Tempo* (Audio, Ableton Link, PRO DJ LINK), not an Enabled/Disabled switch.
> - Tempo is accepted from 20 to 400 BPM, the external clock's range, not Link's 20 to 999. There is no separate Link
>   latency value.
> - The session is read 40 times a second. Link's callbacks are not used.
> - Start/stop sync is not used, as planned.
> - Not done yet: live tests with Ableton Live and LinkHut, and the permission prompt from a notarised DMG.

Researched 22 December 2026. No Link code was added to PulseDeck, and Ableton was not contacted.
This is not legal advice. **Fact** means a source says it. **Interpretation** is my reading.

## Short answer

**Recommendation:** run Link in a small, separate GPL helper program that ships inside PulseDeck.app and sends the app a
few plain numbers (BPM, beat time, bar position, peer count). PulseDeck stays MIT, the LIMITLEZZ brand terms stay as they
are, and forks can drop the helper. In the first version PulseDeck only follows the Link session.

**The decision for you:** are you happy to ship one separate GPL program inside the PulseDeck download, with its source
published next to it?

- **Yes:** build it as described below, on top of the external clock path being built for PRO DJ LINK.
- **No:** leave Link out for now and ask Ableton for a proprietary licence. Its price, terms and reply time are not public.

**Main legal risk:** no source guarantees that a helper counts as a separate program. The FSF's published criteria favour
this design, but it calls the question one for judges.

## 1. The licence today

### Link (macOS, Windows, Linux)

Facts:

- The [README](https://github.com/Ableton/link/blob/master/README.md) says Link "is dual licensed under GPLv2+ and a
  proprietary license".
- [LICENSE.md](https://github.com/Ableton/link/blob/master/LICENSE.md) says "either version 2 of the License, or (at your
  option) any later version". For proprietary apps: "please contact <link-devs@ableton.com>".
- The latest stable tag is 4.1.1. Version 5.0 is in beta (5.0b4, 17 December 2026). The licence files are the same in both.
- Link needs the standalone Asio library, which uses the Boost licence. The FSF lists that as
  [GPL compatible](https://www.gnu.org/licenses/license-list.html#boost).

### LinkKit (iOS) is no use on macOS

Facts, from the [Ableton Link SDK License v2.0](https://github.com/Ableton/LinkKit/blob/master/LICENSE.md):

- It is royalty-free, but only "to develop iOS applications" and to distribute "such iOS applications".
- It forbids giving away the SDK "or parts of it", reverse-engineering it, and breaking its UI guidelines.
- LinkKit's [README](https://github.com/Ableton/LinkKit/blob/master/README.md) says custom builds fall under the main Link
  licence.

Interpretation: it gives a Mac app no rights. It could matter for a future iPhone companion app, though not for an MIT repo
that wants to include the SDK itself.

## 2. The options

### What the GPL requires

Facts:

- FSF: modules that link to a GPL library may use GPL-compatible licences, "but the work as a whole must be licensed under
  the GPL" ([FAQ](https://www.gnu.org/licenses/gpl-faq.html#IfLibraryIsGPL)).
- The FSF calls the Expat licence, which is the MIT text PulseDeck uses,
  [compatible with the GPL](https://www.gnu.org/licenses/license-list.html#Expat).
- [GPLv2 section 3](https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt) requires source with binaries, including "the
  scripts used to control compilation and installation". Offering source from the same place as the download counts.

### Comparison

| Option | PulseDeck's source | The official DMG | Forks | Main catch |
|---|---|---|---|---|
| A. Link inside the app | MIT | GPL as a whole | Closed forks must remove Link | Brand terms conflict; needs new wording |
| B. Relicense to GPL | GPL | GPL | All new forks are GPL | Gains nothing over A for Link |
| C. Build flag, off by default | MIT | MIT, **no Link** | Anyone enabling it ships GPL | Most users never get the feature |
| **D. Separate helper** | **MIT** | **MIT app plus GPL helper** | **Keep or delete the helper** | **Separation is a legal judgement** |
| E. Ableton's proprietary licence | MIT, without Link's code | Ableton's terms | Probably need their own licence | Cost, terms and timing unknown |
| F. Own implementation | MIT, if truly independent | MIT | No restriction | Copyright and compatibility risk |

### A. GPL app, MIT source

This is allowed. PulseDeck's own files stay MIT and can be reused under MIT, but the built app with Link in it is GPL. The
download page, About window and `Info.plist` (now "MIT License") would have to say so.

### B. Relicensing

`main` has one author, ItsLimitlezz, so relicensing looks simple if that person owns everything. Copies already released
under MIT stay MIT. Option A already meets Link's terms, so there is no need for this.

### C. Build flag or plugin

- **Build flag:** a default build has no Link and stays MIT. A build with Link has the same duties as option A.
  [OpenDrop VJ](https://github.com/kushiemoon-dev/OpenDrop-VJ), an MIT VJ app, does this and keeps Link out of its
  released builds.
- **Plugin loaded into the app:** this does not avoid the GPL in the FSF's view. If plugins are dynamically linked, make
  function calls and share data structures, "[they form a single combined program](https://www.gnu.org/licenses/gpl-faq.html#GPLPlugins)".

### D. Separate helper process

Facts:

- FSF: "pipes, sockets and command-line arguments are communication mechanisms normally used between two separate programs".
  It warns that "exchanging complex internal data structures" could still make them one program, and that this is "a legal
  question, which ultimately judges will decide" ([FAQ](https://www.gnu.org/licenses/gpl-faq.html#MereAggregation)).
- [Carabiner](https://github.com/Deep-Symmetry/carabiner) is an existing GPL-2.0 program that wraps Link and serves other
  apps over a local TCP connection. That is a precedent for the design, not a legal ruling.

Interpretation: this is a good fit because PulseDeck needs only a few numbers, works fully without the helper, and would
use the same clock format for other sources. To keep the separation clear:

- Give the helper its own folder, Swift package, GPL licence file and build. The main `Package.swift` must not refer to it.
- Use a small, documented text protocol. Share no source files or memory.
- Publish the exact helper source, Link and Asio versions and build scripts on the same release page as the DMG.
- List the helper and its licence in the About window and *Read Me First*.

### E. Ableton's proprietary licence

Facts:

- The way to ask is an email to link-devs@ableton.com. In 2016 Ableton staff
  [confirmed that route](https://github.com/Ableton/link/issues/10) for non-GPL apps. In that thread, one developer was
  still waiting after more than two weeks.
- I found no public price, terms or typical reply time. The "free of charge" wording in the LinkKit licence covers iOS, and
  the similar line in Ableton's promotional guidelines does not describe this licence.

Interpretation: Link's source could not go in the public repo under MIT, and a licence for PulseDeck may not cover forks.

Questions for Ableton: cost; free open source apps; official binaries built from a public repo; forks; updates; branding
and termination. You could also ask whether they object to option D, though that is a courtesy and not a requirement.

### F. Independent implementation

**Is it documented?** Not officially. Ableton said in [issue 10](https://github.com/Ableton/link/issues/10) that "the code
is ground truth", that it wants one standard implementation, and in 2019 that this had not changed. The public docs explain
the concepts, not the messages. One [community write-up](https://github.com/westhom/AbletonLinkProtocol) from 2015–16 is
partial and has no licence.

**Do any exist?** Yes. I checked licences and stated origins, not quality:

| Project | Language | Licence | Origin |
|---|---|---|---|
| [Ollin](https://github.com/eaviles/Ollin/blob/main/Docs/Integration/Link.md) | Swift | MIT | Says it is independent, from "published protocol documentation" |
| [Flyback](https://github.com/markovcd/Flyback) | C# | MIT | No origin stated in the file I read |
| [SoundVisualizer](https://github.com/CaYatur/SoundVisualizer) | JavaScript | MIT | Listens for tempo only; does not join |
| [ableton-link-rs](https://github.com/anweiss/ableton-link-rs) | Rust | GPL-3.0 | Native Rust; full session support |
| [cantus-link](https://github.com/luis314159/cantus-daw/blob/master/docs/adr/0078-ableton-link.md) | Rust | GPL-3.0+ | Says it follows Ableton's source "file by file" |

[swift-link](https://github.com/fwcd/swift-link) is not independent. It wraps Ableton's code, and its MIT licence "only
applies to the Swift wrapper itself".

**Risks:**

- **Copyright.** The [EU Software Directive](https://www.legislation.gov.uk/eudr/2009/24) (recital 11) does not protect the
  "ideas and principles" behind interfaces, and [US law](https://www.law.cornell.edu/uscode/text/17/102) excludes any
  "system" or "method of operation". Neither allows copying or translating Ableton's code. A port of GPL code is still
  covered by the GPL, whatever licence label it carries.
- **Origin.** I could not reconcile Ollin's claim with Ableton saying no such protocol document exists. That does not show
  copying, but its MIT label should not be relied on without asking the author.
- **Clean-room work.** The author should work from network captures and a written spec, not Ableton's source. I read parts
  of that source for this report, so this research session should not write that code.
- **Patents and trademarks.** One web search found no Link patents. That is not a clearance search.
- **Compatibility.** Ableton warns that a misbehaving app "can ruin the session for everybody". We would have to keep up
  with new versions ourselves.

A listen-only version is not enough. Packets show the tempo, but matching the beat also needs clock measurements with a peer.

### The LIMITLEZZ brand exclusion

Facts:

- The README says the name, wordmark and ZZ mark "are not covered by" MIT. The ZZ mark and wordmark are drawn in
  `Sources/PulseUI/Brand.swift`, so they are compiled into the app.
- GPLv2 section 2(b) covers the work "as a whole". Section 6 bars "any further restrictions".
- GPLv3 section 7(e) expressly allows "declining to grant rights under trademark law".

Interpretation:

- **Options A, B and C with Link enabled: there is a conflict.** Keeping *trademark* rights is fine. The problem is that no
  *copyright* licence is given for artwork that is part of the GPL program, so others may be unable to redistribute it.
- **The fix for those options** is to license the artwork's copyright under MIT or GPL, reserve only the trademark, and
  choose GPLv3. That means giving up some control over the artwork.
- **Option D: no conflict**, if the helper is a separate program with no LIMITLEZZ artwork.

The bundled fonts are not a clear problem: the FSF describes the
[SIL Open Font License](https://www.gnu.org/licenses/license-list.html#SILOFL) as a free licence for fonts. A lawyer should
confirm this for options A–C, where the app itself becomes GPL.

### Who must answer what

- **A lawyer:** whether the helper is legally separate; the brand wording for options A–C; whether any independent
  implementation is clean.
- **Ableton:** proprietary terms, price, coverage of forks, and use of the badge.

## 3. Technical design

### Shape

```
Link network ⇄ LinkBridge (GPL helper: Link + small C++ code)
                    │ stdout: one short line per update      ▲ stdin: enable / quit
                    ▼                                        │
              PulseDeck reader → external clock → analysis thread → AudioFrameBus → renderers
```

Each message carries BPM, the host time of a beat, that beat's number, its position in the bar, the peer count and the
playing state. The external clock API was not yet visible in the PRO DJ LINK worktree, so names must be matched later.

**Pipe delay does not affect accuracy.** Link's Mac clock and PulseDeck's `HostClock` both use `mach_absolute_time`, which
all processes share. The helper sends *when* a beat happens, so a late message still describes the right moment. In a test
the two clocks agreed to within 1 µs.

### Mapping to BeatClock

At host time `now`, read the session with quantum 4:

```
bpm       = session tempo
b         = beatAtTime(now, 4)
t0        = now − b × 60 / bpm        (host seconds; Link uses microseconds)
barOffset = 0
offset    = Link latency setting
```

- **Bar position.** With quantum 4, Link's bar phase is the beat number modulo 4, so `barOffset = 0` puts "1" in the right
  place. Beat *numbers* differ between apps; only the phase is shared.
- **Switching source.** Clips, auto-advance and Auto VJ use the bar count. When switching clocks, shift the new count by a
  multiple of 4 beats to keep it close to the old one. This avoids a burst of clip changes.
- **Drift.** Link says beat progress may differ slightly from the displayed tempo. Send updates about 20–50 times a second
  and re-anchor `t0` each time.
- **Latency.** The existing slider mainly corrects audio capture delay, which Link does not have. Keep a separate Link
  value, starting at 0 ms, for projector delay.
- **Tempo range.** Link allows 20–999 BPM. Do not apply PulseDeck's detection range. The strobe limiter must still apply.

### Rules while Link is in charge

- Use Link when it is enabled **and** has at least one peer. Otherwise keep using the audio tracker.
- If peers vanish, hold the last clock briefly, then hand back to the tracker without a bar jump.
- Keep analysing audio for levels, kicks, sections and drops. `HopAnalyzer` can move the downbeat on a drop; that must not
  alter the Link clock.
- Disable TAP, ×2, ÷2, nudge and "1", or label them clearly. They must not secretly shift away from the session.
- PulseDeck fades to black when it hears no audio. With Link and no audio source, that would hide the visuals, so the
  external clock path needs a rule for this case.

### Follow only, or also set the tempo?

**Follow only at first.** In Link, any app's tempo change affects everyone. PulseDeck's detected BPM moves in small steps
and can land on half or double time. It may also be listening to the music that Link controls, which would create a loop.

- Never send detected BPM automatically.
- Later, add a deliberate "Set session tempo" action. "Share tempo" on the roadmap is only fully met then, and so is
  Ableton's test TEMPO-1, which expects an app to be able to change the tempo.
- Never use Link's `forceBeatAtTime`. Its own header calls it "anti-social".

**Start/stop sync:** leave it off at first. Later it could be an option that holds or fades visuals. Link says start/stop
changes should follow user actions, so silence in the audio must never send "stop". Skip Arrangement Sync and Link Audio.

### Building with SwiftPM

I built two throwaway packages outside this repo, with networking never enabled. Both compiled and ran:

- Link **4.1.1** with a small C++ wrapper around `Link.hpp`.
- Link **5.0b4** with Ableton's own C wrapper, `abl_link`.

What the helper needs:

- C++17; `LINK_PLATFORM_MACOSX=1`, `ASIO_STANDALONE=1`, `ASIO_NO_TYPEID=1` and a private `ASIO_VERSION_NAMESPACE`; header
  paths for Link and Asio.
- Link pinned to **4.1.1**, not the beta, with its matching Asio commit.
- Our own small wrapper. `abl_link` also brings in Link Audio, which PulseDeck does not need.
- `bundle.sh` and `package.sh` changes to build the helper, place it in the app and sign it **before** the app. Notarisation
  with a nested helper still needs a real test.

### Threads

- The helper has no audio thread, so it uses Link's *app* session functions. These may block and must never run on an audio
  callback. The *audio* functions are for one audio thread only.
- Link's peer, tempo and start/stop callbacks arrive on Link's own thread. Copy the value and return quickly.
- In PulseDeck, a reader task parses messages and hands the newest clock to the analysis thread. That thread stays the only
  writer to `AudioFrameBus`. Nothing touches the capture callback or waits on the pipe.
- If the helper crashes, PulseDeck falls back to the tracker and shows a message.

### Interface

- Label it **Ableton Link** in full, with **Enabled** or **Disabled**, as Ableton's
  [guidelines](https://github.com/Ableton/link/blob/master/Ableton%20Link%20Guidelines.pdf) ask. Default to disabled and
  remember the choice.
- Show the peer count: "No other apps found", "1 app connected", "3 apps connected". Show **LINK** as the tempo source only
  when Link is driving the clock.
- Do not draw or alter an Ableton logo; use only the supplied artwork.

### Local network permission

Facts, from [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy):

- Since macOS 15, apps need the user's permission for local network access, including multicast.
- The app should have `NSLocalNetworkUsageDescription` in `Info.plist`. PulseDeck has none today.
- Macs do not need the multicast entitlement that iOS does.
- If an app starts a helper, macOS treats the app as responsible, so the prompt should name PulseDeck.
- The first attempt may fail before the user answers, so the helper must retry.

Ask only when the user enables Link. If no peers appear, point to *Privacy & Security → Local Network*. PRO DJ LINK needs
the same permission, so one description should cover both. Link uses multicast address 224.76.78.75, port 20808.
Some venue or guest Wi-Fi may block this traffic, so test on real networks.

### Checks before release

- Unit tests: clock mapping, bar continuity when switching, lost peers, bad messages, helper crash.
- Live tests with Ableton Live and LinkHut on two machines, using Ableton's
  [test plan](https://ableton.github.io/link/#test-plan). Joining must not change an existing session's tempo (TEMPO-2).
- Test the permission prompt from a notarised DMG on a Mac that has never run PulseDeck.

## 4. Recommendation

Choose **option D, the separate GPL helper**, following the session only at first.

- It keeps PulseDeck MIT and needs no change to the brand terms.
- It uses Ableton's own library, which is the best route to compatibility.
- It works in the official download, unlike a build flag.
- It can be removed or replaced later without touching the rest of the app.

The costs are a second program to build, sign and support, a duty to publish its source with each release, and the
remaining legal uncertainty. If you want that settled first, ask a lawyer one question: "Is this helper a separate
program from the app?"

Build it after the external clock path lands.

## Sources

**Ableton:** [Link README](https://github.com/Ableton/link/blob/master/README.md) ·
[Link licence](https://github.com/Ableton/link/blob/master/LICENSE.md) ·
[Link.hpp](https://github.com/Ableton/link/blob/master/include/ableton/Link.hpp) ·
[abl_link.h](https://github.com/Ableton/link/blob/master/extensions/abl_link/include/abl_link.h) ·
[Link concepts and test plan](https://ableton.github.io/link/) ·
[UI guidelines](https://github.com/Ableton/link/blob/master/Ableton%20Link%20Guidelines.pdf) ·
[Issue 10: protocol documentation](https://github.com/Ableton/link/issues/10) ·
[LinkKit licence](https://github.com/Ableton/LinkKit/blob/master/LICENSE.md) ·
[LinkKit README](https://github.com/Ableton/LinkKit/blob/master/README.md) ·
[LinkKit docs](https://ableton.github.io/linkkit/)

**FSF:** [GPL FAQ](https://www.gnu.org/licenses/gpl-faq.html) ·
[Licence list](https://www.gnu.org/licenses/license-list.html) ·
[GPLv2](https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt) ·
GPLv3, read from the [SPDX copy](https://github.com/spdx/license-list-data/blob/main/text/GPL-3.0-or-later.txt) because
gnu.org timed out

**Law and Apple:** [EU Directive 2009/24](https://www.legislation.gov.uk/eudr/2009/24) ·
[17 USC 102](https://www.law.cornell.edu/uscode/text/17/102) ·
[Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)

**Other projects:** [Carabiner](https://github.com/Deep-Symmetry/carabiner) ·
[OpenDrop VJ](https://github.com/kushiemoon-dev/OpenDrop-VJ) · [Ollin](https://github.com/eaviles/Ollin) ·
[Flyback](https://github.com/markovcd/Flyback) · [SoundVisualizer](https://github.com/CaYatur/SoundVisualizer) ·
[ableton-link-rs](https://github.com/anweiss/ableton-link-rs) · [cantus-daw](https://github.com/luis314159/cantus-daw) ·
[swift-link](https://github.com/fwcd/swift-link) ·
[AbletonLinkProtocol](https://github.com/westhom/AbletonLinkProtocol)
