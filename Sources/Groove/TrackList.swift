import SwiftUI

/// Songs as rows: select one to play the list from it; long-press for the song menu.
struct TrackList<Extra: View>: View {
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let songs: [Song]
    /// Album pages number by track; other lists show each song's cover and artist.
    var numbered = false
    @ViewBuilder var extra: (Int, Song) -> Extra

    var body: some View {
        LazyVStack(spacing: 4) {
            ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                Button { playback.setQueue(songs, startIndex: index) } label: { row(song) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        SongMenu(song: song)
                        extra(index, song)
                    }
            }
        }
    }

    private func row(_ song: Song) -> some View {
        HStack(spacing: 24) {
            if numbered {
                Text(song.track.map(String.init) ?? "").frame(width: 50, alignment: .trailing).foregroundStyle(.secondary)
            } else {
                CoverImage(coverId: song.coverArt, size: 60)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).lineLimit(1)
                if !numbered {
                    Text(song.displayArtist ?? song.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if actions.isStarred(song) { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink) }
            if playback.current?.id == song.id { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.pink) }
            Text(clock(song.duration)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

extension TrackList where Extra == EmptyView {
    init(songs: [Song], numbered: Bool = false) {
        self.init(songs: songs, numbered: numbered) { _, _ in EmptyView() }
    }
}
