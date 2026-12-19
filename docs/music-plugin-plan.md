# Now-playing music plugin: plan

Status: plan only, no code. Written 2026-12-17 on macOS 26.3.1 (25D771280a).

Shows what is playing in Spotify, Apple Music, and YouTube or YouTube Music in a browser.
The collapsed notch gets artwork in the leading wing and an equalizer in the trailing wing.
The expanded panel gets a now-playing card with controls.

Claims cite the sources table at the end as `[S#]`. "Reported" means a third party says it and
nobody verified it on this Mac. "Verified" means checked in this repo or on this Mac.

## Recommendation

1. **Phase 1 (Spotify + Music)**: read track changes from the players' distributed notifications.
   They push title, artist, album, state and duration with no permission prompt and no polling
   [S6][S7][S8]. Use in-process AppleScript only for Spotify's artwork URL, Music's position and
   artwork, and the transport buttons. Those need one Automation grant per player.
2. **Phase 2 (browsers)**: read Safari, Chrome and Arc tabs (YouTube, YouTube Music) through
   `mediaremote-adapter` (BSD-3-Clause) [S1][S2]. It is the only route found that gives browser
   title, artwork and progress without an extension. It relies on undocumented macOS behaviour,
   so it is optional and the app works without it.
3. **Not planned**: the Spotify Web API, `execute javascript` in browsers, and a browser
   extension. Each one costs more than it adds (see "Sources considered").
4. **Fix packaging first**: `scripts/bundle-app.sh` ad-hoc signs with no stable designated
   requirement, and Info.plist has no `NSAppleEventsUsageDescription`. With both as they are,
   macOS can skip the Automation prompt entirely, and each rebuild loses the grant [S16][S17][S18].
5. **Ranking**: approval > question > now playing (only while playing) > working.
   See open question 1.

## 1. How to read now-playing on macOS 26

### 1.1 MediaRemote (private framework)

- **What happened.** Since macOS 15.4, `mediaremoted` answers now-playing reads only for clients
  whose bundle identifier starts with `com.apple.` or that hold
  `com.apple.mediaremote.now-playing-read-access` [S3][S4][S5]. A normal app calling
  `MRMediaRemoteGetNowPlayingInfo` gets nil. `MRMediaRemoteSendCommand` (play, pause, next)
  still works from any process [S3][S4]. The newer `MRNowPlayingRequest` is blocked the same
  way [S4].
- **Workaround.** `mediaremote-adapter` [S1] runs Apple's `/usr/bin/perl`, which macOS
  identifies as `com.apple.perl5`. Perl loads a small helper framework that reads MediaRemote
  and prints JSON lines to stdout. Commands are `get`, `stream` (diffed updates, push),
  `send`, `seek` and `test`.
  - Fields: title, artist, album, duration, elapsedTime, playbackRate, playing,
    bundleIdentifier, artworkData (base64), supportedCommands, and more [S1].
  - Reported working on macOS 26.3 [S9], on 26.6.1 with full Chrome/YouTube metadata and cover
    art [S10], and live-tested on macOS 27 by a contributor [S9]. Releases v0.7.7 to v0.9.1
    shipped from Sep to Nov 2026 [S9].
  - **License**: BSD-3-Clause (verified from the LICENSE file) [S1]. The fork
    `ejbills/mediaremote-adapter` is a Swift package with the same license [S2].
- **What it gives**: title, artist, album, artwork, progress (elapsed + timestamp + rate) and
  controls, for any player that publishes to the system, browsers included.
- **Permissions**: none. No TCC prompt.
- **Cost**: one long-lived perl process with push updates. `elapsedTime` arrives only on
  changes, so the UI extrapolates from elapsed + timestamp + rate [S10][S11].
- **Failure modes**:
  - Apple closes the `com.apple.` door, perl stops loading unsigned libraries, or
    `/usr/bin/perl` stops shipping. Apple marked scripting runtimes deprecated in 10.15 [S4].
  - `stream` follows only the app that macOS picks as "now playing". Other players need
    `get --bundle-id` polling, and those reads have no artwork [S9].
  - Artwork can arrive late [S1].
  - The first `stream` line is an empty payload. Treat it as "unknown", not "nothing playing"
    [S10].
  - The README warns the CLI may change between minor versions [S1]. Pin a tag.
  - `test` briefly fakes a now-playing entry [S4], so run it only after a failure.
- **Other routes, rejected**:
  - `MediaRemoteWizard` [S12] injects into `mediaremoted` and needs SIP off.
  - `nowplaying-cli` reportedly returns elapsedTime 0 on 15.4+/26 [S9].

### 1.2 `MPNowPlayingInfoCenter`

This API publishes your own app's now-playing info. It does not read other apps [S13][S9].
It is not a source for this plugin.

### 1.3 Spotify: distributed notification + AppleScript

- **Push**: Spotify posts `com.spotify.client.PlaybackStateChanged` on track and state changes.
  `userInfo` holds Name, Artist, Album, Duration, Playback Position, Player State and Track ID
  [S6][S7][S8].
  - Observing a distributed notification needs no TCC grant [S8].
  - Field names come from 2013 logs and current open-source code. Verify them on this Mac in
    the Phase 1 spike, including whether Duration is in ms.
- **Pull (AppleScript dictionary)**: `player state`, `player position`, and on `current track`
  `name`, `artist`, `album`, `duration` (ms) and `artwork url`. Commands are `playpause`,
  `next track`, `previous track` and `set player position` [S14].
- **Permissions**: the pull and the commands need Automation (`kTCCServiceAppleEvents`) for
  ShibaNotch → Spotify, prompted once.
- **Cost**: zero at idle. One script per track change to fetch the artwork URL. Artwork is a
  public HTTPS image, so it costs one download per track.
- **Failure modes**:
  - `tell application "Spotify"` launches Spotify if it is closed. Guard every call with
    `NSRunningApplication`.
  - Automation can be denied (-1743).
  - Ads show up as tracks.
  - The notification does not fire on seek. Re-read position when the panel opens.

### 1.4 Apple Music: distributed notification + AppleScript

- **Push**: `com.apple.Music.playerInfo` carries Name, Artist, Album, Total Time (ms),
  Player State and PersistentID, with no permission needed [S6][S7][S8].
- **Pull**: `player position` and `raw data of artwork 1 of current track`. Music has no artwork
  URL [S4].
  - Streamed tracks that are not in the library often return no artwork data, or return it only
    after several seconds [S15][S19].
  - Lyric Fever calls its macOS 26 Music artwork workaround "buggy" [S4].
  - Plan: retry for a few seconds, then show a placeholder. Do not use the iTunes Search API
    fallback, which has no SLA and per-storefront differences [S19].
- **Permissions**: Automation for ShibaNotch → Music.
- **Cost and failure modes**: the same as Spotify, plus the artwork gaps above.

### 1.5 Spotify Web API

- It needs OAuth with PKCE, a registered client ID, and polling. There is no push for player
  state [S20].
- **February 2026**: Development Mode now requires a Premium account for the app owner, allows
  one client ID per developer and up to 5 users, and applies tighter quotas and
  `QUOTA_EXCEEDED` bans [S21][S22][S20].
- `/me/player/currently-playing` and the player controls are still available [S22].
- **Verdict**: the desktop app already gives the same data locally with no account. Only
  playback on another device (phone, speaker) would justify the Web API. Not planned.

### 1.6 YouTube / YouTube Music in a browser

| Route | Gives | Permissions | Problems |
|---|---|---|---|
| AppleScript tab title/URL (no JS) | Tab title (≈ song title) and URL (video id) | Automation per browser | No artist split, no progress, no artwork (except a thumbnail guessed from the video id), cannot tell which tab is audible |
| AppleScript `execute javascript` | Anything in the DOM, plus clicking controls | Automation, plus "Allow JavaScript from Apple Events" per Chrome profile; Safari asks for a password [S23][S24][S25] | Any process with the Automation grant can then run JS in every tab, banking included [S25]. Arc returns no values [S24]. Firefox is unsupported. DOM selectors break. |
| Extension + Media Session API | `navigator.mediaSession.metadata` and position, with push [S26][S27] | Install the extension. Chrome needs a native messaging host manifest in `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/` [S28] | One extension per browser family. Safari needs an Xcode-built containing app, and ad-hoc builds need "Allow Unsigned Extensions" [S29]. Not every site sets Media Session. |
| MediaRemote via adapter | Browser Media Session data, which Chrome and Safari forward to the system: title, artist, artwork, progress [S10] | None | The fragility from 1.1 |
| Pear Desktop API (YouTube Music app) | Full state over WebSocket | Pear's API plugin and a token | Third-party app. boring.notch broke when Pear changed its auth [S30]. Not a browser. |

**Verdict**: the adapter gives the most for the least. Browsers already forward Media Session
to the system, so the adapter reads what an extension would read, without installing one.

## 2. Prior art

| Project | License | How it reads now-playing | Notes |
|---|---|---|---|
| boring.notch [S31][S32][S33] | GPL-3.0 (verified) | One controller per source behind `MediaControllerProtocol`: MediaRemote via mediaremote-adapter `stream`; Spotify and Music via distributed notification + AppleScript; YouTube Music via the Pear Desktop API | The closest match to this plan. GPL-3.0, so read for ideas only and copy no code. Its YouTube Music path broke on a Pear auth change [S30]. |
| Ledge [S4] | GPL-3.0 (per author) | AppleScript for Music and Spotify, a perl helper for everything else | Every private symbol is looked up at runtime, so a missing one turns the feature off instead of crashing. |
| Remolo [S11] | closed | A custom perl bridge; commands as media-key events; a 5 s safety re-read with extrapolation between reads | Treats the bridge as optional and restarts it with exponential back-off. |
| Notcher [S8] | not checked | Distributed notifications first, AppleScript for position | Confirms notifications need no permission. |
| Music Presence, nowplaying-cli, SketchyBar, Lyric Fever [S4] | various | Broke on 15.4; most recovered through mediaremote-adapter | |

This plan copies no code from any of them. mediaremote-adapter is the only candidate for vendoring,
and BSD-3 allows that with the notice kept.

## 3. Design

### 3.1 Where it ranks: `WingActivity`

`Sources/NotchCore/WingActivity.swift` shows one activity, highest priority first. Today it ranks
`waitingForApproval > needsInput > working`. Proposed order:

```
waitingForApproval > needsInput > nowPlaying (isPlaying only) > working
```

- Approvals and questions are calls to action, so they always win (shiba's stated wish).
- **Music above working**: agents are in `.working` most of the time. Ranked below it, music
  would almost never show. Working sessions stay visible in the expanded panel and in the
  spoken summary. This is open question 1.
- Paused or stopped music produces no case, so the wings fall back to `working` or disappear.
- The new case carries only what changes the wing: the source, so it can pick the artwork, and
  a track identity, so a new track cross-fades. Position and artwork `Data` stay out.
  `NotchViews.swift:61` animates on `value: model.wingActivity`, so a ticking position would
  re-animate the wings every update.
- `current(for:)` gains a `nowPlaying: NowPlaying?` parameter. It stays a pure function in
  NotchCore (no AppKit) and stays unit-testable.

### 3.2 Collapsed wings

- **Leading**: artwork, clipped to a rounded rect, sized like `MiniAvatar`. With no artwork, a
  source glyph (SF Symbol `music.note`) with a tint per source.
- **Trailing**: a 3-bar equalizer.
  - This conflicts with two existing comments. `Avatars.swift:81` and `NotchViews.swift:153` say
    the collapsed wing is "deliberately static so a dismissed notch never nags" and runs "no
    repeating effect".
  - Proposal: animate only while playing **and** collapsed, freeze on pause, and show static
    bars under Reduce Motion. The bars are driven by a clock, not by audio levels. Real levels
    would need an audio tap and a permission. This is open question 2.
- **Accessibility**: the spoken summary adds "Playing <title> by <artist> in Spotify".
- **Overlap**: the `notch-pixel-avatars` session is changing the leading-wing avatar right now.
  Land the music wing after it, and rebase onto its `MiniAvatar` changes.

### 3.3 Expanded panel: now-playing card

- One row above the sessions section, shown only when a source reports a track:
  - artwork (48 pt)
  - title (1 line) and artist (1 line)
  - source label ("Spotify", "Music", "YouTube · Chrome")
  - progress bar with elapsed / total
  - previous / play-pause / next
- Progress extrapolates locally from `elapsed + (now − timestamp) × rate`, drawn with
  `TimelineView` only while the panel is expanded. There is no timer while collapsed.
- Buttons are disabled when the source reports that a command is not supported (adapter
  `supportedCommands` [S9]).
- Clicking the artwork brings the source app forward, using the same pattern as
  `SessionFocuser`.
- No seek scrubber, volume, shuffle or like button. Nobody asked for them.

### 3.4 Architecture

```
NotchCore (pure, Codable, tested)
  NowPlaying            title, artist, album, duration, elapsed, timestamp, rate, isPlaying,
                        source (spotify | music | browser(bundleID)), artworkKey
  NowPlayingSelector    picks the active one from all sources' latest values
  WingActivity          + case nowPlaying(source:, trackKey:)

ShibaNotch (AppKit)
  protocol NowPlayingSource: AnyObject {
      var id: SourceID { get }
      var updates: AsyncStream<NowPlaying?> { get }   // push; nil = nothing from this source
      func artwork(for: NowPlaying) async -> NSImage?
      func send(_ command: TransportCommand) async throws  // playPause, next, previous
  }
  SpotifySource         DistributedNotificationCenter + NSAppleScript (in-process)
  MusicSource           DistributedNotificationCenter + NSAppleScript (in-process)
  MediaRemoteSource     Phase 2: perl adapter `stream` child process + in-process
                        MRMediaRemoteSendCommand for controls
  NowPlayingCoordinator owns the sources, feeds NowPlayingSelector, publishes to AppModel
```

- **Selection rule** (`NowPlayingSelector`, pure):
  1. The source that is playing wins.
  2. If several are playing, the one that most recently changed to playing wins.
  3. If none is playing, keep the last one paused for 30 s so the card does not vanish when you
     pause, then drop it.
  4. In Phase 2, ignore adapter reports for Spotify or Music while their dedicated source is
     live, so a track is not shown twice.
- **Commands go to the source that produced the track.** Spotify and Music use AppleScript. The
  adapter source uses `MRMediaRemoteSendCommand`, which still works unentitled [S3][S4].
- **AppleScript runs in-process** with `NSAppleScript` on a background actor, not by spawning
  `osascript` (one process per call [S4]). Spawned children are attributed to the wrong TCC
  client. ScriptingBridge would need generated headers and gives nothing more for five
  properties.
- **Idle CPU budget**: 0 % with nothing playing.
  - The notification observers are idle until a player posts.
  - No polling timers.
  - Phase 2 adds one perl process that blocks on reads. Target under 0.1 % CPU and under 15 MB
    RSS, measured in Phase 2.
  - While playing and collapsed, the only work is the equalizer animation. Target under 1 % CPU
    on Apple Silicon, measured in Instruments.
  - While expanded, `TimelineView` redraws the progress bar once a second.
- **Agent-native**:
  - `GET /state` adds a `nowPlaying` object (the Codable `NowPlaying`, with no artwork bytes)
    to the private `Snapshot` in `AppModel.swift:313`.
  - Controls over HTTP are left out until someone asks for them (no speculative features). If
    they are wanted later, add `POST /now-playing/command {"command":"next"}`.
- **Dependencies**:
  - Phase 1 adds none. It uses AppKit, Foundation and `NSAppleScript`.
  - Phase 2 vendors mediaremote-adapter at a pinned tag, built from source in `bundle-app.sh`
    (perl script + `MediaRemoteAdapter.framework` in `Contents/Resources`, not linked). Keep
    the BSD-3 notice in `THIRD_PARTY_NOTICES`.
  - Justification: it is the only way to read browser media without an extension.
  - Do not use the ejbills Swift-package fork. It needs Xcode "Embed & Sign" [S2], and this
    repo is SwiftPM with a shell bundler.
  - The adapter does not exist under `swift run`, so `MediaRemoteSource` reports "unavailable"
    there.

### 3.5 Permissions UX

- **Packaging prerequisite (Phase 1, task 1)**:
  - Add `NSAppleEventsUsageDescription` ("ShibaNotch reads the current track and sends
    play/pause to Spotify and Music.") to the Info.plist in `bundle-app.sh`. Without it, macOS
    can deny the request silently [S17][S18].
  - Sign with a stable designated requirement:
    `codesign --force --sign - -r='designated => identifier "dev.shiba.notch"'`. An ad-hoc cdhash
    changes on every build, and each new build loses the grant [S16][S17].
  - The hardened runtime is not on, so the `com.apple.security.automation.apple-events`
    entitlement is not needed [S18]. If hardened runtime is ever enabled, add it.
- **When to prompt**: never at launch. The first Spotify or Music notification shows the card
  from notification data, which needs no grant. The first AppleScript call (artwork or a button
  press) triggers the Automation prompt, so the prompt follows an action the user can link to
  it.
- **Denied (-1743)**:
  - The source keeps working from notifications: title, artist and play state.
  - Artwork becomes a placeholder and progress is hidden.
  - Buttons fall back to `MRMediaRemoteSendCommand`. It needs no grant and reaches whichever app
    macOS picked as now playing [S3][S11], which is almost always the one shown.
  - The card shows one small line, "Allow Automation for artwork", which opens
    `x-apple.systempreferences:com.apple.preference.security?Privacy_Automation`.
  - Never re-prompt. macOS will not show it again anyway; only `tccutil reset AppleEvents
    dev.shiba.notch` does.
- **Phase 2**: no prompt. If the adapter fails, log once, restart with back-off up to 60 s, and
  stop after repeated failures. Browser music then does not show. Nothing else changes.
- **Testing**: under `swift run`, TCC attributes Apple Events to the parent terminal or the
  Claude app. Test permission UX only from `build/ShibaNotch.app`.

## 4. Phased delivery

### Phase 1: Spotify + Music (estimate 2–3 days)

1. Packaging fix: plist key and stable signature (½ day, including re-grant testing).
2. Spike (½ day): log both notifications' `userInfo` on this Mac. Confirm the keys, units, and
   whether the Spotify notification fires on pause and seek.
3. NotchCore: `NowPlaying`, `NowPlayingSelector`, the `WingActivity` case and ranking,
   `Snapshot.nowPlaying`.
4. ShibaNotch: `SpotifySource`, `MusicSource`, `NowPlayingCoordinator`, the wing views, and the
   card.

Tests:
- **Unit (NotchCore)**:
  - The ranking table: each session phase × playing/paused/nil.
  - Selector rules: two playing, the 30 s paused grace, a source going nil.
  - Progress extrapolation at rate 0 and rate 1.
  - Notification `userInfo` → `NowPlaying` parsing from fixture dictionaries: missing keys,
    Duration in ms vs s, empty title, ads.
  - `/state` JSON shape.
- **Manual (bundled app)**:
  - First prompt for each player.
  - Deny → degraded card → re-enable in Settings.
  - A rebuild keeps the grant.
  - Spotify closed: no launch on any code path.
  - A streamed Music track: artwork retry, then placeholder.
- **Perf**: Activity Monitor at idle with nothing playing (0 % target). Instruments while
  playing collapsed (< 1 %).

### Phase 2: browsers via mediaremote-adapter (estimate 2 days)

1. Build the adapter from a pinned tag in `bundle-app.sh` (clang directly, as Onyx did, so cmake
   is not needed [S10]). Add the license notice.
2. `MediaRemoteSource`:
   - Spawn `perl … stream`. Parse diffed JSON lines.
   - Handle the empty first payload.
   - Restart with back-off. Terminate the child on app quit.
3. Selector rule 4 (deduplicate against Spotify and Music).

Tests:
- **Unit**:
  - Diff-merge of stream payloads from recorded fixtures: full, diff, key-to-null, empty first
    line.
  - Base64 artwork decode.
  - Back-off schedule.
- **Manual**:
  - YouTube in Safari, Chrome and Arc.
  - YouTube Music in Chrome.
  - Two tabs playing.
  - Kill perl: the source restarts and the rest of the app is unaffected.
  - A build with the adapter missing: the source reports unavailable.
- **Perf**: perl RSS and CPU at idle.
- **Canary**: after each macOS update, run the adapter's `test` command once by hand. Do not run
  it automatically, because it fakes a now-playing entry.

### Phase 3: only if Phase 2 breaks

A Chrome extension that reads `navigator.mediaSession` and talks to a native messaging host
[S27][S28]. Do not build it before the adapter fails.

## 5. Open questions for shiba

1. **Music vs working in the wings.** Recommend: music above working, below approval and
   question. Otherwise music almost never shows while agents run. Alternative: working above
   music, so music shows only when no agent is busy.
2. **Animated equalizer in a collapsed wing.** It breaks the current "static when collapsed"
   rule. Recommend: animate only while playing, static under Reduce Motion, and a setting to
   freeze it if it nags.
3. **Phase 2 at all?** It depends on undocumented behaviour that Apple has broken before.
   Recommend: yes, as an optional source, because browser YouTube is half the ask and every
   alternative is worse.
4. **Prompt timing.** Recommend: prompt on the first artwork fetch or button press, not at
   launch, and show the track from notifications before any grant.
5. **Spotify on other devices (phone, speaker)?** Only the Web API covers that, and it needs
   Premium and an OAuth app. Recommend: no.
6. **The paused card.** Recommend: keep it 30 s after pause, then hide it. Alternative: keep it
   until the player quits.
7. **HTTP controls** (`POST /now-playing/command`)? Recommend: not until an agent needs them.

## 6. Checks not run

- Context7 returned "monthly quota exceeded" on 2026-12-17. Library docs come from the vendors'
  own pages through Exa instead.
- GitHub API metadata (stars, push dates) was rate-limited from the sandbox. Licenses were
  verified from the LICENSE files ([S1], [S31]). The Ledge license is per its author [S4].
- None of the notification keys, AppleScript properties or adapter fields were run on this Mac.
  The Phase 1 and 2 spikes cover them.

## Sources

Accessed 2026-12-17 unless a date is given.

| ID | Source | Date |
|---|---|---|
| S1 | ungive/mediaremote-adapter README and LICENSE (BSD-3-Clause) — https://github.com/ungive/mediaremote-adapter | accessed |
| S2 | ejbills/mediaremote-adapter (Swift package fork, BSD-3) — https://github.com/ejbills/mediaremote-adapter | accessed |
| S3 | Lyric Fever issue #94, Mx-Iris's analysis of `mediaremoted` in 15.4 — https://github.com/aviwad/LyricFever/issues/94 | 2025-03-23 |
| S4 | Ege Mert Balcik, "Why Mac now-playing apps stopped working in macOS 15.4" — https://egemertbalcik.com/notes/now-playing-apps-macos-15-4/ | 2026-11-03 |
| S5 | fastfetch wiki, Media module (bundle id / codesign prefix rule) — https://github.com/fastfetch-cli/fastfetch/wiki/Modules-Media | accessed |
| S6 | Cory Wiles, "Now Playing with Spotify and iTunes" (notification payload dumps) — https://blog.corywiles.com/now-playing-with-spotify-and-itunes | 2013-04-08 |
| S7 | Lyric Fever DeepWiki, Spotify and Apple Music integration — https://deepwiki.com/aviwad/LyricFever/4.2-spotify-integration, https://deepwiki.com/aviwad/LyricFever/4.3-apple-music-integration | 2026-01-30 |
| S8 | Notcher `SystemMediaProvider.swift` ("zero permissions required") — https://github.com/derrick-kello/notcher/blob/main/notcher/Core/Services/SystemMediaProvider.swift | accessed |
| S9 | deckd issue #56, research + 2026-12-16 update (adapter status, macOS 26.3 / 27, `--bundle-id`, supportedCommands) — https://github.com/jonocodes/deckd/issues/56 | 2026-12-16 |
| S10 | Onyx spike B, mediaremote-adapter on macOS 26.6.1 — https://git.scarriffle.com/Scarriffle/onyx/commit/41ee3cc1745244094d8ab80ca45ab52e6757ad48 | 2026-08-10 |
| S11 | Remolo, "Reading Now Playing on macOS 15.4 and later" — https://remolo.app/blog/now-playing-macos-15-4 | 2026-10-06 |
| S12 | Mx-Iris/MediaRemoteWizard (needs SIP off) — https://github.com/Mx-Iris/MediaRemoteWizard | accessed |
| S13 | Apple, MPNowPlayingInfoCenter — https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter | accessed |
| S14 | boring.notch `SpotifyController.swift` (Spotify dictionary properties in use) — https://github.com/theboredteam/boring.notch/blob/main/boringNotch/MediaControllers/SpotifyController.swift | accessed |
| S15 | Atoll PR #357, Music artwork empty for streamed tracks — https://github.com/Ebullioscopic/Atoll/pull/357 | 2026-03-26 |
| S16 | NousResearch/hermes-agent PR #73681, stable ad-hoc DR keeps TCC grants — https://github.com/NousResearch/hermes-agent/pull/73681 | 2026-07-28 |
| S17 | warp-command-runner CHANGELOG 6.0.2–6.0.3 (cdhash drift, missing usage string = silent deny) — https://github.com/M-Pineapple/warp-command-runner/blob/main/CHANGELOG.md | 2026-05-16 |
| S18 | t3code issue #21282 (hardened runtime needs apple-events entitlement + usage string) — https://github.com/pingdotgg/t3code/issues/21282 | 2026-11-04 |
| S19 | Roon community, Arco thread (Music artwork late for streamed tracks, iTunes lookup trade-offs) — https://community.roonlabs.com/t/another-way-of-playing-apple-music-in-roon/325471/273 | 2026-11-22 |
| S20 | Spotify, Control Playback tutorial (Premium, polling, 429 / QUOTA_EXCEEDED) — https://developer.spotify.com/personal/documentation/web-api/tutorials/control-playback | accessed |
| S21 | Spotify, "Update on Developer Access and Platform Security" — https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security | 2026-02-06 (updated 2026-03-09) |
| S22 | Spotify, Web API changelog February 2026 — https://developer.spotify.com/personal/documentation/web-api/references/changes/february-2026 | 2026-02 |
| S23 | Chromium, "Information for Third-party Applications on Mac" — https://www.chromium.org/developers/applescript/ | accessed |
| S24 | cua-driver WEB_APPS.md (browser `execute javascript` matrix, Arc no return values, Safari password) — https://github.com/aaaaqwq/agi-super-team/blob/main/skills/cua-driver/WEB_APPS.md | accessed |
| S25 | terrylica gist, Chrome "Allow JavaScript from Apple Events" (per-profile, security cost) — https://gist.github.com/terrylica/d42b26ea559c0c6d8c46b95579102188 | accessed |
| S26 | MDN, Media Session API — https://developer.mozilla.org/en-US/docs/Web/API/Media_Session_API | 2024-08-07 |
| S27 | MDN, `MediaSession.setPositionState()` — https://developer.mozilla.org/en-US/docs/Web/API/MediaSession/setPositionState | 2025-06-23 |
| S28 | Chrome for Developers, Native messaging — https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging | 2026-09-16 |
| S29 | Apple, WWDC20 "Meet Safari Web Extensions" and "Packaging a web extension for Safari" — https://developer.apple.com/videos/play/wwdc2020/10665/, https://developer.apple.com/documentation/safariservices/packaging-a-web-extension-for-safari | 2020-06-23 / accessed |
| S30 | boring.notch issue #1457, YouTube Music via Pear Desktop broke on auth change — https://github.com/TheBoredTeam/boring.notch/issues/1457 | 2026-08-16 |
| S31 | boring.notch README and LICENSE (GPL-3.0) — https://github.com/TheBoredTeam/boring.notch | accessed |
| S32 | boring.notch `NowPlayingController.swift` (adapter `stream` + `MRMediaRemoteSendCommand`) — https://github.com/theboredteam/boring.notch/blob/main/boringNotch/MediaControllers/NowPlayingController.swift | accessed |
| S33 | boring.notch PR #460, per-source media controllers — https://github.com/TheBoredTeam/boring.notch/pull/460 | accessed |
