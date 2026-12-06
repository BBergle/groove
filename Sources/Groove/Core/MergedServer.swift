import CryptoKit
import Foundation

/// Every signed-in server as one library. Lists ask each shown server and join the answers; an
/// album, artist or song on several servers becomes one, and plays from the best copy.
///
/// Ids say where things live: a copy is "<tag>~<id>", and an item with several copies lists them
/// all, "a~1|b~2", the copy to play first. The library's first server has an empty tag, so its ids
/// stay as they always were (pins, hidden artists and saved mixes made before keep working).
struct MergedServer: MusicServer {
    struct Member: Sendable {
        var tag: String
        var name: String
        var client: any MusicServer
        var profile: ServerProfile?
        /// Hidden members still play what's queued and open pinned pages, but list nothing.
        var hidden: Bool
        /// Reached on the home network, so it wins between copies of the same quality.
        var local = false
    }

    let members: [Member]
    /// The server whose copy plays when a song is on several, by its key; nil: the best quality.
    let preferred: String?

    private var shown: [Member] { members.filter { !$0.hidden } }
    var key: String { shown.map(\.client.key).joined(separator: " + ") }

    /// A server's short, stable tag, from its key.
    static func tag(for key: String) -> String {
        String(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined().prefix(6))
    }

    func profile() async throws -> ServerProfile {
        guard let first = members.first else { throw SubsonicError.badResponse("No server is signed in.") }
        return try await first.client.profile()
    }

    // MARK: Lists, joined

    // ponytail: paging asks each server for the same page and joins them, so an alphabetical list
    // can come slightly out of order at page edges; nothing is lost or repeated.
    func albumList(_ type: AlbumListType, size: Int, offset: Int) async throws -> [Album] {
        let albums = mergeAlbums(try await each { m in try await m.client.albumList(type, size: size, offset: offset).map { tagged($0, m) } })
        return switch type {
        case .alphabetical: albums.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .byArtist: albums.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        case .byYear: albums.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        case .random: albums.shuffled()
        case .frequent: albums.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        default: albums
        }
    }

    func albums(releasedFrom newest: Int, to oldest: Int, size: Int) async throws -> [Album] {
        mergeAlbums(try await each { m in try await m.client.albums(releasedFrom: newest, to: oldest, size: size).map { tagged($0, m) } })
            .sorted { ($0.year ?? 0) > ($1.year ?? 0) }
    }

    func artists() async throws -> [Artist] {
        mergeArtists(try await each { m in try await m.client.artists().map { tagged($0, m) } })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func search(_ query: String, artists: Int, albums: Int, songs: Int) async throws -> SearchResult {
        join(try await each { m in tagged(try await m.client.search(query, artists: artists, albums: albums, songs: songs), m) })
    }

    func songs(offset: Int, count: Int) async throws -> [Song] {
        mergeSongs(try await each { m in try await m.client.songs(offset: offset, count: count).map { tagged($0, m) } })
    }

    /// Each server's whole list, so a song on two servers is one row wherever each lists it.
    func allSongs() async throws -> [Song] {
        mergeSongs(try await each { m in try await m.client.allSongs().map { tagged($0, m) } }).sorted(by: Song.byTitle)
    }

    func randomSongs(count: Int) async throws -> [Song] {
        Array(mergeSongs(try await each { m in try await m.client.randomSongs(count: count).map { tagged($0, m) } }).shuffled().prefix(count))
    }

    func starred() async throws -> SearchResult { join(try await each { m in tagged(try await m.client.starred(), m) }) }

    func playlists() async throws -> [Playlist] {
        try await each { member in
            try await member.client.playlists().map { list in
                var list = list
                list.id = id(member, list.id)
                list.coverArt = list.coverArt.map { id(member, $0) }
                list.server = members.count > 1 ? member.name : nil
                return list
            }
        }.flatMap(\.self)
    }

    // MARK: One thing, from every copy

    func song(_ id: String) async throws -> Song {
        let found = try await copies(id) { member, raw in [tagged(try await member.client.song(raw), member)] }
        return try first(mergeSongs(found), id)
    }

    /// The artist from every server that has them: the copies in the id, and any other shown
    /// server with an artist of that name.
    func artist(_ id: String) async throws -> Artist {
        var found = try await copies(id) { member, raw in [tagged(try await member.client.artist(raw), member)] }
        if let name = found.first?.first?.name {
            found += try await elsewhere(than: found) { member in
                let match = try await member.client.search(name, artists: 10, albums: 0, songs: 0).artist.first { Self.norm($0.name) == Self.norm(name) }
                guard let match else { return [] }
                return [tagged(try await member.client.artist(match.id), member)]
            }
        }
        var artist = try first(mergeArtists(found), id)
        artist.album = mergeAlbums(found.flatMap { $0.map(\.album) })
        artist.albumCount = artist.album.count
        return artist
    }

    /// The album from every server that has it; each song plays from its best copy.
    func album(_ id: String) async throws -> Album {
        var found = try await copies(id) { member, raw in [tagged(try await member.client.album(raw), member)] }
        if let album = found.first?.first {
            found += try await elsewhere(than: found) { member in
                let named = try await member.client.search(album.name, artists: 0, albums: 20, songs: 0).album.filter { Self.key(of: $0) == Self.key(of: album) }
                let match = named.first { $0.year == album.year } ?? named.first  // of several with the name, the same year's
                guard let match else { return [] }
                return [tagged(try await member.client.album(match.id), member)]
            }
        }
        var album = try first(mergeAlbums(found), id)
        let copies = found.flatMap(\.self)
        // In the play order of the copy with the most songs; songs only on another copy go last.
        let longest = copies.max { $0.song.count < $1.song.count }?.song ?? []
        let place = Dictionary(longest.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        album.song = mergeSongs(copies.map(\.song)).enumerated()
            .map { (song: $1, at: $1.id.split(separator: "|").compactMap { place[String($0)] }.min() ?? .max, was: $0) }
            .sorted { ($0.at, $0.was) < ($1.at, $1.was) }.map(\.song)
        album.songCount = album.song.count
        album.duration = album.song.reduce(0) { $0 + $1.duration }
        return album
    }

    func playlist(_ id: String) async throws -> Playlist {
        let (member, raw) = try route(id)
        var list = try await member.client.playlist(raw)
        list.id = id
        list.coverArt = list.coverArt.map { self.id(member, $0) }
        list.entry = list.entry.map { tagged($0, member) }
        return list
    }

    func similarSongs(_ songId: String, count: Int) async throws -> [Song] {
        let (member, raw) = try route(songId)
        return try await member.client.similarSongs(raw, count: count).map { tagged($0, member) }
    }

    // MARK: Changes: likes and plays go to every copy

    func star(songId: String) async throws { try await everyCopy(songId) { try await $0.client.star(songId: $1) } }
    func unstar(songId: String) async throws { try await everyCopy(songId) { try await $0.client.unstar(songId: $1) } }
    func star(albumId: String) async throws { try await everyCopy(albumId) { try await $0.client.star(albumId: $1) } }
    func unstar(albumId: String) async throws { try await everyCopy(albumId) { try await $0.client.unstar(albumId: $1) } }

    func scrobble(_ songId: String, submission: Bool, at time: Date) async throws {
        try await everyCopy(songId) { try await $0.client.scrobble($1, submission: submission, at: time) }
    }

    /// Made on the server of the first song's copy that plays (or the first server shown); songs that
    /// server doesn't have are left out.
    func createPlaylist(name: String, songIds: [String]) async throws {
        let target = songIds.first.flatMap { try? route($0).0 } ?? shown.first ?? members[0]
        try await target.client.createPlaylist(name: name, songIds: songIds.compactMap { raw(of: $0, on: target) })
    }

    /// A playlist lives on one server; only songs that server has can join it.
    func updatePlaylist(_ id: String, songIdsToAdd: [String], songIndexesToRemove: [Int]) async throws {
        let (member, raw) = try route(id)
        let own = songIdsToAdd.compactMap { self.raw(of: $0, on: member) }
        // None of them is on that server: say so, rather than add nothing and look as if it worked.
        if own.isEmpty, !songIdsToAdd.isEmpty {
            throw SubsonicError.badResponse("That playlist is on \(member.name), which doesn't have \(songIdsToAdd.count == 1 ? "this song" : "these songs").")
        }
        try await member.client.updatePlaylist(raw, songIdsToAdd: own, songIndexesToRemove: songIndexesToRemove)
    }

    func deletePlaylist(_ id: String) async throws {
        let (member, raw) = try route(id)
        try await member.client.deletePlaylist(raw)
    }

    // MARK: Playing: the first copy

    func streamURL(for song: Song) -> URL {
        guard let (member, raw) = try? route(song.id) else { return URL(fileURLWithPath: "/missing") }
        var own = song
        own.id = raw
        return member.client.streamURL(for: own)
    }

    func coverURL(_ coverId: String, size: Int) -> URL {
        guard let (member, raw) = try? route(coverId) else { return URL(fileURLWithPath: "/missing") }
        return member.client.coverURL(raw, size: size)
    }

    /// From the first copy that has them: one server may have lyrics where another has none.
    func lyrics(for song: Song, profile: ServerProfile?) async throws -> Lyrics? {
        for copy in song.id.split(separator: "|") {
            guard let (member, raw) = locate(String(copy)) else { continue }
            var own = song
            own.id = raw
            if let found = try? await member.client.lyrics(for: own, profile: member.profile), !found.isEmpty { return found }
        }
        return nil
    }

    /// The servers holding the copies in `id`, the one that plays first.
    func serverNames(of id: String) -> [String] {
        id.split(separator: "|").compactMap { locate(String($0))?.0.name }
    }

    // MARK: Ids

    private func id(_ member: Member, _ raw: String) -> String { member.tag.isEmpty ? raw : member.tag + "~" + raw }

    /// The member and its own id for the first copy in `id`.
    private func route(_ id: String) throws -> (Member, String) {
        guard let first = id.split(separator: "|").first, let found = locate(String(first)) else {
            throw SubsonicError.badResponse("That server isn't signed in any more.")
        }
        return found
    }

    private func locate(_ copy: String) -> (Member, String)? {
        let parts = copy.split(separator: "~", maxSplits: 1).map(String.init)
        let (tag, raw) = parts.count == 2 ? (parts[0], parts[1]) : ("", copy)
        return members.first { $0.tag == tag }.map { ($0, raw) }
    }

    /// This member's own id among the copies in `id`.
    private func raw(of id: String, on member: Member) -> String? {
        id.split(separator: "|").lazy.compactMap { self.locate(String($0)) }.first { $0.0.tag == member.tag }?.1
    }

    private func tagged(_ song: Song, _ member: Member) -> Song {
        var song = song
        song.id = id(member, song.id)
        song.albumId = song.albumId.map { id(member, $0) }
        song.artistId = song.artistId.map { id(member, $0) }
        song.coverArt = song.coverArt.map { id(member, $0) }
        return song
    }

    private func tagged(_ album: Album, _ member: Member) -> Album {
        var album = album
        album.id = id(member, album.id)
        album.artistId = album.artistId.map { id(member, $0) }
        album.coverArt = album.coverArt.map { id(member, $0) }
        album.song = album.song.map { tagged($0, member) }
        return album
    }

    private func tagged(_ artist: Artist, _ member: Member) -> Artist {
        var artist = artist
        artist.id = id(member, artist.id)
        artist.coverArt = artist.coverArt.map { id(member, $0) }
        artist.album = artist.album.map { tagged($0, member) }
        return artist
    }

    private func tagged(_ result: SearchResult, _ member: Member) -> SearchResult {
        var result = result
        result.artist = result.artist.map { tagged($0, member) }
        result.album = result.album.map { tagged($0, member) }
        result.song = result.song.map { tagged($0, member) }
        return result
    }

    // MARK: Asking several servers

    /// Asks every shown server at once, in member order; a server that fails is left out unless all do.
    private func each<T: Sendable>(_ ask: @escaping @Sendable (Member) async throws -> T) async throws -> [T] {
        try await gather(shown) { member in try await ask(member) }
    }

    private func gather<T: Sendable>(_ who: [Member], _ ask: @escaping @Sendable (Member) async throws -> T) async throws -> [T] {
        let answers = await withTaskGroup(of: (Int, Result<T, Error>).self) { group in
            for (i, member) in who.enumerated() {
                group.addTask { (i, await Result { try await ask(member) }) }
            }
            var all: [(Int, Result<T, Error>)] = []
            for await answer in group { all.append(answer) }
            return all.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let worked = answers.compactMap { try? $0.get() }
        if worked.isEmpty, let failure = answers.first { _ = try failure.get() }
        return worked
    }

    /// Fetches each copy named in `id`, tagged as theirs.
    private func copies<T: Sendable>(_ id: String, _ fetch: @escaping @Sendable (Member, String) async throws -> [T]) async throws -> [[T]] {
        let located = id.split(separator: "|").compactMap { locate(String($0)) }
        let answers = await withTaskGroup(of: (Int, [T]?).self) { group in
            for (i, (member, raw)) in located.enumerated() { group.addTask { (i, try? await fetch(member, raw)) } }
            var all: [(Int, [T]?)] = []
            for await answer in group { all.append(answer) }
            return all.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        guard !answers.isEmpty else { throw SubsonicError.badResponse("None of the servers has that any more.") }
        return answers
    }

    /// Asks the shown servers not already in `found` for their copy.
    private func elsewhere<T: Sendable>(than found: [[T]], _ ask: @escaping @Sendable (Member) async throws -> [T]) async throws -> [[T]]
    where T: Tagged {
        let have = Set(found.flatMap { $0.flatMap { $0.id.split(separator: "|").map { self.locate(String($0))?.0.tag ?? "" } } })
        return (try? await gather(shown.filter { !have.contains($0.tag) }, ask)) ?? []
    }

    private func everyCopy(_ id: String, _ change: @escaping @Sendable (Member, String) async throws -> Void) async throws {
        let located = id.split(separator: "|").compactMap { locate(String($0)) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (member, raw) in located { group.addTask { try await change(member, raw) } }
            try await group.waitForAll()
        }
    }

    private func first<T>(_ items: [T], _ id: String) throws -> T {
        guard let item = items.first else { throw SubsonicError.badResponse("None of the servers has \(id).") }
        return item
    }

    // MARK: Joining

    /// Lowercase letters and digits only, accents dropped: "Beyoncé – Lemonade" and "beyonce lemonade" match.
    /// A name with neither ("?", "…") stays as it is, so such names don't all match each other.
    static func norm(_ text: String) -> String {
        let plain = String(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars
            .filter(CharacterSet.alphanumerics.contains).map(Character.init))
        return plain.isEmpty ? text.lowercased() : plain
    }

    static func key(of album: Album) -> String { norm(album.artist) + "|" + norm(album.name) }
    static func key(of song: Song) -> String { norm(song.album ?? "") + "|" + norm(song.title) + "|\(song.discNumber ?? 1)" }

    /// Whether copy `a` beats copy `b`: lossless first; then bit depth and sample rate when both
    /// servers say, else the bit rate when both say (within 5% counts as the same: servers measure
    /// one file a little differently); then the server on the home network; then the first server.
    /// What a server doesn't say (Plex lists no bit rate in an album) counts as the same.
    static func better(_ a: Song, local aLocal: Bool, than b: Song, local bLocal: Bool) -> Bool {
        let lossless = { (s: Song) in ["flac", "alac", "wav", "wave", "aif", "aiff", "aifc"].contains(s.suffix?.lowercased() ?? "") }
        if lossless(a) != lossless(b) { return lossless(a) }
        if let ad = a.bitDepth, let ar = a.samplingRate, let bd = b.bitDepth, let br = b.samplingRate, (ad, ar) != (bd, br) {
            return (ad, ar) > (bd, br)
        }
        if let x = a.bitRate.map(Double.init), let y = b.bitRate.map(Double.init), x > 0, y > 0, abs(x - y) > 0.05 * max(x, y) {
            return x > y
        }
        return aLocal && !bLocal
    }

    /// A private address (or a Plex address that names one): this network, not the internet or Plex's relay.
    nonisolated static func isLocal(_ url: URL?) -> Bool {
        guard var host = url?.host()?.lowercased() else { return false }
        if host.hasSuffix(".plex.direct"), let first = host.split(separator: ".").first {
            host = first.replacingOccurrences(of: "-", with: ".")  // 192-168-0-10.<id>.plex.direct
        }
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return host.hasPrefix("fe80:") || host.hasPrefix("fd") || host.hasPrefix("fc") }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 169 && parts[1] == 254)
    }

    /// One song for each set of copies, the copy to play first in its id.
    private func mergeSongs(_ lists: [[Song]]) -> [Song] {
        group(lists.flatMap(\.self), by: Self.key(of:), alike: { $0.track == $1.track }).map { copies in
            let best = preferred.flatMap { key in copies.first { route(of: $0)?.client.key == key } }
                ?? copies.dropFirst().reduce(copies[0]) { best, copy in
                    Self.better(copy, local: route(of: copy)?.local ?? false, than: best, local: route(of: best)?.local ?? false) ? copy : best
                }
            var song = best
            song.id = ([best] + copies.filter { $0.id != best.id }).map(\.id).joined(separator: "|")
            if copies.contains(where: \.isStarred) { song.starred = song.starred ?? "yes" }
            return song
        }
    }

    private func mergeAlbums(_ lists: [[Album]]) -> [Album] {
        group(lists.flatMap(\.self), by: Self.key(of:), alike: { $0.year == $1.year }).map { copies in
            var album = copies[0]
            album.id = copies.map(\.id).joined(separator: "|")
            album.artistId = joinedIds(copies.map(\.artistId))
            album.songCount = copies.map(\.songCount).max() ?? 0
            album.playCount = copies.compactMap(\.playCount).max()
            album.releaseTypes = album.releaseTypes.isEmpty ? copies.first { !$0.releaseTypes.isEmpty }?.releaseTypes ?? [] : album.releaseTypes
            if copies.contains(where: { $0.starred != nil }) { album.starred = album.starred ?? "yes" }
            return album
        }
    }

    private func mergeArtists(_ lists: [[Artist]]) -> [Artist] {
        group(lists.flatMap(\.self), by: { Self.norm($0.name) }).map { copies in
            var artist = copies[0]
            artist.id = copies.map(\.id).joined(separator: "|")
            artist.albumCount = copies.map(\.albumCount).max() ?? 0
            return artist
        }
    }

    private func join(_ results: [SearchResult]) -> SearchResult {
        var out = SearchResult()
        out.artist = mergeArtists(results.map(\.artist))
        out.album = mergeAlbums(results.map(\.album))
        out.song = mergeSongs(results.map(\.song))
        return out
    }

    private func joinedIds(_ ids: [String?]) -> String? {
        let all = ids.compactMap(\.self)
        return all.isEmpty ? nil : all.joined(separator: "|")
    }

    private func route(of song: Song) -> Member? { try? route(song.id).0 }

    /// Items grouped by key, in the order each group first shows up. A group takes one copy from
    /// each server, so one server's own things of the same name stay apart (two "Interlude"s on a
    /// disc, an artist's three albums all called "Weezer"). Each joins the other server's copy that
    /// is `alike` (same track number, same year) when there is one, else the first still free.
    private func group<T: Tagged>(_ items: [T], by key: (T) -> String, alike: (T, T) -> Bool = { _, _ in true }) -> [[T]] {
        var groups: [[T]] = []
        var servers: [Set<Substring>] = []  // the servers each group has a copy from
        var places: [String: [Int]] = [:]   // the groups under each key
        /// Puts `item` with a free copy that is alike, or (`settle`) any free copy, or on its own.
        /// False when it should wait: free copies exist but none is alike, and one of its own
        /// server's later items may be the one that is.
        func place(_ item: T, settle: Bool) -> Bool {
            let k = key(item)
            let parts = item.id.split(separator: "~", maxSplits: 1)
            let server = parts.count == 2 ? parts[0] : ""
            let free = places[k]?.filter { !servers[$0].contains(server) } ?? []
            if let at = free.first(where: { alike(groups[$0][0], item) }) ?? (settle ? free.first : nil) {
                groups[at].append(item)
                servers[at].insert(server)
            } else if free.isEmpty {
                places[k, default: []].append(groups.count)
                groups.append([item])
                servers.append([server])
            } else {
                return false
            }
            return true
        }
        let waiting = items.filter { !place($0, settle: false) }
        for item in waiting { _ = place(item, settle: true) }
        return groups
    }
}

/// Things whose id names their copies.
protocol Tagged { var id: String { get } }
extension Album: Tagged {}
extension Artist: Tagged {}
extension Song: Tagged {}
