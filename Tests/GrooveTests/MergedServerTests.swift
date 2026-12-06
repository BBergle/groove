import XCTest
@testable import Groove

/// A server that only answers search and the song list, with fixed songs, and streams from fixed files.
struct FakeServer: MusicServer {
    let key: String
    var found: [Song] = []
    /// The most songs it sends in one page, whatever is asked for.
    var pageLimit = Int.max
    /// What each song id streams from.
    var streams: [String: URL] = [:]
    func search(_ query: String, artists: Int, albums: Int, songs: Int) async throws -> SearchResult {
        var result = SearchResult(); result.song = found; return result
    }
    func profile() async throws -> ServerProfile { fatalError() }
    func albumList(_ type: AlbumListType, size: Int, offset: Int) async throws -> [Album] { [] }
    func albums(releasedFrom newest: Int, to oldest: Int, size: Int) async throws -> [Album] { [] }
    func artists() async throws -> [Artist] { [] }
    func song(_ id: String) async throws -> Song { fatalError() }
    func artist(_ id: String) async throws -> Artist { fatalError() }
    func album(_ id: String) async throws -> Album { fatalError() }
    func songs(offset: Int, count: Int) async throws -> [Song] { Array(found.dropFirst(offset).prefix(min(count, pageLimit))) }
    func similarSongs(_ songId: String, count: Int) async throws -> [Song] { [] }
    func randomSongs(count: Int) async throws -> [Song] { [] }
    func starred() async throws -> SearchResult { SearchResult() }
    func star(songId: String) async throws {}
    func unstar(songId: String) async throws {}
    func star(albumId: String) async throws {}
    func unstar(albumId: String) async throws {}
    func playlists() async throws -> [Playlist] { [] }
    func playlist(_ id: String) async throws -> Playlist { fatalError() }
    func createPlaylist(name: String, songIds: [String]) async throws {}
    func updatePlaylist(_ id: String, songIdsToAdd: [String], songIndexesToRemove: [Int]) async throws {}
    func deletePlaylist(_ id: String) async throws {}
    func streamURL(for song: Song) -> URL { streams[song.id] ?? URL(fileURLWithPath: "/nowhere/\(song.id)") }
    func coverURL(_ coverId: String, size: Int) -> URL { URL(fileURLWithPath: "/") }
    func scrobble(_ songId: String, submission: Bool, at time: Date) async throws {}
    func lyrics(for song: Song, profile: ServerProfile?) async throws -> Lyrics? { nil }
}

final class MergedServerTests: XCTestCase {
    private func song(_ id: String, _ title: String, _ suffix: String, _ bitRate: Int, starred: Bool = false, track: Int? = nil) throws -> Song {
        try JSONDecoder().decode(Song.self, from: Data(#"{"id":"\#(id)","title":"\#(title)","album":"Yes Album","suffix":"\#(suffix)","bitRate":\#(bitRate)\#(starred ? #","starred":"x""# : "")\#(track.map { #","track":\#($0)"# } ?? "")}"#.utf8))
    }

    private func found(_ a: [Song], _ b: [Song] = []) async throws -> [String] {
        let members = [MergedServer.Member(tag: "", name: "A", client: FakeServer(key: "a", found: a), hidden: false),
                       MergedServer.Member(tag: "b", name: "B", client: FakeServer(key: "b", found: b), hidden: b.isEmpty)]
        return try await MergedServer(members: members, preferred: nil).search("x", artists: 0, albums: 0, songs: 10).song.map(\.id)
    }

    /// The Songs list: every page of every server, a song on both as one row, by title.
    func testAllSongsAreJoinedAndSortedByTitle() async throws {
        let a = [try song("1", "Zebra", "flac", 900), try song("2", "apple", "mp3", 320), try song("3", "Éclair", "flac", 900)]
        let b = [try song("9", "Mango", "flac", 900), try song("8", "Apple", "flac", 900)]
        let members = [MergedServer.Member(tag: "", name: "A", client: FakeServer(key: "a", found: a, pageLimit: 2), hidden: false),
                       MergedServer.Member(tag: "b", name: "B", client: FakeServer(key: "b", found: b, pageLimit: 1), hidden: false)]
        let songs = try await MergedServer(members: members, preferred: nil).allSongs()
        XCTAssertEqual(songs.map(\.id), ["b~8|2", "3", "b~9", "1"])  // Apple (the FLAC copy plays), Éclair, Mango, Zebra
    }

    /// Two skits of one name on one disc are two songs: only copies on different servers join.
    func testOneServersSameNamedSongsStayApart() async throws {
        let ids = try await found([try song("1", "Interlude", "flac", 900, track: 3), try song("2", "Interlude", "flac", 900, track: 7)])
        XCTAssertEqual(ids, ["1", "2"])
    }

    /// Each joins its own copy on the other server: the one with the same track number, whatever the order.
    func testSameNamedSongsJoinTheirOwnCopies() async throws {
        let ids = try await found([try song("1", "Interlude", "flac", 900, track: 3), try song("2", "Interlude", "flac", 900, track: 7)],
                                  [try song("9", "Interlude", "flac", 900, track: 7), try song("8", "Interlude", "flac", 900, track: 3)])
        XCTAssertEqual(ids, ["1|b~8", "2|b~9"])
    }

    /// The copy that is alike gets the place, even when another of that name comes first.
    func testALaterCopyThatMatchesIsNotCrowdedOut() async throws {
        let ids = try await found([try song("1", "Interlude", "flac", 900, track: 7)],
                                  [try song("8", "Interlude", "flac", 900, track: 3), try song("9", "Interlude", "flac", 900, track: 7)])
        XCTAssertEqual(ids, ["1|b~9", "b~8"])
    }

    /// Names with no letters or digits ("?", "…") still tell songs apart.
    func testNamesOfOnlySymbolsDontAllMatch() async throws {
        let ids = try await found([try song("1", "?", "flac", 900)], [try song("9", "…", "flac", 900)])
        XCTAssertEqual(ids, ["1", "b~9"])
    }

    private func merged(prefer: String?) throws -> MergedServer {
        let a = FakeServer(key: "a", found: [try song("1", "Yours Is No Disgrace", "mp3", 320), try song("2", "Clap", "flac", 900)])
        let b = FakeServer(key: "b", found: [try song("9", "Yours Is No Disgrace", "flac", 1000, starred: true), try song("8", "Starship Trooper", "flac", 900)])
        return MergedServer(members: [.init(tag: "", name: "A", client: a, hidden: false), .init(tag: "b", name: "B", client: b, hidden: false)],
                            preferred: prefer)
    }

    func testSameSongPlaysFromTheBestCopyAndKeepsBoth() async throws {
        let songs = try await merged(prefer: nil).search("x", artists: 0, albums: 0, songs: 10).song
        XCTAssertEqual(songs.map(\.id), ["b~9|1", "2", "b~8"])  // lossless beats MP3; first server's ids stay bare
        XCTAssertTrue(songs[0].isStarred)
    }

    func testAPreferredServerWins() async throws {
        let songs = try await merged(prefer: "a").search("x", artists: 0, albums: 0, songs: 10).song
        XCTAssertEqual(songs[0].id, "1|b~9")
    }

    func testSameQualityPrefersTheHomeNetwork() throws {
        let remote = try song("1", "Clap", "flac", 1000), near = try song("2", "Clap", "flac", 990), mp3 = try song("3", "Clap", "mp3", 320)
        XCTAssertTrue(MergedServer.better(near, local: true, than: remote, local: false))   // same within 5%: local wins
        XCTAssertFalse(MergedServer.better(remote, local: false, than: near, local: true))
        XCTAssertFalse(MergedServer.better(mp3, local: true, than: remote, local: false))   // quality first
        let unknown = try JSONDecoder().decode(Song.self, from: Data(#"{"id":"4","title":"Clap","suffix":"flac"}"#.utf8))
        XCTAssertTrue(MergedServer.better(unknown, local: true, than: remote, local: false))  // no bit rate (Plex in an album): same quality
        XCTAssertTrue(MergedServer.isLocal(URL(string: "https://192-168-1-10.abc123.plex.direct:32400")))
        XCTAssertTrue(MergedServer.isLocal(URL(string: "http://192.168.1.10:4533")))
        XCTAssertFalse(MergedServer.isLocal(URL(string: "https://73-12-4-9.abc123.plex.direct:32400")))
    }

    /// A playlist lives on one server. A song that server doesn't have can't join it, and saying
    /// nothing would look as if it had.
    func testAddingASongItsServerLacksSaysSo() async throws {
        let both = try merged(prefer: nil)
        do {
            try await both.updatePlaylist("b~playlist", songIdsToAdd: ["2"], songIndexesToRemove: [])  // song 2 is only on A
            XCTFail("nothing was added, and nothing was said")
        } catch {}
        try await both.updatePlaylist("b~playlist", songIdsToAdd: ["b~9|1"], songIndexesToRemove: [])  // B has a copy
    }

    func testHidingAnArtistHidesEveryCopy() {
        XCTAssertFalse(MyLibrary.includes("b~5", hidden: ["7", "b~5"]))
        XCTAssertFalse(MyLibrary.includes("7|b~5", hidden: ["b~5"]))
        XCTAssertTrue(MyLibrary.includes("7|b~5", hidden: ["8"]))
    }
}
