import SwiftUI

/// The long-press menu on a song: queue it, love it, add it to a playlist, go to its album or artist.
struct SongMenu: View {
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let song: Song

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { playback.playNext([song]) }
        Button("Play Later", systemImage: "text.line.last.and.arrowtriangle.forward") { playback.playLater([song]) }
        Button("Start Station", systemImage: "dot.radiowaves.left.and.right") { playback.startStation(from: song) }
        Button(actions.isStarred(song) ? "Unlike" : "Like",
               systemImage: actions.isStarred(song) ? "heart.slash" : "heart") { actions.toggleStar(song) }
        Button("Add to Playlist…", systemImage: "text.badge.plus") { actions.adding = [song] }
        PinButton(pin: Pin(song))
        if let albumId = song.albumId {
            NavigationLink(value: Route.album(albumId)) { Label("Go to Album", systemImage: "square.stack") }
        }
        if let artistId = song.artistId {
            NavigationLink(value: Route.artist(artistId)) { Label("Go to Artist", systemImage: "music.mic") }
        }
    }
}

/// The long-press menu on an album tile.
struct AlbumMenu: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(LibraryActions.self) private var actions
    let album: Album

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { withSongs { playback.playNext($0) } }
        Button("Play Later", systemImage: "text.line.last.and.arrowtriangle.forward") { withSongs { playback.playLater($0) } }
        Button(actions.isStarred(album) ? "Unlike" : "Like",
               systemImage: actions.isStarred(album) ? "heart.slash" : "heart") { actions.toggleStar(album) }
        Button("Add to Playlist…", systemImage: "text.badge.plus") { withSongs { actions.adding = $0 } }
        PinButton(pin: Pin(album))
        if let artistId = album.artistId {
            NavigationLink(value: Route.artist(artistId)) { Label("Go to Artist", systemImage: "music.mic") }
        }
    }

    /// The album's songs (album tiles come from lists that do not carry them).
    private func withSongs(_ use: @escaping @MainActor ([Song]) -> Void) {
        if !album.song.isEmpty { return use(album.song) }
        guard let client = account.client else { return }
        Task { if let full = try? await client.album(album.id) { use(full.song) } }
    }
}

/// Picks the playlist songs go to, or makes a new one.
struct AddToPlaylistSheet: View {
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @Environment(\.dismiss) private var dismiss
    let songs: [Song]
    @State private var playlists: [Playlist] = []
    @State private var newName = ""
    @State private var naming = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Button("New Playlist…", systemImage: "plus") { naming = true }
                ForEach(playlists.filter { !$0.readonly }) { playlist in
                    Button(playlist.name) { Task { await run { try await actions.add(songs, to: playlist) } } }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(songs.count == 1 ? "Add “\(songs[0].title)” to" : "Add \(songs.count) songs to")
            .task { playlists = (try? await account.client?.playlists()) ?? [] }
            .alert("New Playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { Task { await run { try await actions.createPlaylist(name, songs: songs) } } }  // a playlist needs a name
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func run(_ change: () async throws -> Void) async {
        do {
            try await change()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
