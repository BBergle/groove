import SwiftUI

/// Songs as rows: select one to play the list from it; long-press for the song menu.
struct TrackList<Extra: View>: View {
    @Environment(Playback.self) private var playback
    let songs: [Song]
    /// Album pages number by track; other lists show each song's cover and artist.
    var numbered = false
    @ViewBuilder var extra: (Int, Song) -> Extra
    @FocusState private var focusedRow: Int?
    @Environment(\.returnsFromNowPlaying) private var returns

    var body: some View {
        // Album pages with more than one disc head each disc.
        let discs = numbered && Set(songs.map { $0.discNumber ?? 1 }).count > 1
        LazyVStack(spacing: 2) {
            ForEach(songs.indices, id: \.self) { index in
                let song = songs[index]
                if discs, let disc = discHeading(at: index) {
                    Text("Disc \(disc)").font(.callout.bold()).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, index == 0 ? 0 : 24)
                }
                Button { playback.setQueue(songs, startIndex: index) } label: { SongRow(song: song, numbered: numbered) }
                    .buttonStyle(RowButtonStyle())
                    .focused($focusedRow, equals: index)
                    .contextMenu {
                        SongMenu(song: song)
                        extra(index, song)
                    }
            }
        }
        // Back from Now Playing, focus lands on the song playing (the one picked, unless the album
        // has moved on) rather than on the tab bar.
        .onChange(of: returns) {
            guard let playing = songs.firstIndex(where: { $0.id == playback.current?.id }) else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(150))  // after the tab switch settles
                focusedRow = playing
            }
        }
    }

    /// The disc number where a new disc starts.
    private func discHeading(at index: Int) -> Int? {
        let disc = songs[index].discNumber ?? 1
        return index == 0 || (songs[index - 1].discNumber ?? 1) != disc ? disc : nil
    }
}

/// A song in a list, the same wherever it is listed: its track number (on an album) or its cover,
/// the title with the artist under it (except on an album, where every row would say the same),
/// a heart if it is liked, a speaker if it is playing, and its length.
struct SongRow: View {
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let song: Song
    /// On an album page: the track number in place of the cover, and no artist line.
    var numbered = false
    /// Picked up in Up Next, to be moved: arrows in place of the length.
    var moving = false
    /// The cover's size in a row, here and in Settings' lists. (64 read as too small to the
    /// owner once the type had come down; the type stayed.)
    static let cover: CGFloat = 84

    var body: some View {
        HStack(spacing: 20) {
            if numbered {
                Text(song.track.map(String.init) ?? "").font(.callout).monospacedDigit().frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            } else {
                CoverImage(coverId: song.coverArt, size: Self.cover)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.row).lineLimit(1)
                if !numbered {
                    Text(song.displayArtist ?? song.artist ?? "").font(.rowDetail).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 20)
            if actions.isStarred(song) { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink) }
            if playback.current?.id == song.id { Image(systemName: "speaker.wave.2.fill").font(.caption) }
            if moving {
                Image(systemName: "chevron.up.chevron.down").font(.row)
            } else {
                Text(clock(song.duration)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

extension TrackList where Extra == EmptyView {
    init(songs: [Song], numbered: Bool = false) {
        self.init(songs: songs, numbered: numbered) { _, _ in EmptyView() }
    }
}
