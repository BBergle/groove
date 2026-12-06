import SwiftUI

/// The top tab bar. Browse and Radio join in later milestones.
struct RootView: View {
    @Environment(Playback.self) private var playback
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @State private var tab = TabChoice.home
    /// Now Playing covers everything; Menu takes it away again, back to the page it came from.
    @State private var nowPlaying = false
    @State private var returns = 0
    @State private var homePath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []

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
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .ignoresSafeArea()  // it places itself by the tab bar, in screen points
            }
        }
        .environment(\.returnsFromNowPlaying, returns)
        .onChange(of: playback.queueStarts) { nowPlaying = true }
        .fullScreenCover(isPresented: $nowPlaying, onDismiss: { returns += 1 }) { NowPlayingView() }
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

    /// A click on the tab already shown goes back to the top of its pages, as in Apple's apps.
    private func popToTop() {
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

struct SettingsView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(MyLibrary.self) private var library
    @State private var chosen: Account.Server?
    @State private var adding = false

    var body: some View {
        @Bindable var playback = playback
        @Bindable var account = account
        // A centered column of rows, as tvOS Settings draws it. The scroll view doesn't clip, so a
        // focused row can grow past the column without its corners being cut off.
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                group("Servers", footer: "Groove joins your servers into one library. A song on more than one plays from the copy chosen below; likes go to every copy. A hidden server's music stays out of Groove until you show it again.") {
                    ForEach(account.servers) { server in
                        Button { chosen = server } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(server.name)
                                    Text(server.kindName + " · " + server.user + (server.kind == .subsonic && account.isOcto ? " · Octo" : ""))
                                        .font(.callout).opacity(0.6)
                                }
                                Spacer()
                                if account.isHidden(server) { Text("Hidden").opacity(0.6) }
                            }
                        }
                        .buttonStyle(RowButtonStyle(selected: true))
                    }
                    Button { adding = true } label: { Label("Add Server", systemImage: "plus") }
                        .buttonStyle(RowButtonStyle(selected: true))
                }
                group("Library", footer: "Your library is everything on your servers except the artists you hide with Remove from Library. Albums and songs you like stay in your library either way. Search always covers everything.") {
                    InfoRow(title: "Hidden Artists", value: "\(library.hiddenArtistIds.count)")
                }
                group("Playback", footer: "Songs from the same album always play gaplessly. Each song is downloaded whole before it plays; Download Ahead readies more of what's coming, for a slow or busy network.") {
                    Choice("Between Albums", selection: $playback.crossfadeSeconds,
                           options: [(0, "Gapless")] + [3, 6, 9, 12].map { ($0, "Crossfade \($0) s") })
                    Choice("Download Ahead", selection: $playback.downloadAhead,
                           options: [(1, "Next Song"), (3, "Next 3 Songs"), (5, "Next 5 Songs"), (10, "Next 10 Songs")])
                    if account.servers.count > 1 {
                        Choice("On Several Servers", selection: $account.preferred,
                               options: [(nil, "Highest Quality")] + account.servers.map { ($0.key, "Prefer " + $0.name) })
                    }
                }
            }
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
        .confirmationDialog(chosen?.name ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { server in
            if account.isHidden(server) {
                Button("Show in Library") { account.setHidden(server, false) }
            } else if account.servers.filter({ !account.isHidden($0) }).count > 1 {
                Button("Hide from Library") { account.setHidden(server, true) }
            }
            Button("Sign Out", role: .destructive) { account.signOut(server) }
        } message: { server in
            Text("\(server.kindName) · \(server.user)")
        }
        .fullScreenCover(isPresented: $adding) { SignInView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black) }
        .onChange(of: account.servers.count) { adding = false }
    }

    private func group(_ title: String, footer: String?, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).foregroundStyle(.secondary).padding(.horizontal, 24)
            VStack(spacing: 10) { rows() }.font(.title3)
            if let footer {
                Text(footer).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 6)
            }
        }
    }
}

/// A setting that can't be changed here: the same shape as a row, quieter, never focused.
private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.06)))
    }
}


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
            HStack {
                Text(title)
                Spacer()
                Text(options[index].1).opacity(0.6)
            }
        }
        .buttonStyle(RowButtonStyle(selected: true))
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
