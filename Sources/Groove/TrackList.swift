import SwiftUI

/// Songs as rows: select one to play the list from it; long-press for the song menu.
struct TrackList<Extra: View>: View {
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let songs: [Song]
    /// Album pages number by track; other lists show each song's cover and artist.
    var numbered = false
    @ViewBuilder var extra: (Int, Song) -> Extra
    @FocusState private var focusedRow: Int?
    @Environment(\.returnsFromNowPlaying) private var returns

    var body: some View {
        // Album pages with more than one disc head each disc.
        let discs = numbered && Set(songs.map { $0.discNumber ?? 1 }).count > 1
        LazyVStack(spacing: numbered ? 2 : 6) {
            ForEach(songs.indices, id: \.self) { index in
                let song = songs[index]
                if discs, let disc = discHeading(at: index) {
                    Text("Disc \(disc)").font(.callout.bold()).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, index == 0 ? 0 : 24)
                }
                Button { playback.setQueue(songs, startIndex: index) } label: { row(song) }
                    .buttonStyle(RowButtonStyle(compact: numbered))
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

    private func row(_ song: Song) -> some View {
        // An album's songs are one line each, in quieter type than the lists with covers: a page
        // of them should read as a track listing, not as ten headlines. (The owner found the
        // larger rows unrefined.)
        let type: Font = numbered ? .callout : .title3
        return HStack(spacing: numbered ? 20 : 24) {
            if numbered {
                Text(song.track.map(String.init) ?? "").font(type).monospacedDigit().frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            } else {
                CoverImage(coverId: song.coverArt, size: 110)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(numbered ? type.weight(.medium) : type).lineLimit(1)
                if !numbered {
                    Text(song.displayArtist ?? song.artist ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if actions.isStarred(song) { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink) }
            if playback.current?.id == song.id { Image(systemName: "speaker.wave.2.fill").font(numbered ? .caption : .body) }
            Text(clock(song.duration)).font(type).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

extension TrackList where Extra == EmptyView {
    init(songs: [Song], numbered: Bool = false) {
        self.init(songs: songs, numbered: numbered) { _, _ in EmptyView() }
    }
}
