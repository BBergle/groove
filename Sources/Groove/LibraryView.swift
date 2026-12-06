import SwiftUI

/// Apple Music's library: a list of sections on the left, the chosen one on the right. Moving
/// focus down the list switches sections, the way tvOS sidebars do.
struct LibraryView: View {
    enum Section: String, CaseIterable, Identifiable {
        case liked = "Liked Songs", likedAlbums = "Liked Albums", songs = "Songs", albums = "Albums", artists = "Artists", playlists = "Playlists"
        var id: Self { self }
        /// Which section the Library opens on (Settings → Library).
        static let startKey = "library.start"
        var icon: String {
            switch self {
            case .liked: "heart"
            case .likedAlbums: "heart.square"
            case .songs: "music.note"
            case .albums: "square.stack"
            case .artists: "music.mic"
            case .playlists: "music.note.list"
            }
        }
    }
    @Environment(Account.self) private var account
    @State private var section = Section(rawValue: UserDefaults.standard.string(forKey: Section.startKey) ?? "") ?? .liked
    @FocusState private var focused: Section?

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 4) {
                if account.shownServers.count > 1 { serverChoice.padding(.bottom, 20) }
                ForEach(Section.allCases) { choice in
                    Button { section = choice } label: { Label(choice.rawValue, systemImage: choice.icon).font(.row) }
                        .buttonStyle(RowButtonStyle(selected: section == choice))
                        .focused($focused, equals: choice)
                }
            }
            .frame(width: 360)
            .frame(maxHeight: .infinity, alignment: .top)
            .focusSection()
            // Coming back from the grid lands on the section being shown, not the nearest row.
            .defaultFocus($focused, section, priority: .userInitiated)
            .onChange(of: focused) { if let focused { section = focused } }
            // Every section stays loaded (and keeps its scroll position); only the chosen one shows
            // and takes focus, so moving down the list switches at once instead of loading again.
            ZStack(alignment: .topLeading) {
                ForEach(Section.allCases) { choice in
                    ScrollView { page(choice) }
                        .scrollClipDisabled()  // focused tiles grow past the column
                        .opacity(choice == section ? 1 : 0)
                        .disabled(choice != section)
                }
            }
            .id(account.libraryServer)  // another server's music: every section reads again
            .focusSection()
        }
        .defaultFocus($focused, section, priority: .userInitiated)  // arriving from the tab bar starts in the list
    }

    /// All servers or one, when there are several.
    private var serverChoice: some View {
        @Bindable var account = account
        let name = account.shownServers.first { $0.key == account.libraryServer }?.name ?? "All Servers"
        return Menu {
            Picker("Server", selection: $account.libraryServer) {
                Text("All Servers").tag(String?.none)
                ForEach(account.shownServers) { Text($0.name).tag(Optional($0.key)) }
            }
        } label: {
            Label(name, systemImage: "server.rack").lineLimit(1)
        }
        .buttonStyle(.glass)
    }

    @ViewBuilder private func page(_ choice: Section) -> some View {
        switch choice {
        case .liked: LikedView()
        case .likedAlbums: LikedAlbumsGrid()
        case .songs: SongsList(showing: section == .songs)
        case .albums: AlbumsGrid()
        case .artists: ArtistsGrid()
        case .playlists: PlaylistsGrid()
        }
    }
}

/// What a library list was read for: it starts over when the artists you hid change, or the
/// servers do (one added, hidden, shown or signed out).
struct LibraryScope: Hashable {
    var hidden: Set<String>
    var servers: Int
    /// Anything else a list depends on: the order chosen in Settings, say.
    var extra = ""
}

/// How Library → Albums is ordered (Settings → Library).
enum AlbumOrder: String, CaseIterable {
    case title = "Title", artist = "Artist", year = "Year", added = "Recently Added"
    static let key = "library.albumOrder"

    var list: AlbumListType {
        switch self {
        case .title: .alphabetical
        case .artist: .byArtist
        case .year: .byYear
        case .added: .newest
        }
    }
}

/// How Library → Songs is ordered (Settings → Library).
enum SongOrder: String, CaseIterable {
    case title = "Title", artist = "Artist", album = "Album"
    static let key = "library.songOrder"

    func sorted(_ songs: [Song]) -> [Song] {
        switch self {
        case .title: songs.sorted(by: Song.byTitle)
        case .artist: songs.sorted { Self.inOrder($0, $1, by: [$0.artist ?? "", $0.album ?? ""], [$1.artist ?? "", $1.album ?? ""]) }
        case .album: songs.sorted { Self.inOrder($0, $1, by: [$0.album ?? ""], [$1.album ?? ""]) }
        }
    }

    /// By these words in turn (as Apple's lists sort), then as the album plays: disc, track.
    private static func inOrder(_ a: Song, _ b: Song, by left: [String], _ right: [String]) -> Bool {
        for (one, other) in zip(left, right) {
            let order = one.localizedStandardCompare(other)
            if order != .orderedSame { return order == .orderedAscending }
        }
        return (a.discNumber ?? 1, a.track ?? 0, a.title) < (b.discNumber ?? 1, b.track ?? 0, b.title)
    }
}

/// Every album in your library, in the order chosen in Settings (by title unless changed), a page
/// of the server at a time as the grid scrolls.
struct AlbumsGrid: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    @State private var albums: [Album] = []
    @State private var offset = 0
    @State private var done = false
    @State private var loading = false
    /// Goes up when the grid starts over, so a page still on its way for the old one is dropped.
    @State private var round = 0
    /// The library the grid was read for (hidden artists, servers); nil before the first read.
    @State private var readFor: LibraryScope?
    @State private var error: String?
    private let page = 60
    @AppStorage(AlbumOrder.key) private var order = AlbumOrder.title
    private var scope: LibraryScope { LibraryScope(hidden: library.hiddenArtistIds, servers: account.revision, extra: order.rawValue) }

    var body: some View {
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            ForEach(albums) { album in
                AlbumCard(album: album)
                    .onAppear { if album.id == albums.last?.id { Task { await loadMore() } } }
            }
        }
        .task(id: scope) {
            // Only when the library changed. This also runs each time the grid shows again (back
            // from an album): starting over then emptied the grid, so it lost its place and focus
            // fell to the list on the left.
            guard readFor != scope else {
                if albums.isEmpty, !done { await loadMore() }  // the first read was cut short or failed
                return
            }
            readFor = scope
            round += 1
            albums = []
            offset = 0
            done = false
            loading = false
            await loadMore()
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }

    /// Loads pages until one adds something, so a page of hidden albums doesn't stall the grid.
    /// One at a time: the last tile showing again mid-load asked for the same page twice, and the
    /// page after it was then skipped.
    private func loadMore() async {
        guard !loading, let client = account.libraryClient else { return }
        let mine = round
        loading = true
        defer { if mine == round { loading = false } }
        let before = albums.count
        while !done && albums.count == before {
            do {
                let more = try await client.albumList(order.list, size: page, offset: offset)
                guard mine == round else { return }
                error = nil
                offset += more.count
                albums += more.filter { new in library.includes(new) && !albums.contains { $0.id == new.id } }
                done = more.count < page
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
                return
            }
        }
    }
}

/// Every song in your library, by title unless Settings says otherwise. Shuffle mixes the whole library.
struct SongsList: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @Environment(MyLibrary.self) private var library
    /// The Songs section is the one showing: the whole list is only read once it is looked at.
    let showing: Bool
    @State private var songs: [Song] = []
    /// The library the list was read for (hidden artists, servers); nil before the first read.
    @State private var readFor: LibraryScope?
    @State private var error: String?
    @AppStorage(SongOrder.key) private var order = SongOrder.title
    private var scope: LibraryScope { LibraryScope(hidden: library.hiddenArtistIds, servers: account.revision) }
    private struct Wanted: Hashable { var scope: LibraryScope; var showing: Bool }

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            HStack(spacing: 24) {
                Button { playback.setQueue(songs) } label: { Label("Play", systemImage: "play.fill") }
                    .mainButton(.orange)
                    .disabled(songs.isEmpty)
                Button { playback.shuffleLibrary(hiding: library.hiddenArtistIds) } label: { ShuffleLabel() }
            }
            .buttonStyle(.glass)
            TrackList(songs: songs)
            if readFor != scope, error == nil { ProgressView().frame(maxWidth: .infinity) }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .task(id: Wanted(scope: scope, showing: showing)) {
            // Once, and again when the library changes; the list is replaced, never emptied (invariant #14).
            let scope = scope
            guard showing, readFor != scope, let client = account.libraryClient else { return }
            do {
                let all = try await client.allSongs()
                songs = order.sorted(all.filter { $0.isStarred || library.includes($0.artistId) })
                readFor = scope
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .onChange(of: order) { songs = order.sorted(songs) }
    }
}

/// The albums you liked, newest like first, as the server lists them.
struct LikedAlbumsGrid: View {
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @State private var albums: [Album]?
    @State private var error: String?

    var body: some View {
        // Unliking one here takes it away at once.
        let shown = albums?.filter(actions.isStarred) ?? []
        if albums != nil && shown.isEmpty {
            Text("No liked albums yet. Choose Like in an album's menu, or the heart on its page.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            ForEach(shown) { AlbumCard(album: $0) }
        }
        .task(id: actions.likesChanged) {
            guard let client = account.libraryClient else { return }
            do { albums = try await client.starred().album } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }
}

struct ArtistsGrid: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    @State private var artists: [Artist] = []
    /// The servers the artists were read for (see `LibraryScope`).
    @State private var readFor: Int?
    @State private var error: String?

    var body: some View {
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            ForEach(artists.filter { library.includes($0.id) }) { ArtistCard(artist: $0) }
        }
        .task(id: account.revision) {
            // Once, and again when the servers change; the list is replaced, never emptied (invariant #14).
            guard readFor != account.revision, let client = account.libraryClient else { return }
            do {
                artists = try await client.artists()
                readFor = account.revision
                error = nil
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }
}
