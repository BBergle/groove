import Foundation

/// One music library on a Plex Media Server. Every request carries the server's token in a
/// header; stream and cover addresses carry it in the query, so keep them out of logs.
struct PlexClient: MusicServer {
    let library: PlexLibrary
    var session: URLSession = .shared

    var key: String { "plex://\(library.machineId)/\(library.section)" }
    private var base: String { library.url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
    private var all: String { "/library/sections/\(library.section)/all" }

    func profile() async throws -> ServerProfile {
        let data = try await fetch(request("/"))
        let root = try JSONDecoder().decode(PlexRoot.self, from: data)
        return ServerProfile(version: "", type: "plex", serverVersion: root.version, extensions: [])
    }

    // MARK: Library

    func albumList(_ type: AlbumListType, size: Int, offset: Int) async throws -> [Album] {
        // `name>>` means "more than" in Plex's filters.
        let (sort, filter): (String, [(String, String)]) = switch type {
        case .newest: ("addedAt:desc", [])
        case .recent: ("lastViewedAt:desc", [("viewCount>>", "0")])
        case .frequent: ("viewCount:desc", [("viewCount>>", "0")])
        case .random: ("random", [])
        case .starred: ("titleSort", [("userRating>>", "8")])
        case .alphabetical: ("titleSort", [])
        case .byArtist: ("artist.titleSort,titleSort", [])
        case .byYear: ("year:desc,titleSort", [])
        }
        return try await items(all, [("type", "9"), ("sort", sort)] + filter, start: offset, size: size)
    }

    func albums(releasedFrom newest: Int, to oldest: Int, size: Int) async throws -> [Album] {
        let years = (min(oldest, newest)...max(oldest, newest)).map(String.init).joined(separator: ",")
        return try await items(all, [("type", "9"), ("year", years), ("sort", "originallyAvailableAt:desc")], size: size)
    }

    func artists() async throws -> [Artist] { try await items(all, [("type", "8"), ("sort", "titleSort")]) }

    func song(_ id: String) async throws -> Song { try await one("/library/metadata/\(id)") }

    func artist(_ id: String) async throws -> Artist {
        async let albums: [Album] = items("/library/metadata/\(id)/children")
        var artist: Artist = try await one("/library/metadata/\(id)")
        artist.album = try await albums
        artist.albumCount = artist.album.count
        return artist
    }

    func album(_ id: String) async throws -> Album {
        async let songs: [Song] = items("/library/metadata/\(id)/children")
        var album: Album = try await one("/library/metadata/\(id)")
        album.song = try await songs.sorted { ($0.discNumber ?? 1, $0.track ?? .max) < ($1.discNumber ?? 1, $1.track ?? .max) }
        album.songCount = album.song.count
        album.duration = album.song.reduce(0) { $0 + $1.duration }
        return album
    }

    func search(_ query: String, artists: Int, albums: Int, songs: Int) async throws -> SearchResult {
        let limit = max(artists, albums, songs)
        let data = try await fetch(request("/hubs/search", [("query", query), ("sectionId", library.section), ("limit", "\(limit)")]))
        var found = try JSONDecoder().decode(PlexHubs.self, from: data).result
        found.artist = Array(found.artist.prefix(artists))
        found.album = Array(found.album.prefix(albums))
        found.song = Array(found.song.prefix(songs))
        return found
    }

    func songs(offset: Int, count: Int) async throws -> [Song] {
        try await items(all, [("type", "10"), ("sort", "titleSort")], start: offset, size: count)
    }

    /// Plex's sonic analysis (Plex Pass); fails or comes back empty without it.
    func similarSongs(_ songId: String, count: Int) async throws -> [Song] {
        try await items("/library/metadata/\(songId)/nearest", [("limit", "\(count)")])
    }

    func randomSongs(count: Int) async throws -> [Song] {
        try await items(all, [("type", "10"), ("sort", "random")], size: count)
    }

    /// Liked means loved: a rating of 9 or 10 (Plexamp's heart is 10).
    func starred() async throws -> SearchResult {
        let loved = [("userRating>>", "8"), ("sort", "lastRatedAt:desc")]
        async let songs: [Song] = items(all, [("type", "10")] + loved)
        async let albums: [Album] = items(all, [("type", "9")] + loved)
        async let artists: [Artist] = items(all, [("type", "8")] + loved)
        var result = SearchResult()
        (result.song, result.album, result.artist) = try await (songs, albums, artists)
        return result
    }

    func star(songId: String) async throws { try await rate(songId, 10) }
    func unstar(songId: String) async throws { try await rate(songId, -1) }
    func star(albumId: String) async throws { try await rate(albumId, 10) }
    func unstar(albumId: String) async throws { try await rate(albumId, -1) }

    private func rate(_ id: String, _ rating: Int) async throws {
        try await fetch(request("/:/rate", [("key", id), ("identifier", "com.plexapp.plugins.library"), ("rating", "\(rating)")], method: "PUT"))
    }

    // MARK: Playlists

    func playlists() async throws -> [Playlist] { try await items("/playlists", [("playlistType", "audio")]) }

    func playlist(_ id: String) async throws -> Playlist {
        async let songs: [Song] = items("/playlists/\(id)/items")
        var playlist: Playlist = try await one("/playlists/\(id)")
        playlist.entry = try await songs
        return playlist
    }

    func createPlaylist(name: String, songIds: [String]) async throws {
        try await fetch(request("/playlists", [("type", "audio"), ("title", name), ("smart", "0"), ("uri", uri(songIds))], method: "POST"))
    }

    func updatePlaylist(_ id: String, songIdsToAdd: [String], songIndexesToRemove: [Int]) async throws {
        if !songIndexesToRemove.isEmpty {  // Plex removes by each entry's own id, not its position
            let entries: [PlexPlaylistEntry] = try await items("/playlists/\(id)/items")
            for index in songIndexesToRemove where entries.indices.contains(index) {
                try await fetch(request("/playlists/\(id)/items/\(entries[index].id)", method: "DELETE"))
            }
        }
        if !songIdsToAdd.isEmpty {
            try await fetch(request("/playlists/\(id)/items", [("uri", uri(songIdsToAdd))], method: "PUT"))
        }
    }

    func deletePlaylist(_ id: String) async throws { try await fetch(request("/playlists/\(id)", method: "DELETE")) }

    /// Songs by their ids, as Plex names them when making or filling a playlist.
    private func uri(_ ids: [String]) -> String {
        "server://\(library.machineId)/com.plexapp.plugins.library/library/metadata/" + ids.joined(separator: ",")
    }

    // MARK: Playing

    /// The file exactly as stored.
    // ponytail: codecs Apple can't decode (Ogg, Opus, WavPack...) don't play from Plex yet; its
    // transcoder needs a playback session, unlike Navidrome's `format=flac` (invariant #1).
    func streamURL(for song: Song) -> URL {
        address(song.file ?? "/library/metadata/\(song.id)", library.token.isEmpty ? [] : [("X-Plex-Token", library.token)])
    }

    func coverURL(_ coverId: String, size: Int) -> URL {
        address("/photo/:/transcode", [("url", coverId), ("width", "\(size)"), ("height", "\(size)"), ("minSize", "1"),
                                       ("upscale", "1")] + (library.token.isEmpty ? [] : [("X-Plex-Token", library.token)]))
    }

    /// Counts a play. Plex has no "playing now" without a full playback session, so that part is skipped.
    func scrobble(_ songId: String, submission: Bool, at time: Date) async throws {
        guard submission else { return }
        try await fetch(request("/:/scrobble", [("key", songId), ("identifier", "com.plexapp.plugins.library")]))
    }

    /// Plex keeps lyrics as a stream of the song (LRC or plain text).
    func lyrics(for song: Song, profile: ServerProfile?) async throws -> Lyrics? {
        let full: PlexLyricsSource = try await one("/library/metadata/\(song.id)")
        guard let key = full.lyricsKey else { return nil }
        let data = try await fetch(request(key))
        if let timed = try? JSONDecoder().decode(PlexLyrics.self, from: data) { return timed.lyrics }
        return parseLRC(String(decoding: data, as: UTF8.self))  // a plain LRC or text file
    }

    // MARK: Requests

    private func address(_ path: String, _ query: [(String, String)]) -> URL {
        var parts = URLComponents(string: base + path)!
        parts.queryItems = query.map(URLQueryItem.init)
        // A "+" in a query is read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    private func request(_ path: String, _ query: [(String, String)] = [], method: String = "GET", start: Int? = nil, size: Int? = nil) -> URLRequest {
        var request = URLRequest(url: address(path, query))
        request.httpMethod = method
        PlexTV.sign(&request)
        request.setValue(library.token, forHTTPHeaderField: "X-Plex-Token")
        if let size {
            request.setValue("\(start ?? 0)", forHTTPHeaderField: "X-Plex-Container-Start")
            request.setValue("\(size)", forHTTPHeaderField: "X-Plex-Container-Size")
        }
        return request
    }

    private func items<T: PlexItem>(_ path: String, _ query: [(String, String)] = [], start: Int? = nil, size: Int? = nil) async throws -> [T] {
        try JSONDecoder().decode(PlexPage<T>.self, from: try await fetch(request(path, query, start: start, size: size))).items
    }

    private func one<T: PlexItem>(_ path: String) async throws -> T {
        guard let item: T = try await items(path).first else { throw SubsonicError.badResponse("Plex had nothing at \(path).") }
        return item
    }

    @discardableResult
    private func fetch(_ request: URLRequest) async throws -> Data { try await PlexTV.fetch(request, session: session) }
}

/// The library Groove plays from: which server, how to reach it, and its token.
struct PlexLibrary: Codable, Hashable, Identifiable, Sendable {
    var serverName: String
    var machineId: String
    var url: URL
    var token: String
    var section: String
    var title: String
    var id: String { machineId + "/" + section }
}

/// plex.tv: linking this Apple TV to a Plex account with a code, and finding the account's servers.
enum PlexTV {
    /// This install, as Plex knows it; made once and kept.
    static let clientId: String = {
        if let id = UserDefaults.standard.string(forKey: "plex.client") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "plex.client")
        return id
    }()

    struct Pin: Decodable, Sendable {
        var id: Int
        var code: String
        var authToken: String?
    }

    /// A code to type at plex.tv/link.
    static func newPin() async throws -> Pin {
        try await decode(account("/api/v2/pins", method: "POST"))
    }

    /// The account's token once the code has been entered; nil until then.
    static func token(for pin: Pin) async throws -> String? {
        let checked: Pin = try await decode(account("/api/v2/pins/\(pin.id)"))
        return checked.authToken
    }

    static func username(token: String) async throws -> String {
        struct User: Decodable { var username: String?; var title: String? }
        let user: User = try await decode(account("/api/v2/user", token: token))
        return user.username ?? user.title ?? ""
    }

    /// Every music library on the account's servers that answers from here.
    static func libraries(token: String) async throws -> [PlexLibrary] {
        let resources: [Resource] = try await decode(account("/api/v2/resources", ["includeHttps": "1", "includeRelay": "1"], token: token))
        return await withTaskGroup(of: [PlexLibrary].self) { group in
            for server in resources where server.provides.contains("server") {
                group.addTask { await musicLibraries(on: server, fallbackToken: token) }
            }
            var found: [PlexLibrary] = []
            for await list in group { found += list }
            return found.sorted { ($0.serverName, $0.title) < ($1.serverName, $1.title) }
        }
    }

    private struct Resource: Decodable, Sendable {
        var name: String
        var clientIdentifier: String
        var provides: String
        var accessToken: String?
        var connections: [Connection]

        struct Connection: Decodable, Sendable {
            var uri: URL
            var local: Bool
            var relay: Bool
        }
    }

    private static func musicLibraries(on server: Resource, fallbackToken: String) async -> [PlexLibrary] {
        let token = server.accessToken ?? fallbackToken
        guard let url = await reachable(server.connections, token: token) else { return [] }
        struct Sections: Decodable {
            struct Section: Decodable { var key: String; var type: String; var title: String }
            var sections: [Section]
            init(from decoder: Decoder) throws {
                let root = try decoder.container(keyedBy: AnyKey.self).nestedContainer(keyedBy: AnyKey.self, forKey: "MediaContainer")
                sections = root.opt("Directory") ?? []
            }
        }
        var request = URLRequest(url: url.appending(path: "library/sections"))
        sign(&request)
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        guard let data = try? await fetch(request), let list = try? JSONDecoder().decode(Sections.self, from: data) else { return [] }
        return list.sections.filter { $0.type == "artist" }.map {
            PlexLibrary(serverName: server.name, machineId: server.clientIdentifier, url: url, token: token, section: $0.key, title: $0.title)
        }
    }

    /// The best address that answers: on this network first, then over the internet, then
    /// Plex's relay. All are tried at once.
    private static func reachable(_ connections: [Resource.Connection], token: String) async -> URL? {
        await withTaskGroup(of: (Int, URL)?.self) { group in
            for connection in connections {
                group.addTask {
                    var request = URLRequest(url: connection.uri.appending(path: "identity"), timeoutInterval: 4)
                    request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
                    guard (try? await fetch(request)) != nil else { return nil }
                    return (connection.relay ? 2 : connection.local ? 0 : 1, connection.uri)
                }
            }
            var best: (Int, URL)?
            for await answer in group { if let answer, answer.0 < best?.0 ?? .max { best = answer } }
            return best?.1
        }
    }

    /// The headers Plex wants from every app.
    static func sign(_ request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Groove", forHTTPHeaderField: "X-Plex-Product")
        request.setValue(clientId, forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue("tvOS", forHTTPHeaderField: "X-Plex-Platform")
        request.setValue("Apple TV", forHTTPHeaderField: "X-Plex-Device-Name")
    }

    private static func account(_ path: String, _ query: [String: String] = [:], method: String = "GET", token: String? = nil) -> URLRequest {
        var parts = URLComponents(string: "https://plex.tv" + path)!
        parts.queryItems = query.isEmpty ? nil : query.map(URLQueryItem.init)
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        sign(&request)
        if let token { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        return request
    }

    private static func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await fetch(request))
    }

    static func fetch(_ request: URLRequest, session: URLSession = .shared) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SubsonicError.unreachable(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw http.statusCode == 401 ? SubsonicError.wrongPassword : SubsonicError.badResponse("Plex answered \(http.statusCode).")
        }
        return data
    }
}

// MARK: Plex's answers, read into Groove's own models

/// Something read from one entry of a Plex list.
protocol PlexItem {
    init(plex c: KeyedDecodingContainer<AnyKey>) throws
}

private struct PlexEntry<T: PlexItem>: Decodable {
    let value: T
    init(from decoder: Decoder) throws { value = try T(plex: decoder.container(keyedBy: AnyKey.self)) }
}

private struct Skip: Decodable {}
private struct PlexTag: Decodable { var tag: String }

extension KeyedDecodingContainer where Key == AnyKey {
    /// The entries under `key` that read; one odd entry doesn't spoil the list.
    func plexItems<T: PlexItem>(_ key: AnyKey) -> [T] {
        guard var list = try? nestedUnkeyedContainer(forKey: key) else { return [] }
        var out: [T] = []
        while !list.isAtEnd {
            if let entry = try? list.decode(PlexEntry<T>.self) { out.append(entry.value) } else { _ = try? list.decode(Skip.self) }
        }
        return out
    }

    /// Plex's tag lists, `[{"tag": "Rock"}]`, as plain names.
    func tags(_ key: AnyKey) -> [String] {
        (opt(key) as [PlexTag]?)?.map(\.tag) ?? []
    }

    /// Loved (rated 9 or 10) reads as liked.
    var plexLoved: String? { (opt("userRating") as Double?).flatMap { $0 >= 9 ? "loved" : nil } }
}

/// `{"MediaContainer": {"Metadata": [...]}}`
private struct PlexPage<T: PlexItem>: Decodable {
    var items: [T]
    init(from decoder: Decoder) throws {
        items = try decoder.container(keyedBy: AnyKey.self).nestedContainer(keyedBy: AnyKey.self, forKey: "MediaContainer").plexItems("Metadata")
    }
}

private struct PlexRoot: Decodable {
    var version: String?
    init(from decoder: Decoder) throws {
        version = try decoder.container(keyedBy: AnyKey.self).nestedContainer(keyedBy: AnyKey.self, forKey: "MediaContainer").opt("version")
    }
}

/// Search answers in hubs, one per kind of thing.
private struct PlexHubs: Decodable {
    var result = SearchResult()
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: AnyKey.self).nestedContainer(keyedBy: AnyKey.self, forKey: "MediaContainer")
        for hub in (root.opt("Hub") as [Hub]?) ?? [] {
            result.artist += hub.artists
            result.album += hub.albums
            result.song += hub.songs
        }
    }

    struct Hub: Decodable {
        var artists: [Artist] = [], albums: [Album] = [], songs: [Song] = []
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            switch c.opt("type") as String? {
            case "artist": artists = c.plexItems("Metadata")
            case "album": albums = c.plexItems("Metadata")
            case "track": songs = c.plexItems("Metadata")
            default: break
            }
        }
    }
}

private struct PlexPlaylistEntry: PlexItem {
    var id: String
    init(plex c: KeyedDecodingContainer<AnyKey>) throws { id = try c.id("playlistItemID") }  // a number in Plex's JSON
}

// A song's file and what's in it: Media[0].Part[0], whose audio stream has the rate and depth.
private struct PlexMedia: Decodable {
    var container: String?
    var bitrate: Int?
    var audioChannels: Int?
    var Part: [PlexPart]?
}

private struct PlexPart: Decodable {
    var key: String?
    var container: String?
    var Stream: [PlexStream]?
}

private struct PlexStream: Decodable {
    /// 2 is audio, 4 is lyrics.
    var streamType: Int?
    var samplingRate: Int?
    var bitDepth: Int?
    var channels: Int?
    var key: String?
}

/// Plex's lyrics, as JSON: lines with their start (ms), each line's words in spans. A line with
/// no spans is a pause.
private struct PlexLyrics: Decodable {
    var lyrics: Lyrics?
    init(from decoder: Decoder) throws {
        struct Span: Decodable { var text: String? }
        struct Line: Decodable { var startOffset: Int?; var Span: [Span]? }
        struct Set: Decodable { var timed: Bool?; var Line: [Line]? }
        let root = try decoder.container(keyedBy: AnyKey.self).nestedContainer(keyedBy: AnyKey.self, forKey: "MediaContainer")
        guard let set = (try root.decode([Set].self, forKey: "Lyrics")).first else { return }
        let timed = set.timed ?? false
        let lines = (set.Line ?? []).map { line in
            LyricLine(startMs: timed ? line.startOffset : nil, text: (line.Span ?? []).compactMap(\.text).joined(separator: " "))
        }
        lyrics = lines.isEmpty ? nil : Lyrics(synced: timed, lines: lines)
    }
}

private struct PlexLyricsSource: PlexItem {
    var lyricsKey: String?
    init(plex c: KeyedDecodingContainer<AnyKey>) throws {
        let streams = (c.opt("Media") as [PlexMedia]?)?.first?.Part?.first?.Stream ?? []
        lyricsKey = streams.first { $0.streamType == 4 }?.key
    }
}

extension Song: PlexItem {
    init(plex c: KeyedDecodingContainer<AnyKey>) throws {
        let media = (c.opt("Media") as [PlexMedia]?)?.first
        let part = media?.Part?.first
        let audio = part?.Stream?.first { $0.streamType == 2 }
        id = try c.id("ratingKey")
        title = c.opt("title") ?? ""
        album = c.opt("parentTitle")
        albumId = c.opt("parentRatingKey")
        // originalTitle is the song's own artist when it isn't the album's.
        artist = c.opt("originalTitle") ?? c.opt("grandparentTitle")
        artistId = c.opt("grandparentRatingKey")
        displayArtist = nil
        track = c.opt("index")
        discNumber = c.opt("parentIndex")
        year = c.opt("parentYear") ?? c.opt("year")
        genre = c.tags("Genre").first
        duration = (c.opt("duration") ?? 0) / 1000
        coverArt = c.opt("parentThumb") ?? c.opt("thumb")
        suffix = part?.container ?? media?.container
        contentType = nil
        bitRate = media?.bitrate
        samplingRate = audio?.samplingRate
        bitDepth = audio?.bitDepth
        channelCount = media?.audioChannels ?? audio?.channels
        starred = c.plexLoved
        isExternal = false
        file = part?.key
    }
}

extension Album: PlexItem {
    init(plex c: KeyedDecodingContainer<AnyKey>) throws {
        id = try c.id("ratingKey")
        name = c.opt("title") ?? ""
        artist = c.opt("parentTitle") ?? ""
        artistId = c.opt("parentRatingKey")
        displayArtist = nil
        coverArt = c.opt("thumb")
        songCount = c.opt("leafCount") ?? 0
        duration = (c.opt("duration") ?? 0) / 1000
        year = c.opt("year")
        genre = c.tags("Genre").first
        starred = c.plexLoved
        isExternal = false
        playCount = c.opt("viewCount")
        // Format is Album, Single, EP...; Subformat adds Live, Compilation, Remix...
        releaseTypes = (c.tags("Format") + c.tags("Subformat")).map { $0.lowercased() }
        isCompilation = releaseTypes.contains("compilation") || artist == "Various Artists"
        song = []
    }
}

extension Artist: PlexItem {
    init(plex c: KeyedDecodingContainer<AnyKey>) throws {
        id = try c.id("ratingKey")
        name = c.opt("title") ?? ""
        coverArt = c.opt("thumb")
        // Lists don't say; 1 keeps the artist in searches until the page counts them.
        albumCount = c.opt("childCount") ?? 1
        starred = c.plexLoved
        isExternal = false
        album = []
    }
}

extension Playlist: PlexItem {
    init(plex c: KeyedDecodingContainer<AnyKey>) throws {
        id = try c.id("ratingKey")
        name = c.opt("title") ?? ""
        comment = c.opt("summary")
        owner = nil
        songCount = c.opt("leafCount") ?? 0
        duration = (c.opt("duration") ?? 0) / 1000
        coverArt = c.opt("composite") ?? c.opt("thumb")
        // Smart playlists fill themselves; songs can't be added or removed by hand.
        readonly = c.opt("smart") ?? false
        entry = []
    }
}
