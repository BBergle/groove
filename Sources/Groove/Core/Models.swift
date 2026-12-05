import Foundation

// What Navidrome (Subsonic API, OpenSubsonic extensions) returns, decoded leniently: a missing or
// mistyped field becomes nil or empty instead of failing the whole answer.

struct Song: Decodable, Hashable, Identifiable, Sendable {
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

    var isStarred: Bool { starred != nil }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: "id")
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
    }
}

struct Album: Decodable, Hashable, Identifiable, Sendable {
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
    /// Filled by getAlbum only.
    var song: [Song]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: "id")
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
        song = c.opt("song") ?? []
    }
}

struct Artist: Decodable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var coverArt: String?
    var albumCount: Int
    var starred: String?
    /// Filled by getArtist only.
    var album: [Album]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: "id")
        name = c.opt("name") ?? ""
        coverArt = c.opt("coverArt")
        albumCount = c.opt("albumCount") ?? 0
        starred = c.opt("starred")
        album = c.opt("album") ?? []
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

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: "id")
        name = c.opt("name") ?? ""
        comment = c.opt("comment")
        owner = c.opt("owner")
        songCount = c.opt("songCount") ?? 0
        duration = c.opt("duration") ?? 0
        coverArt = c.opt("coverArt")
        readonly = c.opt("readonly") ?? false
        entry = c.opt("entry") ?? []
    }
}

/// search3 and getStarred2 both answer with artists, albums and songs.
struct SearchResult: Decodable, Sendable {
    var artist: [Artist] = []
    var album: [Album] = []
    var song: [Song] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        artist = c.opt("artist") ?? []
        album = c.opt("album") ?? []
        song = c.opt("song") ?? []
    }
}

enum AlbumListType: String, Sendable {
    case newest, recent, frequent, random, starred
    case alphabetical = "alphabeticalByName"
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
    /// strings (some servers do) are read too.
    func opt<T: Decodable>(_ key: AnyKey) -> T? {
        if let value = try? decodeIfPresent(T.self, forKey: key) { return value }
        if T.self == Int.self, let text = try? decodeIfPresent(String.self, forKey: key) { return Int(text) as? T }
        return nil
    }
}
