import SwiftUI

/// The top tab bar. Browse and Radio join in later milestones.
struct RootView: View {
    @Environment(Playback.self) private var playback
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    /// Starts on Search, drawn once under black, then Home: tvOS builds a tab (and the search
    /// keyboard) the first time it shows, which made Search take a second the first time.
    @State private var tab = TabChoice.search
    @State private var warmed = false
    /// Now Playing covers everything; Menu takes it away again, back to the page it came from.
    @State private var nowPlaying = false
    @State private var returns = 0
    @State private var homePath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []
    /// A page opened from Now Playing (its album or artist): the tab it is on, and how many pages
    /// that tab had before. Menu on that page goes back to Now Playing.
    @State private var cameFrom: (tab: TabChoice, depth: Int)?
    /// Such a page is opening: the Now Playing button stands aside for a moment, or focus,
    /// coming out of the cover, lands on it rather than in the page (and Menu then leaves Groove).
    @State private var landing = false

    enum TabChoice: Hashable { case home, library, search, settings }

    var body: some View {
        @Bindable var actions = actions
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: TabChoice.home) { browsing($homePath) { HomeView() } }
            Tab("Library", systemImage: "books.vertical", value: TabChoice.library) { browsing($libraryPath) { LibraryView() } }
            Tab(value: TabChoice.search, role: .search) { browsing($searchPath) { SearchView() } }
            Tab("Settings", systemImage: "gearshape", value: TabChoice.settings) { SettingsView() }
        }
        // Now Playing's own button, left of the tab bar, while something is playing.
        .overlay(alignment: .topLeading) {
            if playback.current != nil {
                NowPlayingButton { nowPlaying = true }
                    .disabled(landing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .ignoresSafeArea()  // it places itself by the tab bar, in screen points
            }
        }
        .environment(\.returnsFromNowPlaying, returns)
        .environment(\.coveredByNowPlaying, nowPlaying)
        .environment(\.openedFromNowPlaying, cameFrom != nil)
        // Drawn once under black at launch, then Home.
        .overlay { if !warmed { Color.black.ignoresSafeArea() } }
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            tab = .home
            try? await Task.sleep(for: .milliseconds(100))
            warmed = true
        }
        .onChange(of: playback.queueStarts) { nowPlaying = true }
        // Back from the page Now Playing opened: Now Playing again. Not after going elsewhere in
        // between (another tab, the top of this one, Now Playing by another way).
        .onChange(of: [homePath.count, libraryPath.count, searchPath.count]) {
            guard let from = cameFrom, pages(of: from.tab) <= from.depth else { return }
            nowPlaying = true
        }
        .onChange(of: tab) { if cameFrom?.tab != tab { cameFrom = nil } }
        .onChange(of: nowPlaying) { if nowPlaying { cameFrom = nil } }
        .fullScreenCover(isPresented: $nowPlaying, onDismiss: { returns += 1 }) { NowPlayingView(open: show) }
        // The remote's play/pause works on every screen, as in Apple Music.
        .background { TabReselect { popToTop() } }
        .onPlayPauseCommand { if playback.current != nil { playback.toggle() } }
        #if DEBUG
        .task {
            if let route = DebugHooks.openRoute { homePath = [route] }
            if await DebugHooks.run(account: account, playback: playback), DebugHooks.openRoute == nil { nowPlaying = true }
        }
        #endif
        .sheet(item: Binding(get: { actions.adding.map(SongBatch.init) }, set: { actions.adding = $0?.songs })) {
            AddToPlaylistSheet(songs: $0.songs)
        }
    }

    /// A page from Now Playing (its album or artist): on the tab being browsed (Home from
    /// Settings), with Now Playing closed.
    private func show(_ route: Route) {
        nowPlaying = false
        if tab == .settings { tab = .home }
        cameFrom = (tab, pages(of: tab))
        switch tab {
        case .home, .settings: homePath.append(route)
        case .library: libraryPath.append(route)
        case .search: searchPath.append(route)
        }
        landing = true
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            landing = false
        }
    }

    private func pages(of tab: TabChoice) -> Int {
        switch tab {
        case .home, .settings: homePath.count
        case .library: libraryPath.count
        case .search: searchPath.count
        }
    }

    /// A click on the tab already shown goes back to the top of its pages, as in Apple's apps.
    private func popToTop() {
        cameFrom = nil
        switch tab {
        case .home: homePath = []
        case .library: libraryPath = []
        case .search: searchPath = []
        case .settings: break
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

/// Songs on their way to a playlist, as a sheet item.
struct SongBatch: Identifiable {
    let songs: [Song]
    var id: String { songs.map(\.id).joined(separator: ",") }
}

extension EnvironmentValues {
    /// Goes up each time Menu on Now Playing goes back to where the song was picked.
    @Entry var returnsFromNowPlaying = 0
    /// The page was opened from Now Playing. Focus coming out of the cover goes back to the tab
    /// bar, where Menu leaves Groove, so the page takes focus itself once it has loaded.
    @Entry var openedFromNowPlaying = false
    /// Now Playing is over the pages (their animated backgrounds rest).
    @Entry var coveredByNowPlaying = false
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
