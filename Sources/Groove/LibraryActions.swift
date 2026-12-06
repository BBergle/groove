import Foundation
import Observation

/// Favorites and playlist edits shared by every screen, so a heart or an added song shows
/// everywhere at once.
@MainActor @Observable
final class LibraryActions {
    var client: (any MusicServer)?
    /// Songs waiting for the Add to Playlist sheet.
    var adding: [Song]?
    /// Bumped after a playlist changes, so lists showing playlists read them again.
    private(set) var playlistsChanged = 0
    /// Bumped once the server has a like or unlike, so the liked lists read it again.
    private(set) var likesChanged = 0
    private var starredSongs: [String: Bool] = [:]
    private var starredAlbums: [String: Bool] = [:]

    func isStarred(_ song: Song) -> Bool { starredSongs[song.id] ?? song.isStarred }
    func isStarred(_ album: Album) -> Bool { starredAlbums[album.id] ?? (album.starred != nil) }

    func toggleStar(_ song: Song) {
        let on = !isStarred(song)
        starredSongs[song.id] = on
        send(undo: { self.starredSongs[song.id] = !on }) { client in
            on ? try await client.star(songId: song.id) : try await client.unstar(songId: song.id)
        }
    }

    func toggleStar(_ album: Album) {
        let on = !isStarred(album)
        starredAlbums[album.id] = on
        send(undo: { self.starredAlbums[album.id] = !on }) { client in
            on ? try await client.star(albumId: album.id) : try await client.unstar(albumId: album.id)
        }
    }

    /// The liked lists and the playlists read the servers again (Settings → Library → Refresh
    /// Library); what was liked here gives way to what the servers say.
    func refresh() {
        starredSongs = [:]
        starredAlbums = [:]
        likesChanged += 1
        playlistsChanged += 1
    }

    func add(_ songs: [Song], to playlist: Playlist) async throws {
        guard let client else { return }
        try await client.updatePlaylist(playlist.id, songIdsToAdd: songs.map(\.id))
        playlistsChanged += 1
    }

    func remove(index: Int, from playlistId: String) async throws {
        guard let client else { return }
        try await client.updatePlaylist(playlistId, songIndexesToRemove: [index])
        playlistsChanged += 1
    }

    func createPlaylist(_ name: String, songs: [Song] = []) async throws {
        guard let client else { return }
        try await client.createPlaylist(name: name, songIds: songs.map(\.id))
        playlistsChanged += 1
    }

    func delete(_ playlist: Playlist) async throws {
        guard let client else { return }
        try await client.deletePlaylist(playlist.id)
        playlistsChanged += 1
    }

    /// Sends a change; when the server refuses it, `undo` puts the screen back.
    private func send(undo: @escaping @MainActor () -> Void, _ change: @escaping (any MusicServer) async throws -> Void) {
        guard let client else { return undo() }
        Task {
            do { try await change(client); likesChanged += 1 } catch { undo() }
        }
    }
}
