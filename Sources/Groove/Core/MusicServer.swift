import Foundation

/// What Groove asks of a music server. Navidrome (`SubsonicClient`) and Plex (`PlexClient`) both
/// answer with the same Song, Album, Artist and Playlist, so the pages never know which it is.
protocol MusicServer: Sendable {
    /// Names this server in saved data (hidden artists, pins, weekly mixes). Never shown.
    var key: String { get }

    /// Checks the sign-in and reads what the server offers. A refused sign-in throws `.wrongPassword`.
    func profile() async throws -> ServerProfile

    func albumList(_ type: AlbumListType, size: Int, offset: Int) async throws -> [Album]
    /// Albums released between two years, newest first.
    func albums(releasedFrom newest: Int, to oldest: Int, size: Int) async throws -> [Album]
    func artists() async throws -> [Artist]
    func song(_ id: String) async throws -> Song
    /// The artist with their albums.
    func artist(_ id: String) async throws -> Artist
    /// The album with its songs in play order: by disc, then track.
    func album(_ id: String) async throws -> Album
    func search(_ query: String, artists: Int, albums: Int, songs: Int) async throws -> SearchResult
    /// Every song, a page at a time.
    func songs(offset: Int, count: Int) async throws -> [Song]
    /// Songs like this one; empty when the server has nothing to go on.
    func similarSongs(_ songId: String, count: Int) async throws -> [Song]
    func randomSongs(count: Int) async throws -> [Song]
    /// What you liked: songs, albums, artists.
    func starred() async throws -> SearchResult
    func star(songId: String) async throws
    func unstar(songId: String) async throws
    func star(albumId: String) async throws
    func unstar(albumId: String) async throws

    func playlists() async throws -> [Playlist]
    /// The playlist with its songs.
    func playlist(_ id: String) async throws -> Playlist
    func createPlaylist(name: String, songIds: [String]) async throws
    /// Adds songs to the end and removes songs by their position before this change.
    func updatePlaylist(_ id: String, songIdsToAdd: [String], songIndexesToRemove: [Int]) async throws
    func deletePlaylist(_ id: String) async throws

    /// The song's audio, as a file Apple's decoder reads (invariant #1).
    func streamURL(for song: Song) -> URL
    func coverURL(_ coverId: String, size: Int) -> URL
    /// `submission: false` says what is playing now; `true` counts a play.
    func scrobble(_ songId: String, submission: Bool, at time: Date) async throws
    func lyrics(for song: Song, profile: ServerProfile?) async throws -> Lyrics?
}

// The usual sizes, so callers can leave them out.
extension MusicServer {
    func albumList(_ type: AlbumListType, size: Int = 30) async throws -> [Album] { try await albumList(type, size: size, offset: 0) }
    func search(_ query: String, artists: Int = 10) async throws -> SearchResult { try await search(query, artists: artists, albums: 20, songs: 40) }
    func similarSongs(_ songId: String) async throws -> [Song] { try await similarSongs(songId, count: 50) }
    func updatePlaylist(_ id: String, songIdsToAdd: [String]) async throws { try await updatePlaylist(id, songIdsToAdd: songIdsToAdd, songIndexesToRemove: []) }
    func updatePlaylist(_ id: String, songIndexesToRemove: [Int]) async throws { try await updatePlaylist(id, songIdsToAdd: [], songIndexesToRemove: songIndexesToRemove) }
}
