# Groove: notes for agents

Groove is an Apple-native music player for self-hosted music servers. It looks and feels like
Apple Music, plays the library bit for bit, and talks to the server directly. There is no
account, no cloud and no backend of its own.

- **Today:** a tvOS 26 app (SwiftUI, Swift 6 strict concurrency, XcodeGen) for
  Navidrome/Subsonic/OpenSubsonic servers.
- **Planned:** iPhone, iPad and Mac versions, and more servers (Plex first).
- **Repository:** public on GitHub, MIT licensed. Read `README.md` for the feature list and the
  sound path.

Personal setup lives in `CLAUDE.local.md`, which is gitignored: the Apple TV id, the server and
the owner's working preferences. Read it too if it exists.

## Map

| Where | What |
|---|---|
| `Sources/Groove/Core/Subsonic.swift` | `SubsonicClient`: auth (token + salt), every server call, cover/stream URLs |
| `Core/Models.swift` | Song, Album, Artist, Playlist, SearchResult; lenient decoding; drops `isExternal` items |
| `Core/AudioEngine.swift`, `AudioSession.swift`, `TrackLoader.swift` | AVAudioEngine player: gapless, crossfade on 2 decks, mastering SRC, 5.1 |
| `Playback.swift` | Queue, transport, now-playing info, `MPRemoteCommandCenter`, scrobbling |
| `Core/MyLibrary.swift` | "Your library": the whole server minus the artists you hid, and your pins; per server, in UserDefaults + iCloud KVS |
| `Pins.swift` | `Pin` (song, album, artist, playlist), the Pin/Unpin menu item, the Pinned tiles on Home |
| `Core/WeeklyMixes.swift` | Made for You mixes built on the device, saved per ISO week + server + scope |
| `Core/CoverCache.swift`, `CoverImage.swift` | Cover cache (memory + disk, keyed by id and pixel bucket; URLs carry a fresh salt) |
| `CoverPalette.swift` | 6 cover colors for the Now Playing background (vivid hues first, then region averages) |
| `RootView.swift` | Tabs, Settings, tab-reselect (pop to top), the Now Playing cover and button |
| `NowPlayingView.swift` | Now Playing: idle mode, the remote watcher, the lava-lamp `Background` |
| `NowPlayingButton.swift` | The Now Playing circle left of the tab bar (cover + bars; widens on focus); follows the system tab bar's frame each frame. Now Playing itself is a full-screen cover. |
| `Timeline.swift` | Progress bar: click = prev/next, hold = ±10 s repeating, slide = scrub on lift |
| `HomeView.swift`, `MixViews.swift`, `LibraryView.swift`, `AlbumView.swift`, `ArtistView.swift`, `PlaylistViews.swift`, `SearchView.swift`, `TrackList.swift` | Pages |
| `AlbumCard.swift` | `Tile`, `Shelf`, `Layout`, `Route`; `RowButtonStyle.swift` is the list row platter |
| `DebugHooks.swift` | `GROOVE_TEST_*` launch variables, debug builds only |
| `scripts/icon.swift` | Draws the app icon (a beamed triplet, white on orange) and writes `Assets.xcassets`: layered icons + Top Shelf. Our own drawing: SF Symbols may not be used in app icons. Rerun after changing it. |

## Build, test, look

- **Generate the project:** `scripts/tv.sh gen`. Run it after adding or removing files (XcodeGen).
  `Groove.xcodeproj` is generated and gitignored.
- **Build and test:** `scripts/check.sh` builds and runs the unit tests (it skips the UI-test
  driver). It must print "Groove builds and its tests pass."
- **Simulator:** `scripts/tv.sh sim`. The simulator stays signed in through its Keychain;
  `scripts/sim-signin.sh` signs it in again.
- **See the app:** `scripts/drive.sh OUT_DIR "steps" [GROOVE_TEST_X=value ...]` presses the Siri
  Remote in the simulator through XCUITest and saves screenshots.
  - Steps: `up down left right select menu playpause` (each may end in `*N`), `hold`,
    `hold:right:3`, `wait:S`, `shot:NAME`, `tree:NAME` (the accessibility tree as text: what is
    on screen and what has focus).
  - Screenshots are 3840×2160. Shrink them with `sips -Z 1000` before reading them.
- **Test hooks:**
  - `GROOVE_TEST_PLAY=random|album:<id>|search:<word>` searches album names, so use one word.
    Spaces break `drive.sh`.
  - `GROOVE_TEST_PANEL=lyrics|upNext|audio|none`
  - `GROOVE_TEST_OPEN=album:<id>|artist:<id>|playlist:<id>`
  - `GROOVE_TEST_TRACK`, `GROOVE_TEST_SEEK_END`, `GROOVE_TEST_SCRIPT`
  - `GROOVE_TEST_SEARCH=words_with_underscores` logs the artists and albums Search would show.
    Hooks log at info level: `xcrun simctl spawn booted log show --last 3m --info --predicate
    'subsystem == "com.bbergle.groove" AND category == "test"'` (without `--info` nothing shows).
  - Test runs never scrobble.
- **Animations:** record with `xcrun simctl io booted recordVideo --codec h264 --force out.mp4`
  (stop it with SIGINT), then make a contact sheet:
  `ffmpeg -i out.mp4 -vf "fps=4,scale=480:-1,tile=8x8" -frames:v 1 sheet.png`.
  If simctl says "A recording is already in progress", compare screenshots taken a few seconds
  apart instead.
- **Real Apple TV:** `scripts/tv.sh device <id>`.
  - It builds Release, signs with the team in `team.local`, installs and launches.
  - `xcrun devicectl device process launch --console --terminate-existing --device <id>
    com.bbergle.groove` shows the app's stdout, but not os_log. For device-only bugs, add
    temporary `FileHandle.standardOutput` trace lines, then remove them.
  - `xcrun devicectl device capture` can take a screenshot of the TV.
- **The simulator can't fake** swipes or touches on the clickpad, the real play/pause button,
  HDMI multichannel output, or anything the Siri Remote's touch surface does. The owner checks
  those on the TV.

## Invariants (cite as "invariant #N"; numbers are stable)

1. **The sound path stays bit for bit.**
   - No resampling unless the hardware rate differs. When it does, use Apple's mastering
     converter.
   - No ReplayGain unless it is switched on.
   - Codecs Apple can't decode are transcoded to FLAC on the server, never by bundled decoders.
2. **Multichannel needs an explicit `mainMixer → outputNode` connection** built from
   `AVAudioSession.sampleRate` / `outputNumberOfChannels`.
   - The output node reports a stale format until the engine restarts.
   - The layout comes from the HDMI port's channel labels.
   - 5.1 FLAC tagged WAVE_5_1_B is relabeled to MPEG_5_1_A.
3. **Pausing pauses the AVAudioEngine itself**, not only the player nodes. tvOS decides whether the
   play/pause button means Play or Pause by whether sound is going out.
4. **Siri Remote facts** (from tests on the device):
   - The play/pause button arrives as an `MPRemoteCommand`, not `onPlayPauseCommand`.
   - `onMoveCommand` fires once, on release, for clicks and swipes alike.
   - `onKeyPress` gets no remote arrows.
   - Only Buttons get the center click. A select press never reaches a window gesture recognizer
     while a SwiftUI Button has focus.
   - The tab bar is UIKit's (`UITabBarButton` in `UITabBar`). Read focus as a press *begins*;
     by its end tvOS has moved focus.
5. **Window-level recognizers:**
   - Take presses only, unless touches are the point. A thumb resting on the clickpad sends
     touches all the time.
   - A recognizer that begins on touch must let go at once (`isEnabled = false; true`) so it
     doesn't hold up other presses.
   - Gate them with `gestureRecognizerShouldBegin` so focus moves normally elsewhere.
6. **Now Playing idle:**
   - Now Playing is a full-screen cover (no tab bar). After 6 s of no presses while playing, the
     buttons fade, then the cover grows. Focus moves to the timeline first.
   - Waking, the content settles before the buttons return.
   - Up, down and select only wake. Left and right act at once: a click skips and leaves the
     screen as it is (hidden stays hidden); holding to scrub shows the controls.
   - Pausing shows the controls; playing again restarts the idle wait without showing them.
   - The buttons go through `act { }` so a click while hidden only wakes. Menu wakes first, then
     closes Now Playing.
7. **Never morph text through a width change.** Keep the column width fixed while things grow,
   and cross-fade text with `.id(...)` plus an asymmetric transition (out fast, in late).
8. **Tiles with custom art move their caption down when focused.** tvOS only does that for its
   own images. Shelves leave room above for a lifted tile.
9. **Your library is the whole server minus the artists hidden in `MyLibrary`** (Remove from
   Library). A liked album or song stays in either way. Library, New Releases, Recently Added,
   Deep Cuts and Shuffle Library keep to it; Search always covers the whole server. The rule is
   the same on every kind of server. Later, Lidarr requests will tag the requester so other
   people's requests stay out (only when Lidarr is set up; nothing may need it).
10. **No backend beyond the music server.** Per-user data lives on the device and in iCloud
    key-value storage.
11. **Keep new code server-neutral where it's cheap.** A server protocol will sit between the
    views and `SubsonicClient` when the second backend (Plex) arrives.
12. **Items marked `isExternal` (from an Octo server) are dropped everywhere.**
13. **No personal data in the public repo:** no server addresses, usernames, emails or device
    ids in code, commits or screenshots. The Settings screen shows the address and username, so
    don't screenshot it for docs.

## Style

- Comments say why, in plain sentences. `// ponytail:` marks a deliberate shortcut and names
  its limit.
- Smallest change that works. Reuse what's here before adding anything.
- Page buttons are Liquid Glass: the main action (Play) is `.mainButton(tint)` in the page's
  color (cover palette, mix color, pink for Liked), the rest `.buttonStyle(.glass)`, icon-only
  ones `.buttonBorderShape(.circle)`. Album and playlist pages sit on the cover's `Background`.
- Every UI change is checked with `drive.sh` screenshots (or a recording for animations), then
  installed on the TV. Report what the simulator could not verify.
- Commit messages: a summary line, then why. Commit and push only when the owner asks; they
  usually say "push it all".
