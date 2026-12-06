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
        .background { TabReselect { popToTop() } }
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

    /// A click on the tab already shown goes back to the top of its pages, as in Apple's apps.
    private func popToTop() {
        switch tab {
        case .home: homePath = []
        case .library: libraryPath = []
        case .search: searchPath = []
        case .nowPlaying, .settings: break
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
    @Environment(MyLibrary.self) private var library
    @State private var confirmAddAll = false
    @State private var adding = false

    var body: some View {
        @Bindable var playback = playback
        @Bindable var library = library
        Form {
                Section {
                    Choice("Library Shows", selection: $library.showsEverything,
                           options: [(false, "Artists You Added"), (true, "Everything on the Server")])
                    Button(adding ? "Adding…" : "Add Every Artist on the Server Now") { confirmAddAll = true }
                        .disabled(adding)
                } header: {
                    Text("Library")
                } footer: {
                    Text("\(library.artistIds.count == 1 ? "1 artist" : "\(library.artistIds.count) artists") in your library. Add artists with Add to Library on their page; adding everything now leaves only artists that arrive later to add yourself. Search always covers the whole server.")
                }
                Section {
                    Choice("Between Albums", selection: $playback.crossfadeSeconds,
                           options: [(0, "Gapless")] + [3, 6, 9, 12].map { ($0, "Crossfade \($0) s") })
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Songs from the same album always play gaplessly.")
                }
                Section {
                    LabeledContent("Server", value: account.serverAddress)
                    LabeledContent("Signed In As", value: account.username + (account.isOcto ? " · Octo" : ""))
                    Button("Sign Out", role: .destructive) { account.signOut() }
                } header: {
                    Text("Account")
                }
            }
            .frame(maxWidth: 1100)
            .confirmationDialog("Add every artist on the server to your library?", isPresented: $confirmAddAll) {
                Button("Add All") { Task { await addAll() } }
            } message: {
                Text("Artists added to the server later stay out of your library until you add them.")
            }
    }

    private func addAll() async {
        guard let client = account.client else { return }
        adding = true
        if let artists = try? await client.artists() { library.add(artists.map(\.id)) }
        adding = false
    }
}


/// A settings row that steps to the next value on each click, as tvOS Settings does for short
/// lists (a picker's own page came up blank inside the tab).
private struct Choice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]

    init(_ title: String, selection: Binding<Value>, options: [(Value, String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        let index = options.firstIndex { $0.0 == selection } ?? 0
        Button { selection = options[(index + 1) % options.count].0 } label: {
            LabeledContent(title, value: options[index].1)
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

/// Calls `pressed` when the center button is clicked on a tab. SwiftUI's TabView doesn't report a
/// click on the tab already selected. A recognizer on the window sees the press; focus is read as
/// it starts, since by its end tvOS has moved focus into the page.
private struct TabReselect: UIViewRepresentable {
    let pressed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Host { Host(coordinator: context.coordinator) }
    func updateUIView(_ view: Host, context: Context) { context.coordinator.pressed = pressed }

    final class Host: UIView {
        let coordinator: Coordinator
        init(coordinator: Coordinator) { self.coordinator = coordinator; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() { coordinator.attach(to: window) }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var pressed: () -> Void = {}
        private weak var window: UIWindow?
        private var recognizer: UILongPressGestureRecognizer?

        func attach(to window: UIWindow?) {
            recognizer.map { $0.view?.removeGestureRecognizer($0) }
            self.window = window
            guard let window else { return }
            let tap = UILongPressGestureRecognizer(target: self, action: #selector(tapped))
            tap.minimumPressDuration = 0  // read focus as the press starts, before tvOS moves it
            tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            tap.allowedTouchTypes = []  // presses only, not every touch on the clickpad
            tap.cancelsTouchesInView = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            recognizer = tap
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func tapped(_ r: UILongPressGestureRecognizer) {
            guard r.state == .began, let window,
                  var view = UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView else { return }
            while let parent = view.superview {
                if parent is UITabBar { return pressed() }
                view = parent
            }
        }
    }
}
