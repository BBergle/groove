import SwiftUI

/// The home page, Apple Music style, from what Navidrome knows about your listening: what you
/// played lately, what is new in the library, your most played, and a few random picks.
struct ListenNowView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var shelves: [Row] = []
    @State private var loaded = false

    struct Row: Identifiable {
        let id: AlbumListType
        let title: String
        var albums: [Album]
    }

    private static let plan: [(AlbumListType, String)] = [
        (.recent, "Recently Played"),
        (.newest, "Recently Added"),
        (.frequent, "Most Played"),
        (.random, "Something Different"),
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                Button { playback.shuffleLibrary() } label: { Label("Shuffle Library", systemImage: "shuffle") }
                ForEach(shelves) { row in
                    Shelf(title: row.title) { ForEach(row.albums) { AlbumCard(album: $0) } }
                }
                if loaded && shelves.isEmpty {
                    Text("Play something from your Library and it shows up here.").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: account.client?.baseURL) { await load() }
    }

    private func load() async {
        guard let client = account.client else { return }
        var found: [Row] = []
        await withTaskGroup(of: (Int, [Album]).self) { group in
            for (index, (type, _)) in Self.plan.enumerated() {
                group.addTask { (index, (try? await client.albumList(type, size: 20)) ?? []) }
            }
            var results: [Int: [Album]] = [:]
            for await (index, albums) in group { results[index] = albums }
            for (index, (type, title)) in Self.plan.enumerated() {
                if let albums = results[index], !albums.isEmpty { found.append(Row(id: type, title: title, albums: albums)) }
            }
        }
        shelves = found
        loaded = true
    }
}
