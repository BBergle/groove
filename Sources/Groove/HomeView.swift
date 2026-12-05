import SwiftUI

/// The home page, Apple Music style: mixes made for you each week, new releases from your artists,
/// then what you played lately, what is new in the library and your most played.
struct HomeView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    @State private var shelves: [Row] = []
    @State private var mixes: [Mix] = []
    @State private var newReleases: [Album] = []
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
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                Button { playback.shuffleLibrary() } label: { Label("Shuffle Library", systemImage: "shuffle") }
                if !mixes.isEmpty {
                    Shelf(title: "Made for You", columns: 4) { ForEach(mixes) { MixCard(mix: $0) } }
                }
                if !newReleases.isEmpty {
                    Shelf(title: "New Releases") { ForEach(newReleases) { AlbumCard(album: $0) } }
                }
                ForEach(shelves) { row in
                    Shelf(title: row.title) { ForEach(row.albums) { AlbumCard(album: $0) } }
                }
                if loaded && shelves.isEmpty {
                    Text("Play something from your Library and it shows up here.").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: account.client?.baseURL) { await load() }
        .task(id: account.client?.baseURL) {
            guard let client = account.client else { return }
            let year = Calendar.current.component(.year, from: .now)
            newReleases = (try? await client.albums(releasedFrom: year, to: year - 1, size: 20)) ?? []
            mixes = await WeeklyMixes.thisWeek(client: client)
        }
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
