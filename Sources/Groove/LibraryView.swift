import SwiftUI

/// Apple Music's library: a list of sections on the left, the chosen one on the right. Moving
/// focus down the list switches sections, the way tvOS sidebars do.
struct LibraryView: View {
    enum Section: String, CaseIterable, Identifiable {
        case albums = "Albums", artists = "Artists", playlists = "Playlists", favorites = "Favorites"
        var id: Self { self }
        var icon: String {
            switch self {
            case .albums: "square.stack"
            case .artists: "music.mic"
            case .playlists: "music.note.list"
            case .favorites: "heart"
            }
        }
    }
    @State private var section = Section.albums
    @FocusState private var focused: Section?

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Section.allCases) { choice in
                    Button { section = choice } label: { Label(choice.rawValue, systemImage: choice.icon) }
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
            ScrollView {
                switch section {
                case .albums: AlbumsGrid()
                case .artists: ArtistsGrid()
                case .playlists: PlaylistsGrid()
                case .favorites: FavoritesView()
                }
            }
            .scrollClipDisabled()  // focused tiles grow past the column
            .focusSection()
        }
        .defaultFocus($focused, section, priority: .userInitiated)  // arriving from the tab bar starts in the list
    }
}

/// Every album A to Z, a page at a time as the grid scrolls.
struct AlbumsGrid: View {
    @Environment(Account.self) private var account
    @State private var albums: [Album] = []
    @State private var done = false
    @State private var error: String?
    private let page = 60

    var body: some View {
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            ForEach(albums) { album in
                AlbumCard(album: album)
                    .onAppear { if album.id == albums.last?.id { Task { await loadMore() } } }
            }
        }
        .task { if albums.isEmpty { await loadMore() } }
        if let error { Text(error).foregroundStyle(.secondary) }
    }

    private func loadMore() async {
        guard !done, let client = account.client else { return }
        do {
            let more = try await client.albumList(.alphabetical, size: page, offset: albums.count)
            albums += more.filter { new in !albums.contains { $0.id == new.id } }
            done = more.count < page
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ArtistsGrid: View {
    @Environment(Account.self) private var account
    @State private var artists: [Artist] = []
    @State private var error: String?

    var body: some View {
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            ForEach(artists) { ArtistCard(artist: $0) }
        }
        .task {
            guard artists.isEmpty, let client = account.client else { return }
            do { artists = try await client.artists() } catch { self.error = error.localizedDescription }
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }
}
