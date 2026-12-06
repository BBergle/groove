import SwiftUI

struct SearchView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var query = ""
    @State private var result: SearchResult?

    var body: some View {
        ScrollView {
            if let result {
                LazyVStack(alignment: .leading, spacing: 60) {
                    if !result.artist.isEmpty {
                        Shelf(title: "Artists", columns: 6) { ForEach(result.artist) { ArtistCard(artist: $0) } }
                    }
                    if !result.album.isEmpty {
                        Shelf(title: "Albums") { ForEach(result.album) { AlbumCard(album: $0) } }
                    }
                    if !result.song.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Songs").font(.title3.bold())
                            TrackList(songs: result.song)
                        }
                    }
                }
            }
        }
        .searchable(text: $query)
        .task(id: query) {
            guard !query.isEmpty, let client = account.client else { result = nil; return }
            try? await Task.sleep(for: .milliseconds(300))  // wait for typing to pause
            guard !Task.isCancelled else { return }
            // Ask for plenty of artists: the one you mean can come after dozens of "X & Y" credits.
            guard var found = try? await client.search(query, artists: 50) else { return }
            found.artist = SearchResult.rankedArtists(found.artist, for: query)
            result = found
        }
    }
}
