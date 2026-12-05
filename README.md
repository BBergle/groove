# Groove

An Apple Music-style player for [Navidrome](https://www.navidrome.org/) on Apple TV, built for
the cleanest possible sound to an AV receiver. Personal project; MIT licensed.

## What it does

- Library (albums, artists, playlists, favorites), search, album/artist/playlist pages,
  long-press menus (Play Next, Play Later, Favorite, Add to Playlist, Go to Album/Artist).
- Now Playing with cover-color background, synced lyrics (server, then LRCLIB), Up Next, and an
  **Audio details** panel showing the file, what Groove plays and what tvOS sends to HDMI.
- Siri Remote and Control Center, scrobbling to Navidrome (and on to Last.fm/ListenBrainz if the
  server is set up for it).

## Sound path

Groove's engine (`Sources/Groove/Core/AudioEngine.swift`) is built on AVAudioEngine:

- Every codec the Apple TV decodes plays as stored: FLAC, ALAC, AAC, MP3, WAV, AIFF, CAF
  (Opus in CAF), Dolby AC-3/E-AC-3. Anything else (Ogg Vorbis/Opus, WavPack, APE, DSD, WMA) is
  decoded on the server to lossless FLAC, which needs a transcoding named `flac` in Navidrome
  (Settings → Transcodings, e.g. `ffmpeg -i %s -ss %t -map 0:a:0 -v 0 -c:a flac -f flac -`).
- Tracks are decoded in half-second chunks and scheduled back to back, so tracks of the same
  format join sample-exactly (gapless). A change of sample rate or channel count between tracks
  restarts the output: a short gap at that join only, unless crossfade is on.
- Crossfade (Settings: 3/6/9/12 s) blends songs of different albums on a second player, with
  equal-power fades applied to the samples and the incoming track started on the exact frame.
  Songs of the same album always join gaplessly.
- Groove asks tvOS for each track's own sample rate and channel count. When the hardware runs at
  another rate (Apple TV HDMI usually stays at 48 kHz), Groove converts with Apple's mastering-
  quality converter (measured residual about -145 dB) instead of the engine's implicit one.
- Multichannel files stay multichannel. 5.1 FLAC labeled with rear surrounds is relabeled to
  standard surrounds, because the mixer otherwise drops those channels on a 5.1 receiver.

Recommended Apple TV settings for music (Settings → Video and Audio): Audio Format **Auto**
(not Dolby Digital 5.1, which re-encodes lossily; not Stereo Only), Audio Mode **Auto** (not
16-bit), Reduce Loud Sounds **off**, Continuous Audio Connection **off** (otherwise PCM is carried
inside Dolby MAT and the receiver shows Atmos).

## Build and run

Needs Xcode with the tvOS SDK and `brew install xcodegen`.

- `scripts/check.sh` builds and runs the unit tests (token signing, LRC parsing, and the
  engine's decoding: gapless joins, conversion quality, 5.1 relabeling).
- `scripts/tv.sh sim` builds and launches in the Apple TV simulator; `scripts/sim-signin.sh`
  signs the simulator in (the tvOS keyboard can't paste).
- `scripts/tv.sh device <id>` builds signed with the Apple team id in `team.local` (gitignored),
  installs and launches on a paired Apple TV (`xcrun devicectl list devices` shows the id).
  Pair once: on the TV, Settings → Remotes and Devices → Remote App and Devices; on the Mac,
  Xcode → Window → Devices and Simulators.

Debug builds also read `GROOVE_TEST_*` launch variables for scripted simulator runs (see
`Sources/Groove/DebugHooks.swift`).

## Roadmap

1. ReplayGain (optional; off keeps the path bit-for-bit).
2. Browse and a Radio tab (Listen Now, Start Station and Shuffle Library exist already).
3. Requests: Lidarr first, later an own small backend container (discovery, request tracking).
4. Octo server extras (search beyond the library, charts, mixes) as an optional add-on.
