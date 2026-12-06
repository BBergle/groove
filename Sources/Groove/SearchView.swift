import SwiftUI

struct SearchView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var query = ""
    @State private var result: SearchResult?
    @State private var error: String?
    /// Newest first. A search is kept once something in its results is opened or played, so
    /// half-typed words never land here.
    @AppStorage("recentSearches") private var recentStore = ""
    private var recent: [String] { recentStore.split(separator: "\n").map(String.init) }

    var body: some View {
        ScrollView {
            if query.isEmpty && !recent.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Recently Searched").font(.title3.bold())
                    ForEach(recent, id: \.self) { words in
                        Button { query = words } label: { Label(words, systemImage: "clock.arrow.circlepath").font(.title3) }
                            .buttonStyle(RowButtonStyle())
                    }
                    // Last, so focus coming down from the keyboard lands on a search, not on this.
                    Button("Clear Recent Searches") { recentStore = "" }.buttonStyle(.glass).padding(.top, 20)
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else if let result {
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
            guard !query.isEmpty, let client = account.client else { result = nil; error = nil; return }
            try? await Task.sleep(for: .milliseconds(300))  // wait for typing to pause
            guard !Task.isCancelled else { return }
            do {
                // Ask for plenty of artists: the one you mean can come after dozens of "X & Y" credits.
                var found = try await client.search(query, artists: 50)
                found.artist = SearchResult.rankedArtists(found.artist, for: query)
                result = found
                error = nil
            } catch {
                // Say so, rather than leave the last search's results under the new words.
                if !Task.isCancelled { result = nil; self.error = error.localizedDescription }
            }
        }
        // Opening a result (the page goes away under it) or playing one keeps the search.
        .onDisappear(perform: remember)
        .onChange(of: playback.queueStarts) { remember() }
    }

    private func remember() {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, result != nil else { return }
        recentStore = ([words] + recent.filter { $0.caseInsensitiveCompare(words) != .orderedSame }).prefix(10).joined(separator: "\n")
    }
}
