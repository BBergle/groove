import SwiftUI

/// Apple Music's album page: cover, details and actions across the top, the tracks under them.
struct AlbumView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let albumId: String
    @State private var album: Album?
    @State private var error: String?
    @FocusState private var playFocused: Bool

    var body: some View {
        Group {
            if let album {
                ScrollView {
                    VStack(alignment: .leading, spacing: 50) {
                        header(album)
                        TrackList(songs: album.song, numbered: true)
                    }
                }
                .scrollClipDisabled()  // the focused row grows past the edges
                .defaultFocus($playFocused, true)  // arriving on the page starts on Play
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task {
            guard album == nil, let client = account.client else { return }
            do { album = try await client.album(albumId) } catch { self.error = error.localizedDescription }
        }
    }

    private func header(_ album: Album) -> some View {
        HStack(alignment: .bottom, spacing: 50) {
            CoverImage(coverId: album.coverArt, size: 360)
            info(album)
        }
        .focusSection()
    }

    private func info(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(album.name).font(.title2.bold()).lineLimit(2)
            if let artistId = album.artistId {
                NavigationLink(value: Route.artist(artistId)) {
                    Label(album.displayArtist ?? album.artist, systemImage: "music.mic")
                }
            } else {
                Text(album.displayArtist ?? album.artist).foregroundStyle(.secondary)
            }
            Text(details(album)).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(qualityBadges(album.song), id: \.self) { badge in
                    Text(badge).font(.caption2.bold()).padding(.horizontal, 10).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary))
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 24) {
                Button { playback.setQueue(album.song) } label: { Label("Play", systemImage: "play.fill") }
                    .focused($playFocused)
                    .disabled(album.song.isEmpty)
                Button { playback.setQueue(album.song.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
                    .disabled(album.song.isEmpty)
                Button { actions.toggleStar(album) } label: {
                    Label(actions.isStarred(album) ? "Unlike" : "Like",
                          systemImage: actions.isStarred(album) ? "heart.fill" : "heart").labelStyle(.iconOnly)
                }
            }
        }
    }

    private func details(_ album: Album) -> String {
        [album.genre, album.year.map(String.init), "\(album.songCount) songs", clock(album.duration)]
            .compactMap { $0 }.joined(separator: " · ")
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
