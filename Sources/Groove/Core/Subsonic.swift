import CryptoKit
import Foundation

/// A signed-in Navidrome (or any Subsonic/OpenSubsonic) server. Every request is signed with a
/// fresh salt and token, so a URL from here works once and is never worth keeping.
struct SubsonicClient: MusicServer {
    let baseURL: URL
    let username: String
    private let password: String
    private let session: URLSession

    init(baseURL: URL, username: String, password: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
    }

    /// The address alone, as saved data has always been keyed.
    var key: String { baseURL.absoluteString }

    // MARK: Signing in

    /// Checks the login and reads what the server offers. A wrong password throws `.wrongPassword`.
    func profile() async throws -> ServerProfile {
        let info = try await call("ping")
        var profile = ServerProfile(version: info.version, type: info.type, serverVersion: info.serverVersion, extensions: [])
        if info.openSubsonic {
            let extensions: [OpenSubsonicExtension] = (try? await find("getOpenSubsonicExtensions", key: "openSubsonicExtensions")) ?? []
            profile.extensions = extensions.flatMap { ext in ext.versions.map { "\(ext.name):\($0)" } }
        }
        return profile
    }

    // MARK: Library

    func albumList(_ type: AlbumListType, size: Int = 30, offset: Int = 0) async throws -> [Album] {
        // By year needs its two ends; the later one first lists the newest first.
        let years = type == .byYear ? [("fromYear", "3000"), ("toYear", "0")] : []
        let list: Wrapped<Album> = try await get("getAlbumList2", [("type", type.rawValue), ("size", "\(size)"), ("offset", "\(offset)")] + years, key: "albumList2")
        return list.items
    }

    /// Albums released between two years, newest first.
    func albums(releasedFrom newest: Int, to oldest: Int, size: Int = 30) async throws -> [Album] {
        let list: Wrapped<Album> = try await get("getAlbumList2", [("type", "byYear"), ("fromYear", "\(newest)"), ("toYear", "\(oldest)"),
                                                                  ("size", "\(size)")], key: "albumList2")
        return list.items
    }

    func artists() async throws -> [Artist] {
        let index: ArtistIndex = try await get("getArtists", key: "artists")
        return index.index.flatMap(\.artist)
    }

    func song(_ id: String) async throws -> Song { try await get("getSong", [("id", id)], key: "song") }
    func artist(_ id: String) async throws -> Artist { try await get("getArtist", [("id", id)], key: "artist") }
    /// The album with its songs in play order: by disc, then track. (Navidrome can send a
    /// multi-disc album interleaved by track number.)
    func album(_ id: String) async throws -> Album {
        var album: Album = try await get("getAlbum", [("id", id)], key: "album")
        album.song = album.song.enumerated().sorted { a, b in
            let left = (a.element.discNumber ?? 1, a.element.track ?? .max, a.offset)
            let right = (b.element.discNumber ?? 1, b.element.track ?? .max, b.offset)
            return left < right
        }.map(\.element)
        return album
    }

    func search(_ query: String, artists: Int = 10, albums: Int = 20, songs: Int = 40) async throws -> SearchResult {
        try await find("search3", [("query", query), ("artistCount", "\(artists)"), ("albumCount", "\(albums)"), ("songCount", "\(songs)")],
                      key: "searchResult3") ?? SearchResult()
    }

    /// Every song, a page at a time: an empty search3 query lists the whole library (OpenSubsonic; Navidrome does).
    func songs(offset: Int, count: Int) async throws -> [Song] {
        let found: SearchResult? = try await find("search3", [("query", ""), ("artistCount", "0"), ("albumCount", "0"),
                                                              ("songCount", "\(count)"), ("songOffset", "\(offset)")], key: "searchResult3")
        return found?.song ?? []
    }

    /// Songs like this one (the server asks Last.fm or its own data; empty when it has none).
    func similarSongs(_ songId: String, count: Int = 50) async throws -> [Song] {
        let list: Wrapped<Song> = try await get("getSimilarSongs2", [("id", songId), ("count", "\(count)")], key: "similarSongs2", items: "song")
        return list.items
    }

    /// A random mix from the whole library.
    func randomSongs(count: Int = 100) async throws -> [Song] {
        let list: Wrapped<Song> = try await get("getRandomSongs", [("size", "\(count)")], key: "randomSongs", items: "song")
        return list.items
    }

    func starred() async throws -> SearchResult { try await find("getStarred2", key: "starred2") ?? SearchResult() }

    func star(songId: String) async throws { try await call("star", [("id", songId)]) }
    func unstar(songId: String) async throws { try await call("unstar", [("id", songId)]) }
    func star(albumId: String) async throws { try await call("star", [("albumId", albumId)]) }
    func unstar(albumId: String) async throws { try await call("unstar", [("albumId", albumId)]) }

    // MARK: Playlists

    func playlists() async throws -> [Playlist] {
        let list: Wrapped<Playlist> = try await get("getPlaylists", key: "playlists", items: "playlist")
        return list.items
    }

    func playlist(_ id: String) async throws -> Playlist { try await get("getPlaylist", [("id", id)], key: "playlist") }

    func createPlaylist(name: String, songIds: [String]) async throws {
        try await call("createPlaylist", [("name", name)] + songIds.map { ("songId", $0) })
    }

    /// Adds songs to the end and removes songs by their position before this change.
    func updatePlaylist(_ id: String, songIdsToAdd: [String] = [], songIndexesToRemove: [Int] = []) async throws {
        try await call("updatePlaylist", [("playlistId", id)] + songIdsToAdd.map { ("songIdToAdd", $0) }
            + songIndexesToRemove.map { ("songIndexToRemove", "\($0)") })
    }

    func deletePlaylist(_ id: String) async throws { try await call("deletePlaylist", [("id", id)]) }

    // MARK: Playing

    /// The song's audio: the file exactly as stored when the Apple TV decodes its codec; else the
    /// server decodes it and sends lossless FLAC (needs a "flac" transcoding in Navidrome), so the
    /// samples arrive unchanged rather than re-encoded to a lossy format.
    func streamURL(for song: Song) -> URL {
        url("stream", [("id", song.id), ("format", appleDecodes(song) ? "raw" : "flac")])
    }

    func coverURL(_ coverId: String, size: Int) -> URL { url("getCoverArt", [("id", coverId), ("size", "\(size)")]) }

    /// `submission: false` says what is playing now; `true` counts a play.
    func scrobble(_ songId: String, submission: Bool, at time: Date) async throws {
        try await call("scrobble", [("id", songId), ("submission", submission ? "true" : "false"),
                                    ("time", "\(Int64(time.timeIntervalSince1970 * 1000))")])
    }

    // MARK: Lyrics

    /// The server's lyrics for a song: OpenSubsonic's structured (timed) lyrics when it offers
    /// them, else the older by-name call (plain text, sometimes LRC). Nil when it has none.
    func lyrics(for song: Song, profile: ServerProfile?) async throws -> Lyrics? {
        if profile?.has("songLyrics") == true {
            let list: StructuredLyricsList = try await find("getLyricsBySongId", [("id", song.id)], key: "lyricsList") ?? StructuredLyricsList()
            let best = list.structuredLyrics.first(where: \.synced) ?? list.structuredLyrics.first
            return best.flatMap { $0.lyrics }
        }
        let plain: PlainLyrics? = try await find("getLyrics", [("artist", song.artist ?? ""), ("title", song.title)], key: "lyrics")
        return plain?.value.flatMap { parseLRC($0) }
    }

    // MARK: Requests

    /// A signed address for `endpoint`.
    func url(_ endpoint: String, _ params: [(String, String)] = []) -> URL {
        let salt = String((0..<12).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        var parts = URLComponents(url: baseURL.appending(path: "rest/\(endpoint)"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [("u", username), ("t", subsonicToken(password: password, salt: salt)), ("s", salt),
                            ("v", "1.16.1"), ("c", "Groove"), ("f", "json")].map(URLQueryItem.init)
            + params.map(URLQueryItem.init)
        return parts.url!
    }

    /// Calls `endpoint` and decodes the value under `key` (nil when the answer has none).
    private func find<T: Decodable>(_ endpoint: String, _ params: [(String, String)] = [], key: String) async throws -> T? {
        let data = try await fetch(endpoint, params)
        let decoder = JSONDecoder()
        decoder.userInfo[.payloadKey] = key
        return try decoder.decode(Envelope<T>.self, from: data).payload
    }

    private func get<T: Decodable>(_ endpoint: String, _ params: [(String, String)] = [], key: String) async throws -> T {
        guard let value: T = try await find(endpoint, params, key: key) else {
            throw SubsonicError.badResponse("The server's answer to \(endpoint) was missing \(key).")
        }
        return value
    }

    /// A list nested one level down (getPlaylists: playlists.playlist).
    private func get<T: LibraryItem>(_ endpoint: String, _ params: [(String, String)] = [], key: String, items: String) async throws -> Wrapped<T> {
        let data = try await fetch(endpoint, params)
        let decoder = JSONDecoder()
        decoder.userInfo[.payloadKey] = key
        decoder.userInfo[.itemsKey] = items
        return try decoder.decode(Envelope<Wrapped<T>>.self, from: data).payload ?? Wrapped(items: [])
    }

    /// Calls `endpoint` for its effect, checking the answer; returns what the server says about itself.
    @discardableResult
    private func call(_ endpoint: String, _ params: [(String, String)] = []) async throws -> ServerInfo {
        try JSONDecoder().decode(Envelope<Empty>.self, from: try await fetch(endpoint, params)).info
    }

    private func fetch(_ endpoint: String, _ params: [(String, String)]) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(from: url(endpoint, params))
        } catch {
            throw SubsonicError.unreachable(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw http.statusCode == 401 ? SubsonicError.wrongPassword : SubsonicError.badResponse("The server answered \(http.statusCode).")
        }
        return data
    }
}

enum SubsonicError: LocalizedError, Equatable {
    case wrongPassword
    case server(String)
    case badResponse(String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .wrongPassword: "Wrong username or password."
        case .server(let message), .badResponse(let message): message
        case .unreachable(let message): "Couldn't reach the server. \(message)"
        }
    }
}

/// Subsonic's token: MD5 of the password followed by the salt, as lowercase hex.
func subsonicToken(password: String, salt: String) -> String {
    Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
}

// MARK: Answer shapes

private extension CodingUserInfoKey {
    static let payloadKey = CodingUserInfoKey(rawValue: "groove.payload")!
    static let itemsKey = CodingUserInfoKey(rawValue: "groove.items")!
}

struct ServerInfo: Sendable {
    var version = ""
    var type: String?
    var serverVersion: String?
    var openSubsonic = false
}

/// `{"subsonic-response": {"status": "ok", ..., "<key>": payload}}`, or a failure with a code.
private struct Envelope<T: Decodable>: Decodable {
    let info: ServerInfo
    let payload: T?

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: AnyKey.self)
        let body = try root.nestedContainer(keyedBy: AnyKey.self, forKey: "subsonic-response")
        if body.opt("status") != "ok" {
            let failure = try? body.nestedContainer(keyedBy: AnyKey.self, forKey: "error")
            let code: Int = failure?.opt("code") ?? 0
            let message: String = failure?.opt("message") ?? "The server refused the request."
            // 40: wrong username or password; 41: token sign-in not allowed for this user.
            throw code == 40 || code == 41 ? SubsonicError.wrongPassword : SubsonicError.server(message)
        }
        info = ServerInfo(version: body.opt("version") ?? "", type: body.opt("type"),
                          serverVersion: body.opt("serverVersion"), openSubsonic: body.opt("openSubsonic") ?? false)
        let key = decoder.userInfo[.payloadKey] as? String
        payload = key.flatMap { body.opt(AnyKey($0)) }
    }
}

private struct Empty: Decodable {}

/// A list under its own key (getAlbumList2: albumList2.album).
private struct Wrapped<T: LibraryItem>: Decodable {
    var items: [T]
    init(items: [T]) { self.items = items }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let key = decoder.userInfo[.itemsKey] as? String ?? (T.self == Album.self ? "album" : "entry")
        items = c.library(AnyKey(key))
    }
}

private struct ArtistIndex: Decodable {
    struct Letter: Decodable { var artist: [Artist] = [] }
    var index: [Letter] = []
}

private struct OpenSubsonicExtension: Decodable {
    var name: String
    var versions: [Int]
}

private struct PlainLyrics: Decodable { var value: String? }

private struct StructuredLyricsList: Decodable {
    var structuredLyrics: [Structured] = []
    init() {}

    struct Structured: Decodable {
        var synced = false
        var offset: Int?
        var line: [Line] = []

        struct Line: Decodable {
            var start: Int?
            var value: String
        }

        var lyrics: Lyrics? {
            let shift = offset ?? 0
            let lines = line.map { LyricLine(startMs: synced ? $0.start.map { max(0, $0 - shift) } : nil, text: $0.value) }
            return lines.isEmpty ? nil : Lyrics(synced: synced, lines: lines)
        }
    }
}

/// Whether the Apple TV's own decoder (AVAudioFile) reads this song's file: FLAC, ALAC, AAC, MP3,
/// WAV, AIFF, CAF (Opus in CAF too) and Dolby AC-3/E-AC-3. Not Ogg (Vorbis, Opus), WavPack, APE,
/// DSD or WMA: those are decoded on the server.
func appleDecodes(_ song: Song) -> Bool {
    let suffix = (song.suffix ?? "").lowercased()
    if suffix.isEmpty { return !(song.contentType ?? "").lowercased().contains("ogg") }
    return ["flac", "alac", "m4a", "m4b", "mp4", "aac", "mp3", "mp2", "wav", "wave", "aif", "aiff", "aifc",
            "caf", "ac3", "eac3", "ec3"].contains(suffix)
}
