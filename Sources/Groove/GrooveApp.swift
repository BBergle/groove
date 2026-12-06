import SwiftUI

/// What the cache's favorites are made from: read again when any of it changes.
private struct FavoritesFrom: Hashable {
    var servers: Int, likes: Int, playlists: Int
    var pins: [Pin]
}

@main
struct GrooveApp: App {
    @State private var account = Account()
    @State private var playback = Playback()
    @State private var actions = LibraryActions()
    @State private var library = MyLibrary()

    var body: some Scene {
        WindowGroup {
            Group {
                if account.client != nil {
                    RootView()
                } else if account.restoring {
                    ProgressView()
                } else {
                    SignInView()
                }
            }
            .environment(account)
            .environment(playback)
            .environment(actions)
            .environment(library)
            .task { await account.restore() }
            // The cache lets go of what you liked or pinned last of all.
            .task(id: FavoritesFrom(servers: account.revision, likes: actions.likesChanged, playlists: actions.playlistsChanged, pins: library.pins)) {
                guard let client = account.client, let liked = try? await client.starred() else { return }
                var favorites = Favorites()
                favorites.songs.formUnion(liked.song.flatMap { Favorites.copies($0.id) })
                favorites.albums.formUnion(liked.album.flatMap { Favorites.copies($0.id) })
                for pin in library.pins {
                    switch pin.kind {
                    case .song: favorites.songs.formUnion(Favorites.copies(pin.itemId))
                    case .album: favorites.albums.formUnion(Favorites.copies(pin.itemId))
                    case .artist: favorites.artists.formUnion(Favorites.copies(pin.itemId))
                    case .playlist:
                        let songs = (try? await client.playlist(pin.itemId))?.entry ?? []
                        favorites.songs.formUnion(songs.flatMap { Favorites.copies($0.id) })
                    }
                }
                await TrackLoader.shared.setFavorites(favorites)
            }
            .onChange(of: account.revision, initial: true) {
                playback.client = account.client
                actions.client = account.client
                library.server = account.libraryKey
                if account.client == nil { playback.stop() }
            }
        }
    }
}
