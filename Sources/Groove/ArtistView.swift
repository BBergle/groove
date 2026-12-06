import SwiftUI

struct ArtistView: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    let artistId: String
    @State private var artist: Artist?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let artist {
                HStack(spacing: 40) {
                    CoverImage(coverId: artist.coverArt, size: 180, round: true)
                    VStack(alignment: .leading, spacing: 20) {
                        Text(artist.name).font(.largeTitle.bold())
                        LibraryButton(artistId: artist.id)
                    }
                }
                .focusSection()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 40)
                LazyVGrid(columns: Layout.grid(), alignment: .leading, spacing: 60) {
                    ForEach(artist.album.sorted { ($0.year ?? 0) > ($1.year ?? 0) }) { AlbumCard(album: $0) }
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task {
            guard artist == nil, let client = account.client else { return }
            do { artist = try await client.artist(artistId) } catch { self.error = error.localizedDescription }
        }
    }
}

/// In Library, or Add to Library to show a hidden artist again.
struct LibraryButton: View {
    @Environment(MyLibrary.self) private var library
    let artistId: String

    var body: some View {
        let inLibrary = library.includes(artistId)
        Button { library.toggle(artistId) } label: {
            Label(inLibrary ? "In Library" : "Add to Library", systemImage: inLibrary ? "checkmark" : "plus")
        }
        .buttonStyle(.glass)
    }
}
