import SwiftUI

/// The top tab bar. Browse and Radio join in later milestones.
struct RootView: View {
    @Environment(Playback.self) private var playback
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @State private var tab = TabChoice.home
    /// The tab a song was picked on; Menu on Now Playing goes back there (to the same page).
    @State private var cameFrom: TabChoice?
    @State private var returns = 0
    @State private var homePath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []

    enum TabChoice: Hashable { case nowPlaying, home, library, search, settings }

    var body: some View {
        @Bindable var actions = actions
        TabView(selection: $tab) {
            if playback.current != nil {
                Tab("Now Playing", systemImage: "play.circle", value: TabChoice.nowPlaying) {
                    NowPlayingView().onExitCommand(perform: cameFrom.map { from in { tab = from; returns += 1 } })
                }
            }
            Tab("Home", systemImage: "house", value: TabChoice.home) { browsing($homePath) { HomeView() } }
            Tab("Library", systemImage: "books.vertical", value: TabChoice.library) { browsing($libraryPath) { LibraryView() } }
            Tab(value: TabChoice.search, role: .search) { browsing($searchPath) { SearchView() } }
            Tab("Settings", systemImage: "gearshape", value: TabChoice.settings) { SettingsView() }
        }
        .environment(\.returnsFromNowPlaying, returns)
        .onChange(of: playback.queueStarts) {
            if tab != .nowPlaying { cameFrom = tab }
            tab = .nowPlaying
        }
        .onChange(of: tab) { if tab != .nowPlaying { cameFrom = nil } }
        // The remote's play/pause works on every screen, as in Apple Music.
        .onPlayPauseCommand { if playback.current != nil { playback.toggle() } }
        #if DEBUG
        .task {
            if let route = DebugHooks.openRoute { homePath = [route] }
            if await DebugHooks.run(account: account, playback: playback), DebugHooks.openRoute == nil { tab = .nowPlaying }
        }
        #endif
        .sheet(item: Binding(get: { actions.adding.map(SongBatch.init) }, set: { actions.adding = $0?.songs })) {
            AddToPlaylistSheet(songs: $0.songs)
        }
    }

    private func browsing(_ path: Binding<[Route]>, @ViewBuilder _ root: () -> some View) -> some View {
        NavigationStack(path: path) {
            root().navigationDestination(for: Route.self) { route in
                switch route {
                case .album(let id): AlbumView(albumId: id)
                case .artist(let id): ArtistView(artistId: id)
                case .playlist(let id): PlaylistView(playlistId: id)
                case .mix(let mix): MixView(mix: mix)
                }
            }
        }
    }
}

struct SettingsView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback

    var body: some View {
        VStack(spacing: 24) {
            Text(account.serverAddress).font(.headline)
            Text("Signed in as \(account.username)\(account.isOcto ? " · Octo server" : "")").foregroundStyle(.secondary)
            Picker("Between albums", selection: Binding(get: { playback.crossfadeSeconds }, set: { playback.crossfadeSeconds = $0 })) {
                Text("Gapless").tag(0)
                ForEach([3, 6, 9, 12], id: \.self) { Text("Crossfade \($0) s").tag($0) }
            }
            .frame(width: 900)
            Text("Songs from the same album always play gaplessly.").font(.caption).foregroundStyle(.secondary)
            Button("Sign Out", role: .destructive) { account.signOut() }
        }
    }
}

/// Songs on their way to a playlist, as a sheet item.
struct SongBatch: Identifiable {
    let songs: [Song]
    var id: String { songs.map(\.id).joined(separator: ",") }
}

extension EnvironmentValues {
    /// Goes up each time Menu on Now Playing goes back to where the song was picked.
    @Entry var returnsFromNowPlaying = 0
}
