import SwiftUI

/// Apple Music's album page: cover, details and actions across the top, the tracks under them.
struct AlbumView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let albumId: String
    @State private var album: Album?
    @State private var error: String?
    @State private var colors = CoverPalette.quiet
    @FocusState private var header: HeaderItem?
    @Environment(\.openedFromNowPlaying) private var fromNowPlaying
    @State private var landed = false
    private enum HeaderItem { case artist, play, shuffle, like, more }

    var body: some View {
        Group {
            if let album {
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 50) {
                            header(album).id("top")
                            TrackList(songs: album.song, numbered: true)
                        }
                    }
                    .scrollClipDisabled()  // the focused row grows past the edges
                    .defaultFocus($header, .play)  // arriving on the page starts on Play
                    // Back up from the songs, tvOS scrolls only until the button shows, leaving the
                    // cover and the tab bar cut off: go all the way to the top.
                    .onChange(of: header) { if header != nil { withAnimation { scroller.scrollTo("top", anchor: .top) } } }
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .background { Background(colors: colors, dim: 0.35).ignoresSafeArea() }
        .task {
            guard album == nil, let client = account.client else { return }
            do { album = try await client.album(albumId) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if album != nil, fromNowPlaying, !landed {
                landed = true
                Task {
                    try? await Task.sleep(for: .milliseconds(300))  // the header is drawn, the cover gone
                    header = .play
                }
            }
            guard let cover = album?.coverArt else { return }
            let found = await CoverPalette.colors(cover, client: client)
            withAnimation(CoverPalette.fade) { colors = found }
        }
    }

    private func header(_ album: Album) -> some View {
        HStack(alignment: .bottom, spacing: 50) {
            CoverImage(coverId: album.coverArt, size: 360)
                .shadow(color: .black.opacity(0.4), radius: 30, y: 20)
            info(album)
        }
        .focusSection()
        // Coming down from the tab bar (or up from the songs) lands on Play, not on the artist's
        // name, which is merely nearest.
        .defaultFocus($header, .play, priority: .userInitiated)
    }

    private func info(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(album.name).font(.title2.bold()).lineLimit(2)
            if let artistId = album.artistId {
                NavigationLink(value: Route.artist(artistId)) { Text(album.displayArtist ?? album.artist) }
                    .buttonStyle(TextLinkStyle())
                    .focused($header, equals: .artist)
            } else {
                Text(album.displayArtist ?? album.artist).font(.title3).foregroundStyle(.secondary)
            }
            Text(details(album)).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(qualityBadges(album.song), id: \.self) { badge in
                    Label(badge, systemImage: badge.contains("Lossless") ? "waveform" : "hifispeaker.2.fill")
                        .font(.caption2.bold()).foregroundStyle(.secondary)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.white.opacity(0.1), in: Capsule())
                }
            }
            HStack(spacing: 24) {
                Button { playback.setQueue(album.song) } label: { Label("Play", systemImage: "play.fill") }
                    .mainButton(colors[0])
                    .focused($header, equals: .play)
                    .disabled(album.song.isEmpty)
                Button { playback.setQueue(album.song.shuffled()) } label: { ShuffleLabel() }
                    .disabled(album.song.isEmpty)
                    .focused($header, equals: .shuffle)
                Button { actions.toggleStar(album) } label: {
                    Label(actions.isStarred(album) ? "Unlike" : "Like",
                          systemImage: actions.isStarred(album) ? "heart.fill" : "heart").labelStyle(.iconOnly)
                }
                .buttonBorderShape(.circle)
                .focused($header, equals: .like)
                Menu { AlbumMenu(album: album) } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly) }
                    .buttonBorderShape(.circle)
                    .focused($header, equals: .more)
            }
            .buttonStyle(.glass)
        }
    }

    private func details(_ album: Album) -> String {
        [album.genre, album.year.map(String.init), album.songCount == 1 ? "1 song" : "\(album.songCount) songs", length(album.duration)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// 43 min, or 1 hr 12 min.
}

/// 43 min, or 1 hr 12 min: how long an album or a queue runs.
func length(_ seconds: Int) -> String {
    let minutes = (seconds + 30) / 60
    return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
}

/// A link that reads as text, the way Apple Music shows an album's artist: secondary until
/// focused, then white and lifted a little.
struct TextLinkStyle: ButtonStyle {
    var font: Font = .title3
    /// Full white even unfocused (a title), rather than secondary (an artist).
    var bright = false
    var anchor: UnitPoint = .leading
    func makeBody(configuration: Configuration) -> some View { Link(configuration: configuration, font: font, bright: bright, anchor: anchor) }

    private struct Link: View {
        let configuration: Configuration
        let font: Font
        let bright: Bool
        let anchor: UnitPoint
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .font(font)
                .foregroundStyle(focused || bright ? Color.primary : Color.secondary)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.white.opacity(focused ? 0.15 : 0), in: Capsule())
                .padding(.horizontal, -16)  // the text lines up with the title; the focus capsule reaches past it
                .padding(.vertical, bright ? -8 : 0)  // a title keeps its place in the layout
                .scaleEffect(focused && !configuration.isPressed ? 1.05 : 1, anchor: anchor)
                .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}

/// 3:07, or 1:02:45 past an hour.
func clock(_ seconds: Int) -> String {
    let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// Apple Music-style badges for what the files are: Hi-Res Lossless (above 48 kHz or 16-bit),
/// Lossless (FLAC, ALAC, WAV, AIFF), and the channel layout when it is more than stereo.
func qualityBadges(_ songs: [Song]) -> [String] {
    guard !songs.isEmpty else { return [] }
    var badges: [String] = []
    let lossless = songs.allSatisfy { ["flac", "alac", "wav", "aif", "aiff"].contains($0.suffix?.lowercased() ?? "")
        || ($0.suffix?.lowercased() == "m4a" && ($0.bitDepth ?? 0) > 0) }
    let hiRes = songs.contains { ($0.samplingRate ?? 0) > 48_000 || ($0.bitDepth ?? 0) > 16 }
    if lossless { badges.append(hiRes ? "Hi-Res Lossless" : "Lossless") }
    switch songs.compactMap(\.channelCount).max() ?? 2 {
    case 6: badges.append("5.1 Surround")
    case 8: badges.append("7.1 Surround")
    case let n where n > 2: badges.append("\(n)-Channel")
    default: break
    }
    return badges
}
