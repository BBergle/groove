# Groove

An Apple Music-style player for [Navidrome](https://www.navidrome.org/), Apple TV first. Works with
plain Navidrome (or any Subsonic server) and uses the [Octo](https://github.com/winters27/octo)
server's extras when it finds them. Personal project, not for release.

- Groove's own code: every screen, designed from scratch.
- Underneath: OctoKit and the audio engine from
  [octo-player](https://github.com/winters27/octo-player), linked as a submodule at
  `vendor/octo-player` (our fork, BBergle/octo-player). Clone with `--recursive`.
- License: GPL-3.0, because Groove includes octo-player's code.

## Build and run (Apple TV)

Needs Xcode with the tvOS SDK and `brew install xcodegen`. Clone with `--recursive`.

- `scripts/tv.sh sim`: build and launch in the Apple TV simulator.
- `scripts/tv.sh device <id>`: build signed with the Apple team id in `team.local` (gitignored),
  install and launch on a paired Apple TV (`xcrun devicectl list devices` shows the id).
  Pair once: on the TV, Settings → Remotes and Devices → Remote App and Devices; on the Mac,
  Xcode → Window → Devices and Simulators.
