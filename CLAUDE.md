# Groove: notes for agents

Groove is an Apple-native music player for self-hosted music servers. It looks and feels like
Apple Music, plays the library bit for bit, and talks to the server directly. There is no
account, no cloud and no backend of its own.

- **Today:** a tvOS 26 app (SwiftUI, Swift 6 strict concurrency, XcodeGen) for
  Navidrome/Subsonic/OpenSubsonic servers and Plex, any number at once, joined into one library.
- **Planned:** iPhone, iPad and Mac versions.
- **Repository:** public on GitHub, MIT licensed. Read `README.md` for the feature list and the
  sound path.

Personal setup lives in `CLAUDE.local.md`, which is gitignored: the Apple TV id, the server and
the owner's working preferences. Read it too if it exists.

## Map

| Where | What |
|---|---|
| `Core/MusicServer.swift` | The protocol every server answers; pages only ever see it |
| `Sources/Groove/Core/Subsonic.swift` | `SubsonicClient`: auth (token + salt), every server call, cover/stream URLs |
| `Core/Plex.swift` | `PlexClient` (one Plex music library, mapped onto Groove's models) and `PlexTV` (plex.tv/link code sign-in, finding servers and the best address) |
| `Core/MergedServer.swift` | All signed-in servers as one: joins lists, merges copies (ids `tag~id`, several copies `a|b`, the copy to play first), likes and plays go to every copy |
| `Account.swift` | The server list (Keychain), hidden servers, preferred copy; moves an old single sign-in into the list |
| `Core/Models.swift` | Song, Album, Artist, Playlist, SearchResult; lenient decoding; drops `isExternal` items |
| `Core/AudioEngine.swift`, `AudioSession.swift` | AVAudioEngine player: gapless, crossfade on 2 decks, mastering SRC, 5.1; reads a file that is still downloading (invariant #15) |
| `Core/TrackLoader.swift` | The song cache: downloads written in place (a `.part` file beside one until it is whole), `playable` for a FLAC or AIFF still arriving, the length fix for transcoded FLAC, the cache size (`CacheSize`), eviction (liked and pinned go last: `Favorites`, set by `GrooveApp`) |
| `Playback.swift` | Queue, transport, now-playing info, `MPRemoteCommandCenter`, scrobbling |
| `Core/MyLibrary.swift` | "Your library": everything on your servers minus the artists you hid (every copy of them), and your pins; keyed by the library's first server, in UserDefaults + iCloud KVS |
| `Pins.swift` | `Pin` (song, album, artist, playlist), the Pin/Unpin menu item, the Pinned tiles on Home |
| `Core/WeeklyMixes.swift` | Made for You mixes built on the device, saved per ISO week + server + scope |
| `Core/CoverCache.swift`, `CoverImage.swift` | Cover cache (memory + disk, keyed by id and pixel bucket; URLs carry a fresh salt) |
| `CoverPalette.swift` | 6 cover colors for the Now Playing background (vivid hues first, then region averages) |
| `RootView.swift` | Tabs, tab-reselect (pop to top), the Now Playing cover and button; opens an album/artist from Now Playing and comes back to it on Menu; draws Search once at launch (under black) so its first visit is instant |
| `SettingsView.swift` | Settings in pages: Servers (each server's page: Hide/Show, Sign Out; Add Server; Play Duplicates From), Library (hidden artists, pins, the Library's start section and orders, Home's rows, Refresh and Reset), Playback, Cache (size, space used, Clear Cache); every choice opens a page of options |
| `NowPlayingView.swift` | Now Playing: idle mode, the remote watcher, the lava-lamp `Background` |
| `NowPlayingButton.swift` | The Now Playing circle left of the tab bar (cover + bars; widens on focus); follows the system tab bar's frame each frame. Now Playing itself is a full-screen cover. |
| `Timeline.swift` | Progress bar: click = prev/next, hold = ±10 s repeating, slide = scrub on lift; its recognizers also run while Now Playing's controls are hidden |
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
  - `GROOVE_TEST_PANEL=lyrics|upNext|audio|none`; `GROOVE_TEST_PLAIN_LYRICS=1` drops the lyrics'
    timings, to try the plain view.
  - `GROOVE_TEST_OPEN=album:<id>|artist:<id>|playlist:<id>`
  - `GROOVE_TEST_TRACK`, `GROOVE_TEST_SEEK_END`, `GROOVE_TEST_SCRIPT`
  - `GROOVE_TEST_OFFLINE=1` makes every download fail (songs already in the cache still play),
    to try a server that goes away mid-queue.
  - `GROOVE_TEST_SLOW=<bytes a second>` holds downloads back, to try a FLAC that plays while it
    downloads (below about 100000 a CD-quality song plays faster than it arrives). Empty the
    simulator's `Library/Caches/tracks` first.
  - `GROOVE_TEST_SEARCH=words_with_underscores` logs the artists and albums Search would show.
  - `GROOVE_TEST_PLEX=<plex address>/<music section id>` joins a Plex server that lets the
    network in without a token, for that run only (not saved). `GROOVE_TEST_API=1` calls every
    read-only endpoint and logs the result.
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
   - The play/pause button arrives as an `MPRemoteCommand` while sound goes out. Paused, it goes
     to the screen as `onPlayPauseCommand`, so every full-screen cover needs its own handler.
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
     buttons fade, then the cover grows.
   - Hidden, nothing may depend on focus: tvOS won't focus a faded view, and asked to, puts focus
     on the nearest thing still showing. So the timeline's left/right recognizers stay on while
     hidden, and the title and artist links are disabled (or one lights up on the resting screen).
   - Waking, the content settles before the buttons return, with the timeline focused.
   - Up, down and select only wake. Left and right act at once: a click skips and leaves the
     screen as it is (hidden stays hidden); holding to scrub shows the controls.
   - Plain lyrics are the exception to "up and down only wake": with focus in them and the
     controls hidden, up and down go on reading and the controls stay hidden. Menu there comes
     out of the lyrics to the controls.
   - The title and artist open their page with Now Playing closed; Menu on that page comes back
     to Now Playing. The page takes focus itself: out of the cover, focus goes to the tab bar,
     where Menu leaves Groove.
   - Pausing shows the controls; playing again restarts the idle wait without showing them.
   - The buttons go through `act { }` so a click while hidden only wakes. Menu wakes first, then
     closes Up Next or Audio if one is open (focus goes back to its button, and the lyrics come
     back if they were showing), then closes Now Playing.
7. **Never morph text through a width change.** Keep the column width fixed while things grow,
   and cross-fade text with `.id(...)` plus an asymmetric transition (out fast, in late).
8. **Tiles with custom art move their caption down when focused.** tvOS only does that for its
   own images. Shelves leave room above for a lifted tile.
9. **Your library is everything on your shown servers minus the artists hidden in `MyLibrary`**
   (Remove from Library). A liked album or song stays in either way. Library, New Releases,
   Recently Added, Deep Cuts and Shuffle Library keep to it; Search always covers everything. The rule is
   the same on every kind of server. Later, Lidarr requests will tag the requester so other
   people's requests stay out (only when Lidarr is set up; nothing may need it).
10. **No backend beyond the music server.** Per-user data lives on the device and in iCloud
    key-value storage.
11. **Pages talk to `MusicServer` only**, in practice a `MergedServer`. Never assume an id is a
    server's own: it may be `tag~id` or several copies joined by `|`. The library's first server
    has an empty tag, so its ids stay bare (old pins, hidden artists and mixes keep working).
12. **Items marked `isExternal` (from an Octo server) are dropped everywhere.**
13. **No personal data in the public repo:** no server addresses, usernames, emails or device
    ids in code, commits or screenshots. The Settings screen shows the address and username, so
    don't screenshot it for docs.
14. **A page's `.task` runs again every time the page shows again** (back from a pushed page, a
    tab switch). Reading again there is fine; emptying a list first is not: the page loses its
    scroll place, and focus, with no tile to return to, falls to the page's default.
15. **A song can play while it still downloads: FLAC and AIFF only.** The decoder sees what was
    there when the file was opened, so a read stops short of the song's end; `Run.refresh` then
    opens the file again at the same frame (the samples are the whole file's, by test). Measured
    on half a file of each kind: MP3 and AAC give other samples at the reopening, M4A doesn't
    open, WAV reports only the length that is there, and a FLAC the server transcodes has no
    length at all (`TrackLoader.writeLength` fills it in once the file is whole). Never trust
    `AVAudioFile.length` of any other half-downloaded file.
16. **Every page needs something that takes focus.** With nothing to focus, focus stays on the
    tab bar, and Menu there leaves Groove for the Apple TV's home screen instead of going back.
    Settings' read-only rows are buttons that do nothing for this reason; lists scroll by moving
    focus, so long text (plain lyrics) is cut into focusable pieces.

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
