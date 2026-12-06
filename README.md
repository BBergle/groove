# Groove

An Apple-native music player for self-hosted music servers. Built to look and feel like Apple Music, Groove plays your library bit-perfect and connects directly to your servers—no account, cloud service, or middleman required.

Available for Apple TV today, with iPhone, iPad, and Mac apps planned. Connects to [Navidrome](https://www.navidrome.org/) (and other Subsonic/OpenSubsonic servers) as well as [Plex](https://www.plex.tv/), combining any number of servers into a single unified library. Licensed under the MIT License.

![Now Playing with time-synced lyrics](docs/screenshots/now-playing-lyrics.jpg)

| | |
|---|---|
| ![Home](docs/screenshots/home.jpg) | ![Album](docs/screenshots/album.jpg) |
| ![Library](docs/screenshots/library.jpg) | ![Songs](docs/screenshots/songs.jpg) |
| ![Up Next](docs/screenshots/up-next.jpg) | ![Audio details](docs/screenshots/audio-details.jpg) |
| ![Settings](docs/screenshots/settings.jpg) | ![Now Playing with controls hidden](docs/screenshots/now-playing.jpg) |

## Features

- **Unified multi-server library:** Connect as many Navidrome/Subsonic servers (URL, username, password) and Plex libraries (code-based sign-in via `plex.tv/link`, with no password entry on the TV) as you want. Duplicate artists, albums, and tracks merge into a single entry and automatically play from the highest-quality source—lossless first, then higher resolution or bitrate, then local servers—or from a preferred server you choose. Likes sync to every copy. Servers can be hidden without signing out, and Library can show all servers or filter to a single one.
- **Home:** Pinned items (pin any song, album, artist, or playlist from its long-press menu), on-device **Made for You** mixes generated from your listening history and refreshed every Monday (Weekly Mix, Rediscover, Liked Mix, Deep Cuts), plus New Releases from your artists, Recently Played, Recently Added, and Most Played.
- **Library & Search:** Browse Liked Songs, Liked Albums, Songs (A–Z with Shuffle), Albums, Artists, and Playlists (combined into one list, labeled by server). Your library includes everything across your servers except artists hidden with Remove from Library—liked songs and albums always remain visible. Search covers everything across all servers, ranked by relevance, with Recently Searched history.
- **Album & Artist pages:** Artwork-tinted backgrounds, Play and Shuffle controls, and quality/release badges. Artist pages filter by Albums, Singles & EPs, and Compilations, and sort by release date, name, or play count.
- **Now Playing:** Accessible from its dedicated button beside the tab bar, with a drifting artwork-color background, time-synced lyrics (from your server, including Plex, with optional LRCLIB fallback; lyrics without timings read the same way, a few lines at a time with up and down; the Lyrics button chooses All Lyrics, Time-Synced Only, or off), Up Next queue, Shuffle and Repeat, and an **Audio Details** panel showing the active server, source file format, playback pipeline, and HDMI output. Clicking the track title or artist opens that album or artist page, and pressing Menu returns straight to Now Playing. When idle, controls fade out and the cover art expands. Inline status messages below the artist explain buffering delays or playback errors.
- **Siri Remote & tvOS integration:** Click left/right on the timeline (or anywhere while controls are hidden) for previous/next track, press and hold to skip in 10-second increments, and swipe to scrub with instant seeking even in long files. Play/Pause works throughout the app, alongside Control Center and system Now Playing support.
- **Settings:** Manage servers (add, hide, sign out, duplicate playback preference), tailor the library (restore hidden artists, manage pins, choose which section Library opens on, sort Albums by title, artist, year, or recently added and Songs by title, artist, or album, switch individual Home rows on or off, refresh the library or the Made for You mixes on demand, clear recent searches, reset), switch between gapless playback and crossfade between albums, configure download-ahead depth, toggle LRCLIB lyrics, and manage the on-device cache (1–10 GB shared limit for audio and artwork, usage breakdown, and Clear Cache, with liked and pinned items evicted last).
- **Library actions & scrobbling:** Like songs and albums, create and edit playlists (add and remove tracks), use long-press menus (Play Next, Play Later, Like, Add to Playlist, Go to Album/Artist, Pin/Unpin), Start Station, and scrobble plays back to your server (forwarding to Last.fm or ListenBrainz when configured server-side).

## Audio Engine

Groove's playback engine (`Sources/Groove/Core/AudioEngine.swift`) is built directly on `AVAudioEngine`:

- **Native codec playback:** Every format tvOS decodes natively plays directly from the original file: FLAC, ALAC, AAC, MP3, WAV, AIFF, CAF (Opus in CAF), and Dolby AC-3/E-AC-3. Other formats (Ogg Vorbis/Opus, WavPack, APE, DSD, WMA) are transcoded server-side to lossless FLAC on Navidrome when a transcoding profile named `flac` is configured (Settings → Transcodings, e.g., `ffmpeg -i %s -ss %t -map 0:a:0 -v 0 -c:a flac -f flac -`). Plex streams original files directly; server-side transcoding for unsupported Plex codecs is not yet implemented.
- **Gapless playback:** Tracks are decoded in 0.5-second buffers and scheduled back-to-back for sample-accurate transitions whenever adjacent tracks share the same format. Changes in sample rate or channel count reinitialize output with a brief pause only at that boundary (unless crossfade is enabled).
- **Caching & progressive streaming:** Played tracks and artwork are cached on-device (Settings → Cache: 1–10 GB shared limit, per-type usage, and Clear Cache). FLAC and AIFF tracks begin playing immediately while still downloading—so even 300 MB hi-res files start without waiting—while other formats download completely first to ensure accurate framing and seeking. **Download Ahead** (Settings → Playback: 1, 3, 5, or 10 tracks) preloads upcoming tracks.
- **Crossfade:** Optional crossfade between different albums (Settings → Playback: 3, 6, 9, or 12 seconds) runs on a second playback deck with equal-power fades and frame-accurate alignment. Tracks on the same album always play gaplessly.
- **High-precision resampling:** Groove requests each track's native sample rate and channel count from tvOS. When the output hardware operates at a different rate (Apple TV HDMI typically runs at 48 kHz), Groove resamples using Apple's mastering-quality converter (measured residual around −145 dB) instead of relying on implicit engine resampling.
- **Multichannel support:** Multichannel files stay multichannel. 5.1 FLAC files tagged with rear surrounds are remapped to standard surrounds so the audio mixer does not drop those channels on a 5.1 receiver.

### Recommended Apple TV Audio Settings

Under **Settings → Video and Audio** on Apple TV:

- **Audio Format:** Auto (avoid Dolby Digital 5.1, which re-encodes lossily, and Stereo Only)
- **Audio Mode:** Auto (avoid 16-bit)
- **Reduce Loud Sounds:** Off
- **Continuous Audio Connection:** Off (prevents PCM from being wrapped in Dolby MAT and displayed as Atmos on receivers)

## Privacy

Groove talks directly to your servers and sends nothing elsewhere, with one optional exception: when your server does not have lyrics for a song, Groove can query [LRCLIB](https://lrclib.net) using only the track's title, artist, album, and duration (configurable in Settings → Playback → Lyrics from LRCLIB). Plex authentication goes through `plex.tv`, as required by Plex. Hidden artists and pinned items sync privately through your own iCloud account.

## Build and Run

Requires Xcode with the tvOS SDK and XcodeGen (`brew install xcodegen`).

- `scripts/check.sh` — builds the app and runs the unit test suite (token signing, LRC parsing, artwork color extraction, weekly mix scheduling, multi-server merging and quality selection, background mesh stability, and audio engine tests for gapless transitions, resampling quality, and 5.1 channel mapping).
- `scripts/tv.sh sim` — builds and launches Groove in the Apple TV Simulator; `scripts/sim-signin.sh` handles simulator sign-in (the tvOS keyboard does not support paste).
- `scripts/tv.sh device <id>` — builds a Release binary signed with the Apple Team ID in `team.local` (gitignored), installs, and launches on a paired Apple TV (run `xcrun devicectl list devices` to find the device ID). To pair once: on Apple TV go to **Settings → Remotes and Devices → Remote App and Devices**; on your Mac open **Xcode → Open Developer Tool → Device Hub → `+` → Pair Nearby Device**.

Debug builds also support `GROOVE_TEST_*` launch environment variables for scripted simulator runs (see `Sources/Groove/DebugHooks.swift`). `scripts/drive.sh` automates Siri Remote input in the simulator and captures screenshots (used to produce the screenshots above).

## Roadmap

1. iPhone, iPad, and Mac apps sharing the same core engine.
2. Media requests directly from the app (starting with Lidarr), automatically adding requested artists to your library.
3. Personalized on-device discovery mixes and an extended shuffle mode that reaches beyond your library.
4. Plex transcoding support for codecs the Apple TV cannot decode natively.
5. Optional ReplayGain support (off by default to keep the audio path bit-perfect).
