import SwiftUI

/// Home's rows, each of which Settings → Library can switch off.
enum HomeRow: String, CaseIterable {
    case pinned = "Pinned", mixes = "Made for You", newReleases = "New Releases"
    case recent = "Recently Played", added = "Recently Added", frequent = "Most Played"

    /// The rows switched off, their names joined by commas (UserDefaults).
    static let offKey = "home.rowsOff"
    static func off(_ stored: String) -> Set<HomeRow> { Set(stored.split(separator: ",").compactMap { HomeRow(rawValue: String($0)) }) }
}

/// The home page, Apple Music style: mixes made for you each week, new releases from your artists,
/// then what you played lately, what is new in the library and your most played.
struct HomeView: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    @State private var shelves: [Row] = []
    @State private var mixes: [Mix] = []
    @State private var newReleases: [Album] = []
    @State private var loaded = false
    /// The library New Releases and the mixes were read for: they change with it, not with each visit.
    @State private var madeFor: LibraryScope?
    @AppStorage(HomeRow.offKey) private var rowsOff = ""
    @AppStorage(WeeklyMixes.roundKey) private var mixesRound = 0

    private var scope: LibraryScope { LibraryScope(hidden: library.hiddenArtistIds, servers: account.revision, extra: "\(mixesRound)") }

    struct Row: Identifiable {
        let id: AlbumListType
        let row: HomeRow
        var albums: [Album]
    }

    private static let plan: [(AlbumListType, HomeRow)] = [(.recent, .recent), (.newest, .added), (.frequent, .frequent)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                let off = HomeRow.off(rowsOff)
                if !library.pins.isEmpty, !off.contains(.pinned) {
                    Shelf(title: "Pinned") { ForEach(library.pins) { PinCard(pin: $0) } }
                }
                if !mixes.isEmpty, !off.contains(.mixes) {
                    Shelf(title: "Made for You", columns: 4) { ForEach(mixes) { MixCard(mix: $0) } }
                }
                let releases = newReleases.filter(library.includes)
                if !releases.isEmpty, !off.contains(.newReleases) {
                    Shelf(title: "New Releases") { ForEach(releases) { AlbumCard(album: $0) } }
                }
                ForEach(shelves) { row in
                    // Recently Added is the library's; what you played is yours either way.
                    let albums = row.id == .newest ? row.albums.filter(library.includes) : row.albums
                    if !albums.isEmpty, !off.contains(row.row) { Shelf(title: row.row.rawValue) { ForEach(albums) { AlbumCard(album: $0) } } }
                }
                if loaded && shelves.isEmpty {
                    Text("Play something from your Library and it shows up here.").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: account.revision) { await load() }  // each visit, and when the servers are asked again
        .task(id: scope) {
            guard madeFor != scope, let client = account.client else { return }
            let year = Calendar.current.component(.year, from: .now)
            let releases = try? await client.albums(releasedFrom: year, to: year - 1, size: 60)
            let made = await WeeklyMixes.thisWeek(client: client, hidden: library.hiddenArtistIds)
            guard !Task.isCancelled else { return }  // left mid-read: read again on the next visit
            (newReleases, mixes) = (releases ?? newReleases, made)
            if releases != nil { madeFor = scope }
        }
    }

    private func load() async {
        guard let client = account.client else { return }
        var found: [Row] = []
        await withTaskGroup(of: (Int, [Album]).self) { group in
            for (index, (type, _)) in Self.plan.enumerated() {
                group.addTask { (index, (try? await client.albumList(type, size: type == .newest ? 60 : 20)) ?? []) }
            }
            var results: [Int: [Album]] = [:]
            for await (index, albums) in group { results[index] = albums }
            for (index, (type, row)) in Self.plan.enumerated() {
                if let albums = results[index], !albums.isEmpty { found.append(Row(id: type, row: row, albums: albums)) }
            }
        }
        shelves = found
        loaded = true
    }
}
