import Foundation

// What Navidrome (Subsonic API, OpenSubsonic extensions) returns, decoded leniently: a missing or
// mistyped field becomes nil or empty instead of failing the whole answer.

struct Song: LibraryItem, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var album: String?
    var albumId: String?
    var artist: String?
    var artistId: String?
    var displayArtist: String?
    var track: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    /// Seconds.
    var duration: Int
    var coverArt: String?
    /// File extension on the server: flac, mp3, m4a...
    var suffix: String?
    var contentType: String?
    var bitRate: Int?
    var samplingRate: Int?
    var bitDepth: Int?
    var channelCount: Int?
    var starred: String?
    var isExternal: Bool
    /// Plex: the file's path on the server (Plex streams a file, not a song id).
    var file: String?

    var isStarred: Bool { starred != nil }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.id("id")
        title = c.opt("title") ?? ""
        album = c.opt("album")
        albumId = c.opt("albumId")
        artist = c.opt("artist")
        artistId = c.opt("artistId")
        displayArtist = c.opt("displayArtist")
        track = c.opt("track")
        discNumber = c.opt("discNumber")
        year = c.opt("year")
        genre = c.opt("genre")
        duration = c.opt("duration") ?? 0
        coverArt = c.opt("coverArt")
        suffix = c.opt("suffix")
        contentType = c.opt("contentType")
        bitRate = c.opt("bitRate")
        samplingRate = c.opt("samplingRate")
        bitDepth = c.opt("bitDepth")
        channelCount = c.opt("channelCount")
        starred = c.opt("starred")
        isExternal = c.opt("isExternal") ?? false
        file = c.opt("file")
    }
}

/// Saved with the weekly mixes; the keys are the property names, which `init(from:)` reads back.
extension Song: Encodable {}

struct Album: LibraryItem, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var artist: String
    var artistId: String?
    var displayArtist: String?
    var coverArt: String?
    var songCount: Int
    var duration: Int
    var year: Int?
    var genre: String?
    var starred: String?
    var isExternal: Bool
    /// How often the album has been played; nil when the server doesn't say.
    var playCount: Int?
    /// OpenSubsonic: album, single, ep, compilation... (lower case); empty when the server doesn't say.
    var releaseTypes: [String]
    var isCompilation: Bool
    /// Filled by getAlbum only.
    var song: [Song]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.id("id")
        name = c.opt("name") ?? c.opt("title") ?? ""
        artist = c.opt("artist") ?? ""
        artistId = c.opt("artistId")
        displayArtist = c.opt("displayArtist")
        coverArt = c.opt("coverArt")
        songCount = c.opt("songCount") ?? 0
        duration = c.opt("duration") ?? 0
        year = c.opt("year")
        genre = c.opt("genre")
        starred = c.opt("starred")
        isExternal = c.opt("isExternal") ?? false
        playCount = c.opt("playCount")
        releaseTypes = (c.opt("releaseTypes") as [String]? ?? []).map { $0.lowercased() }
        isCompilation = c.opt("isCompilation") ?? false
        song = c.library("song")
        if !song.isEmpty {  // Octo counts the outside songs it added; count what is left
            songCount = song.count
            duration = song.reduce(0) { $0 + $1.duration }
        }
    }
}

struct Artist: LibraryItem, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var coverArt: String?
    var albumCount: Int
    var starred: String?
    var isExternal: Bool
    /// Filled by getArtist only.
    var album: [Album]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.id("id")
        name = c.opt("name") ?? ""
        coverArt = c.opt("coverArt")
        albumCount = c.opt("albumCount") ?? 0
        starred = c.opt("starred")
        isExternal = c.opt("isExternal") ?? false
        album = c.library("album")
    }
}

struct Playlist: Decodable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var comment: String?
    var owner: String?
    var songCount: Int
    var duration: Int
    var coverArt: String?
    var readonly: Bool
    /// Filled by getPlaylist only.
    var entry: [Song]
    /// Which server it's on, when there are several.
    var server: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.id("id")
        name = c.opt("name") ?? ""
        comment = c.opt("comment")
        owner = c.opt("owner")
        songCount = c.opt("songCount") ?? 0
        duration = c.opt("duration") ?? 0
        coverArt = c.opt("coverArt")
        readonly = c.opt("readonly") ?? false
        entry = c.library("entry")
    }
}

extension Playlist: LibraryItem { var isExternal: Bool { false } }

/// search3 and getStarred2 both answer with artists, albums and songs.
struct SearchResult: Decodable, Sendable {
    var artist: [Artist] = []
    var album: [Album] = []
    var song: [Song] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        artist = c.library("artist")
        album = c.library("album")
        song = c.library("song")
    }
}

extension SearchResult {
    /// Artists worth showing for a search: only those with albums (servers also list every
    /// "X & Y" credit as an artist with none, and their pages are empty), the exact name first,
    /// then names that start with the words, then the biggest catalogs.
    static func rankedArtists(_ artists: [Artist], for query: String) -> [Artist] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        func rank(_ a: Artist) -> Int { a.name.lowercased() == q ? 0 : a.name.lowercased().hasPrefix(q) ? 1 : 2 }
        return artists.filter { $0.albumCount > 0 }.enumerated()
            .sorted { (rank($0.element), -$0.element.albumCount, $0.offset) < (rank($1.element), -$1.element.albumCount, $1.offset) }
            .map(\.element)
    }
}

enum AlbumListType: String, Sendable {
    case newest, recent, frequent, random, starred
    case alphabetical = "alphabeticalByName"
    case byArtist = "alphabeticalByArtist"
    /// Newest release first.
    case byYear
}

/// What the server said about itself when signing in.
struct ServerProfile: Sendable, Equatable {
    var version: String
    var type: String?
    var serverVersion: String?
    /// OpenSubsonic extensions as "name:version".
    var extensions: [String]

    func has(_ name: String) -> Bool { extensions.contains { $0.hasPrefix(name + ":") } }
    /// An Octo server lists its own extensions (octoStations, octoLyrics...).
    var isOcto: Bool { extensions.contains { $0.hasPrefix("octo") } }
}

/// Something an Octo server may add from outside the library (`isExternal`: a song streamed
/// from YouTube, an album from a catalog). Groove shows the library only, so lists drop them.
protocol LibraryItem: Decodable {
    var isExternal: Bool { get }
}

// MARK: Lenient decoding

struct AnyKey: CodingKey, ExpressibleByStringLiteral {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringLiteral value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where Key == AnyKey {
    /// The value at `key`, or nil when it is missing or has another type. Numbers sent as
    /// strings (some servers do) are read too, and ids sent as numbers (Plex) as strings.
    func opt<T: Decodable>(_ key: AnyKey) -> T? {
        if let value = try? decodeIfPresent(T.self, forKey: key) { return value }
        if T.self == Int.self, let text = try? decodeIfPresent(String.self, forKey: key) { return Int(text) as? T }
        if T.self == String.self, let number = try? decodeIfPresent(Int.self, forKey: key) { return String(number) as? T }
        return nil
    }

    /// An id, which has to be there. Some servers send it as a number.
    func id(_ key: AnyKey) throws -> String {
        guard let id: String = opt(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "No \(key.stringValue)."))
        }
        return id
    }

    /// The list at `key` without Octo's outside items.
    func library<T: LibraryItem>(_ key: AnyKey) -> [T] {
        ((opt(key) as [T]?) ?? []).filter { !$0.isExternal }
    }
}
