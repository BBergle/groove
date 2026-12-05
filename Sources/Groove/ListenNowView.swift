import SwiftUI

/// The home page, Apple Music style, from what Navidrome knows about your listening: what you
/// played lately, what is new in the library, your most played, and a few random picks.
struct ListenNowView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var shelves: [Shelf] = []
    @State private var loaded = false

    struct Shelf: Identifiable {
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
            LazyVStack(alignment: .leading, spacing: 50) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Listen Now").font(.largeTitle.bold())
                    Spacer()
                    Button { playback.shuffleLibrary() } label: { Label("Shuffle Library", systemImage: "shuffle") }
                }
                .padding(.horizontal, 80)
                ForEach(shelves) { shelf in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(shelf.title).font(.title3.bold()).padding(.horizontal, 80)
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 48) {
                                ForEach(shelf.albums) { AlbumCard(album: $0, size: 300) }
                            }
                            .padding(.horizontal, 80)
                            .padding(.vertical, 30)
                        }
                        .scrollClipDisabled()
                    }
                }
                if loaded && shelves.isEmpty {
                    Text("Play something from your Library and it shows up here.")
                        .foregroundStyle(.secondary).padding(.horizontal, 80)
                }
            }
        }
        .task(id: account.client?.baseURL) { await load() }
    }

    private func load() async {
        guard let client = account.client else { return }
        var found: [Shelf] = []
        await withTaskGroup(of: (Int, [Album]).self) { group in
            for (index, (type, _)) in Self.plan.enumerated() {
                group.addTask { (index, (try? await client.albumList(type, size: 20)) ?? []) }
            }
            var results: [Int: [Album]] = [:]
            for await (index, albums) in group { results[index] = albums }
            for (index, (type, title)) in Self.plan.enumerated() {
                if let albums = results[index], !albums.isEmpty { found.append(Shelf(id: type, title: title, albums: albums)) }
            }
        }
        shelves = found
        loaded = true
    }
}
