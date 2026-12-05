import SwiftUI

struct LibraryView: View {
    enum Section: String, CaseIterable {
        case playlists = "Playlists", artists = "Artists", albums = "Albums", favorites = "Favorites"
    }
    @State private var section = Section.albums

    var body: some View {
        ScrollView {
            Picker("Library", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .frame(width: 1000)
            .padding(.bottom, 40)
            switch section {
            case .playlists: PlaylistsGrid()
            case .artists: ArtistsGrid()
            case .albums: AlbumsGrid()
            case .favorites: FavoritesView()
            }
        }
    }
}

let gridColumns = [GridItem(.adaptive(minimum: 300, maximum: 300), spacing: 48)]

/// Every album A to Z, a page at a time as the grid scrolls.
struct AlbumsGrid: View {
    @Environment(Account.self) private var account
    @State private var albums: [Album] = []
    @State private var done = false
    @State private var error: String?
    private let page = 60

    var body: some View {
        LazyVGrid(columns: gridColumns, spacing: 60) {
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
        LazyVGrid(columns: gridColumns, spacing: 60) {
            ForEach(artists) { ArtistCard(artist: $0) }
        }
        .task {
            guard artists.isEmpty, let client = account.client else { return }
            do { artists = try await client.artists() } catch { self.error = error.localizedDescription }
        }
        if let error { Text(error).foregroundStyle(.secondary) }
    }
}

struct ArtistCard: View {
    let artist: Artist
    var size: CGFloat = 300

    var body: some View {
        NavigationLink(value: Route.artist(artist.id)) {
            CoverImage(coverId: artist.coverArt, size: size).clipShape(Circle())
        }
        .buttonStyle(.borderless)
        .overlayCaption(artist.name, "\(artist.albumCount) albums", width: size)
    }
}
