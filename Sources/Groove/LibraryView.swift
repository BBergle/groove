import SwiftUI

/// Apple Music's library: a list of sections on the left, the chosen one on the right. Moving
/// focus down the list switches sections, the way tvOS sidebars do.
struct LibraryView: View {
    enum Section: String, CaseIterable, Identifiable {
        case liked = "Liked Songs", albums = "Albums", artists = "Artists", playlists = "Playlists"
        var id: Self { self }
        var icon: String {
            switch self {
            case .liked: "heart"
            case .albums: "square.stack"
            case .artists: "music.mic"
            case .playlists: "music.note.list"
            }
        }
    }
    @State private var section = Section.liked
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
                case .liked: LikedView()
                case .albums: AlbumsGrid()
                case .artists: ArtistsGrid()
                case .playlists: PlaylistsGrid()
                }
            }
            .scrollClipDisabled()  // focused tiles grow past the column
            .focusSection()
        }
        .defaultFocus($focused, section, priority: .userInitiated)  // arriving from the tab bar starts in the list
    }
}

/// Every album in your library A to Z, a page of the server at a time as the grid scrolls.
struct AlbumsGrid: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    @State private var albums: [Album] = []
    @State private var offset = 0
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
        .task(id: library.hiddenArtistIds) {
            albums = []
            offset = 0
            done = false
            await loadMore()
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }

    /// Loads pages until one adds something, so a page of hidden albums doesn't stall the grid.
    private func loadMore() async {
        guard let client = account.client else { return }
        let before = albums.count
        while !done && albums.count == before {
            do {
                let more = try await client.albumList(.alphabetical, size: page, offset: offset)
                offset += more.count
                albums += more.filter { new in library.includes(new) && !albums.contains { $0.id == new.id } }
                done = more.count < page
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
    }
}

struct ArtistsGrid: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    @State private var artists: [Artist] = []
    @State private var error: String?

    var body: some View {
        LazyVGrid(columns: Layout.grid(4), alignment: .leading, spacing: 60) {
            ForEach(artists.filter { library.includes($0.id) }) { ArtistCard(artist: $0) }
        }
        .task {
            guard artists.isEmpty, let client = account.client else { return }
            do { artists = try await client.artists() } catch { self.error = error.localizedDescription }
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }
}
