import SwiftUI

/// Your playlists as tiles, with a tile that makes a new one. Long-press a tile to delete it.
struct PlaylistsGrid: View {
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @State private var playlists: [Playlist] = []
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting: Playlist?
    @State private var error: String?

    var body: some View {
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            Button { naming = true } label: {
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay { Image(systemName: "plus").font(.system(size: 80)).foregroundStyle(.secondary) }
                        .hoverEffect(.highlight)
                        .padding(.bottom, 22)
                    Text("New Playlist").font(.callout)
                }
            }
            .buttonStyle(.borderless)
            ForEach(playlists) { playlist in
                NavigationLink(value: Route.playlist(playlist.id)) {
                    Tile(coverId: playlist.coverArt, title: playlist.name, subtitle: "\(playlist.songCount) songs")
                }
                .buttonStyle(.borderless)
                .contextMenu {
                    PinButton(pin: Pin(playlist))
                    if !playlist.readonly {
                        Button("Delete Playlist", systemImage: "trash", role: .destructive) { deleting = playlist }
                    }
                }
            }
        }
        .task(id: actions.playlistsChanged) { await load() }
        if let error { Text(error).foregroundStyle(.secondary) }
        EmptyView()
            .alert("New Playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create") { Task { await run { try await actions.createPlaylist(newName) }; newName = "" } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let playlist = deleting { Task { await run { try await actions.delete(playlist) } } }
                }
            }
    }

    private func load() async {
        guard let client = account.client else { return }
        do { playlists = try await client.playlists() } catch { self.error = error.localizedDescription }
    }

    private func run(_ change: () async throws -> Void) async {
        do { try await change() } catch { self.error = error.localizedDescription }
    }
}

/// A playlist's page: cover, name and Play / Shuffle on the left, its songs on the right.
struct PlaylistView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let playlistId: String
    @State private var playlist: Playlist?
    @State private var error: String?
    @State private var colors = CoverPalette.quiet

    var body: some View {
        Group {
            if let playlist {
                HStack(alignment: .top, spacing: 80) {
                    VStack(alignment: .leading, spacing: 20) {
                        CoverImage(coverId: playlist.coverArt, size: 500)
                        Text(playlist.name).font(.title2.bold()).lineLimit(2)
                        Text("\(playlist.songCount) songs · \(clock(playlist.duration))").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button { playback.setQueue(playlist.entry) } label: { Label("Play", systemImage: "play.fill") }
                                .mainButton(colors[0])
                            Button { playback.setQueue(playlist.entry.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
                        }
                        .buttonStyle(.glass)
                        .disabled(playlist.entry.isEmpty)
                        if let error { Text(error).font(.caption).foregroundStyle(.red) }
                    }
                    .frame(width: 500)
                    .focusSection()
                    ScrollView {
                        TrackList(songs: playlist.entry) { index, _ in
                            if !playlist.readonly {
                                Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                                    Task { await remove(index) }
                                }
                            }
                        }
                    }
                    .contentMargins(.horizontal, 30, for: .scrollContent)
                    .contentMargins(.vertical, 20, for: .scrollContent)
                    .focusSection()
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .background { Background(colors: colors, dim: 0.35).ignoresSafeArea() }
        .task(id: actions.playlistsChanged) {
            guard let client = account.client else { return }
            do { playlist = try await client.playlist(playlistId) } catch { self.error = error.localizedDescription }
            guard colors == CoverPalette.quiet, let cover = playlist?.coverArt else { return }
            let found = await CoverPalette.colors(cover, client: client)
            withAnimation(.easeInOut(duration: 1.2)) { colors = found }
        }
    }

    private func remove(_ index: Int) async {
        do { try await actions.remove(index: index, from: playlistId) } catch { self.error = error.localizedDescription }
    }
}

/// Everything you have liked: songs, then albums and artists.
struct LikedView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var starred: SearchResult?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            if let starred {
                if starred.song.isEmpty && starred.album.isEmpty && starred.artist.isEmpty {
                    Text("Nothing liked yet. Tap the heart on Now Playing or an album, or long-press a song and choose Like.").foregroundStyle(.secondary)
                }
                if !starred.song.isEmpty {
                    HStack(spacing: 24) {
                        Button { playback.setQueue(starred.song) } label: { Label("Play", systemImage: "play.fill") }
                            .mainButton(.pink)
                        Button { playback.setQueue(starred.song.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
                    }
                    .buttonStyle(.glass)
                    TrackList(songs: starred.song)
                }
                if !starred.album.isEmpty {
                    Shelf(title: "Liked Albums", columns: 4) { ForEach(starred.album) { AlbumCard(album: $0) } }
                }
                if !starred.artist.isEmpty {
                    Shelf(title: "Liked Artists", columns: 5) { ForEach(starred.artist) { ArtistCard(artist: $0) } }
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task {
            guard let client = account.client else { return }
            do { starred = try await client.starred() } catch { self.error = error.localizedDescription }
        }
    }
}
