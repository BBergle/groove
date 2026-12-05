import SwiftUI

/// The top tab bar. Browse and Radio join in later milestones.
struct RootView: View {
    @Environment(Playback.self) private var playback
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @State private var tab = TabChoice.listenNow

    enum TabChoice: Hashable { case nowPlaying, listenNow, library, search, settings }

    var body: some View {
        @Bindable var actions = actions
        TabView(selection: $tab) {
            if playback.current != nil {
                Tab("Now Playing", systemImage: "play.circle", value: TabChoice.nowPlaying) { NowPlayingView() }
            }
            Tab("Listen Now", systemImage: "play.square.stack", value: TabChoice.listenNow) { browsing { ListenNowView() } }
            Tab("Library", systemImage: "music.note.house", value: TabChoice.library) { browsing { LibraryView() } }
            Tab(value: TabChoice.search, role: .search) { browsing { SearchView() } }
            Tab("Settings", systemImage: "gearshape", value: TabChoice.settings) { SettingsView() }
        }
        #if DEBUG
        .task { if await DebugHooks.run(account: account, playback: playback) { tab = .nowPlaying } }
        #endif
        .sheet(item: Binding(get: { actions.adding.map(SongBatch.init) }, set: { actions.adding = $0?.songs })) {
            AddToPlaylistSheet(songs: $0.songs)
        }
    }

    private func browsing(@ViewBuilder _ root: () -> some View) -> some View {
        NavigationStack {
            root().navigationDestination(for: Route.self) { route in
                switch route {
                case .album(let id): AlbumView(albumId: id)
                case .artist(let id): ArtistView(artistId: id)
                case .playlist(let id): PlaylistView(playlistId: id)
                }
            }
        }
    }
}

struct SettingsView: View {
    @Environment(Account.self) private var account

    var body: some View {
        VStack(spacing: 24) {
            Text(account.serverAddress).font(.headline)
            Text("Signed in as \(account.username)\(account.isOcto ? " · Octo server" : "")").foregroundStyle(.secondary)
            Button("Sign Out", role: .destructive) { account.signOut() }
        }
    }
}

/// Songs on their way to a playlist, as a sheet item.
struct SongBatch: Identifiable {
    let songs: [Song]
    var id: String { songs.map(\.id).joined(separator: ",") }
}
