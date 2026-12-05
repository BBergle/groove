import SwiftUI

struct ArtistView: View {
    @Environment(Account.self) private var account
    let artistId: String
    @State private var artist: Artist?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let artist {
                Text(artist.name).font(.largeTitle.bold()).frame(maxWidth: .infinity, alignment: .leading)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 300), spacing: 48)], spacing: 60) {
                    ForEach(artist.album.sorted { ($0.year ?? 0) > ($1.year ?? 0) }) { AlbumCard(album: $0) }
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .padding(.horizontal, 80)
        .task {
            guard artist == nil, let client = account.client else { return }
            do { artist = try await client.artist(artistId) } catch { self.error = error.localizedDescription }
        }
    }
}
