# Groove

An Apple-native music player for self-hosted music servers. It looks and feels like Apple Music,
plays your own library bit for bit, and talks to your server directly: no account, no cloud, no
backend of its own.

Apple TV today; iPhone, iPad and Mac versions are planned. Works with
[Navidrome](https://www.navidrome.org/) and other Subsonic/OpenSubsonic servers and with
[Plex](https://www.plex.tv/), any number of them at once, joined into one library. MIT licensed.

![Now Playing with time-synced lyrics](docs/screenshots/now-playing-lyrics.jpg)

| | |
|---|---|
| ![Home](docs/screenshots/home.jpg) | ![Album](docs/screenshots/album.jpg) |
| ![Library](docs/screenshots/library.jpg) | ![Audio details](docs/screenshots/audio-details.jpg) |

![Now Playing when the remote is put down](docs/screenshots/now-playing.jpg)

## What it does

- **Your servers, one library:** sign in to Navidrome (address, username, password) and Plex (a
  code at plex.tv/link, so no password is typed on the TV), as many as you like. An album, artist
  or song on more than one server shows once and plays from the best copy: lossless first, then
  bit depth and sample rate (or bit rate), then a server on your home network; or always from
  the server you choose. Likes go to every copy. A server can be hidden without signing out,
  and the Library can show all servers or one.
- **Home:** your pins (any song, album, artist or playlist, from its long-press menu), Made for You mixes built on the device from your listening and refreshed every
  Monday (Weekly Mix, Rediscover, Liked Mix, Deep Cuts), New Releases from your artists,
  Recently Played, Recently Added and Most Played.
- **Library:** Liked Songs, Liked Albums, every song A to Z (with Shuffle), albums, artists and
  playlists (one list, each marked with its server). Your library is everything on your servers
  except the artists you hide with Remove from Library; albums and songs you like stay in either
  way. Search covers everything, best match first, with Recently Searched.
- **Albums and artists:** the cover's colors behind the page, Play and Shuffle, release badges;
  artists filter by Albums, Singles & EPs and Compilations and sort by date, name or plays.
- **Now Playing:** its own button beside the tab bar; the cover's colors drift behind; time-synced
  lyrics (from the server, Plex included, then LRCLIB), Up Next, Shuffle and Repeat, and an
  **Audio details** panel showing the server, the file, what Groove plays and what the Apple TV
  sends over HDMI. The title opens the album and the artist their page, and Menu there
  comes back to Now Playing. Left alone, the controls fade away and the cover grows. When a song
  can't play or is still downloading, a line under the artist says why.
- **Siri Remote:** click left/right on the timeline (or anywhere, once the controls have faded)
  for the previous/next song, hold to skip 10 seconds at a time, slide your thumb to scrub (a
  jump into a long song lands at once); play/pause anywhere; Control Center and the system Now
  Playing.
- **Settings:** your servers (add, hide, sign out, which copy of a duplicate plays), gapless or
  crossfade between albums, how many songs to download ahead, lyrics from LRCLIB on or off, and
  the cache: 1 to 10 GB for songs and covers, what each uses, Clear Cache. Songs you liked or
  pinned are the last the cache lets go.
- Likes for songs and albums, playlists (create, add, remove), long-press menus (Play Next,
  Play Later, Like, Add to Playlist, Go to Album/Artist), Start Station, and
  scrobbling to the server (and on to Last.fm/ListenBrainz if the server is set up for it).

## Sound path

Groove's engine (`Sources/Groove/Core/AudioEngine.swift`) is built on AVAudioEngine:

- Every codec the Apple TV decodes plays as stored: FLAC, ALAC, AAC, MP3, WAV, AIFF, CAF
  (Opus in CAF), Dolby AC-3/E-AC-3. Anything else (Ogg Vorbis/Opus, WavPack, APE, DSD, WMA) is
  decoded on the server to lossless FLAC, which needs a transcoding named `flac` in Navidrome
  (Settings → Transcodings, e.g. `ffmpeg -i %s -ss %t -map 0:a:0 -v 0 -c:a flac -f flac -`).
  From Plex, songs stream as the stored file; codecs the Apple TV can't decode don't play from
  Plex yet.
- Tracks are decoded in half-second chunks and scheduled back to back, so tracks of the same
  format join sample-exactly (gapless). A change of sample rate or channel count between tracks
  restarts the output: a short gap at that join only, unless crossfade is on.
- Songs are downloaded to a cache on the device (Settings → Cache: 1 to 10 GB for songs and
  covers together, the space used, and Clear Cache). A FLAC or AIFF starts
  playing while the rest of it downloads, so a 300 MB hi-res track starts at once; other formats
  are downloaded whole first (half an MP3, AAC, ALAC or WAV file can't be read exactly). Download Ahead (Settings → Playback: 1, 3, 5 or 10 songs) readies
  what's coming.
- Crossfade (Settings → Playback: 3/6/9/12 s) blends songs of different albums on a second
  player, with equal-power fades applied to the samples and the incoming track started on the
  exact frame. Songs of the same album always join gaplessly.
- Groove asks tvOS for each track's own sample rate and channel count. When the hardware runs at
  another rate (Apple TV HDMI usually stays at 48 kHz), Groove converts with Apple's mastering-
  quality converter (measured residual about -145 dB) instead of the engine's implicit one.
- Multichannel files stay multichannel. 5.1 FLAC labeled with rear surrounds is relabeled to
  standard surrounds, because the mixer otherwise drops those channels on a 5.1 receiver.

Recommended Apple TV settings for music (Settings → Video and Audio): Audio Format **Auto**
(not Dolby Digital 5.1, which re-encodes lossily; not Stereo Only), Audio Mode **Auto** (not
16-bit), Reduce Loud Sounds **off**, Continuous Audio Connection **off** (otherwise PCM is carried
inside Dolby MAT and the receiver shows Atmos).

## Privacy

Groove talks to your servers and to nothing else, with one exception you can switch off: for a
song your server has no lyrics for, it asks [LRCLIB](https://lrclib.net), sending that song's
artist, title, album and length (Settings → Playback → Lyrics from LRCLIB). Signing in to Plex
goes through plex.tv, as Plex requires. Your library choices and pins sync through your own
iCloud.

## Build and run

Needs Xcode with the tvOS SDK and `brew install xcodegen`.

- `scripts/check.sh` builds and runs the unit tests (token signing, LRC parsing, cover colors,
  weekly mix timing, joining servers and picking the copy to play, the background never
  folding, and the engine's decoding: gapless joins, conversion quality, 5.1 relabeling).
- `scripts/tv.sh sim` builds and launches in the Apple TV simulator; `scripts/sim-signin.sh`
  signs the simulator in (the tvOS keyboard can't paste).
- `scripts/tv.sh device <id>` builds signed with the Apple team id in `team.local` (gitignored),
  installs and launches on a paired Apple TV (`xcrun devicectl list devices` shows the id).
  Pair once: on the TV, Settings → Remotes and Devices → Remote App and Devices; on the Mac,
  Xcode → Open Developer Tool → Device Hub → + → Pair Nearby Device.

Debug builds also read `GROOVE_TEST_*` launch variables for scripted simulator runs (see
`Sources/Groove/DebugHooks.swift`), and `scripts/drive.sh` presses the Siri Remote in the
simulator and saves screenshots along the way (it made the ones above).

## Roadmap

1. iPhone, iPad and Mac versions sharing the same core.
2. Requests: ask for an artist or album from the app (Lidarr first); what you request joins your
   library.
3. Discovery mixes tailored to you, made on the device, and a shuffle that reaches past your
   library.
4. Plex transcoding for codecs the Apple TV can't decode.
5. ReplayGain (optional; off keeps the path bit-for-bit).
