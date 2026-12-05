import SwiftUI

struct SearchView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var query = ""
    @State private var result: SearchResult?

    var body: some View {
        ScrollView {
            if let result {
                shelf("Artists", result.artist) { ArtistCard(artist: $0, size: 240) }
                shelf("Albums", result.album) { AlbumCard(album: $0, size: 240) }
                if !result.song.isEmpty {
                    Text("Songs").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                    TrackList(songs: result.song)
                }
            }
        }
        .searchable(text: $query)
        .task(id: query) {
            guard !query.isEmpty, let client = account.client else { result = nil; return }
            try? await Task.sleep(for: .milliseconds(300))  // wait for typing to pause
            guard !Task.isCancelled else { return }
            result = try? await client.search(query)
        }
    }

    @ViewBuilder
    private func shelf<Item: Identifiable, Card: View>(_ title: String, _ items: [Item],
                                                        @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        if !items.isEmpty {
            Text(title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 40) { ForEach(items) { card($0) } }.padding(.vertical, 30)
            }
        }
    }
}
