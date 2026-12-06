import SwiftUI
import XCTest
@testable import Groove

final class CoreTests: XCTestCase {
    /// The Subsonic API docs' own example: password "sesame", salt "c19b2d".
    func testTokenMatchesSubsonicExample() {
        XCTAssertEqual(subsonicToken(password: "sesame", salt: "c19b2d"), "26719a1196d2a940705a59634eb18eab")
    }

    func testLRCReadsStampsOffsetAndRepeats() throws {
        let lyrics = try XCTUnwrap(parseLRC("""
            [ar:Someone]
            [offset:+500]
            [00:01.00]First
            [00:03.50][00:10.25]Chorus
            [01:00.123]Last
            """))
        XCTAssertTrue(lyrics.synced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["First", "Chorus", "Chorus", "Last"])
        XCTAssertEqual(lyrics.lines.map(\.startMs), [500, 3000, 9750, 59623])
        XCTAssertEqual(lyrics.lineIndex(at: 0), nil)
        XCTAssertEqual(lyrics.lineIndex(at: 3000), 1)
        XCTAssertEqual(lyrics.lineIndex(at: 9800), 2)
    }

    func testShortPausesAreDroppedLongOnesKept() throws {
        let lyrics = try XCTUnwrap(parseLRC("[00:01.00]One\n[00:02.00]\n[00:03.00]Two\n[00:04.00]\n[00:20.00]Three"))
        XCTAssertEqual(lyrics.trimmingShortPauses().lines.map(\.text), ["One", "Two", "", "Three"])
    }

    func testQualityBadges() throws {
        func song(_ json: String) throws -> Song { try JSONDecoder().decode(Song.self, from: Data(json.utf8)) }
        let hires = try song(#"{"id":"1","suffix":"flac","samplingRate":96000,"bitDepth":24,"channelCount":6}"#)
        let cd = try song(#"{"id":"2","suffix":"flac","samplingRate":44100,"bitDepth":16,"channelCount":2}"#)
        let mp3 = try song(#"{"id":"3","suffix":"mp3","samplingRate":44100}"#)
        XCTAssertEqual(qualityBadges([hires]), ["Hi-Res Lossless", "5.1 Surround"])
        XCTAssertEqual(qualityBadges([cd]), ["Lossless"])
        XCTAssertEqual(qualityBadges([cd, mp3]), [])
    }

    func testLRCWithoutStampsIsPlain() throws {
        let lyrics = try XCTUnwrap(parseLRC("Line one\nLine two"))
        XCTAssertFalse(lyrics.synced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Line one", "Line two"])
        XCTAssertNil(parseLRC("  \n "))
    }

    /// Some Subsonic servers number their ids rather than quoting them.
    func testIdsSentAsNumbersAreRead() throws {
        let album = try JSONDecoder().decode(Album.self, from: Data(#"{"id":12,"name":"A","song":[{"id":345,"title":"S","albumId":12}]}"#.utf8))
        XCTAssertEqual(album.id, "12")
        XCTAssertEqual(album.song.first?.id, "345")
        XCTAssertEqual(album.song.first?.albumId, "12")
        XCTAssertThrowsError(try JSONDecoder().decode(Album.self, from: Data(#"{"name":"no id"}"#.utf8)))
    }

    func testOctoOutsideItemsAreDropped() throws {
        let json = #"{"id":"a","name":"The Yes Album","songCount":3,"duration":600,"song":[{"id":"1","duration":300},{"id":"x","duration":196,"isExternal":true},{"id":"2","duration":300,"isExternal":false}]}"#
        let album = try JSONDecoder().decode(Album.self, from: Data(json.utf8))
        XCTAssertEqual(album.song.map(\.id), ["1", "2"])
        XCTAssertEqual(album.songCount, 2)
        XCTAssertEqual(album.duration, 600)
        let found = try JSONDecoder().decode(SearchResult.self, from: Data(#"{"album":[{"id":"o","isExternal":true},{"id":"l"}]}"#.utf8))
        XCTAssertEqual(found.album.map(\.id), ["l"])
    }

    /// A red title on black should give red, not the dark brown an average would.
    @MainActor func testPaletteKeepsTheCoversVividColor() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 40, width: 64, height: 12))
        let colors = try XCTUnwrap(CoverPalette.pick(try XCTUnwrap(context.makeImage())))
        XCTAssertEqual(colors.count, CoverPalette.count)
        let first = colors[0].resolve(in: EnvironmentValues())
        XCTAssertGreaterThan(first.red, 0.6)
        XCTAssertLessThan(first.green, 0.25)
    }

    /// Your library is the whole server minus hidden artists; a liked album stays in either way.
    func testHiddenArtistsLeaveUnlessLiked() throws {
        func album(_ json: String) throws -> Album { try JSONDecoder().decode(Album.self, from: Data(json.utf8)) }
        let hidden: Set<String> = ["a1"]
        XCTAssertFalse(MyLibrary.includes(try album(#"{"id":"x","artistId":"a1"}"#), hidden: hidden))
        XCTAssertTrue(MyLibrary.includes(try album(#"{"id":"x","artistId":"a1","starred":"2026-12-05T00:00:00Z"}"#), hidden: hidden))
        XCTAssertTrue(MyLibrary.includes(try album(#"{"id":"x","artistId":"a2"}"#), hidden: hidden))
        XCTAssertTrue(MyLibrary.includes(nil, hidden: hidden))
    }

    /// Search puts the artist you named first and drops credits with no albums.
    func testSearchRanksExactArtistFirst() throws {
        func artist(_ name: String, _ albums: Int) throws -> Artist {
            try JSONDecoder().decode(Artist.self, from: Data(#"{"id":"\#(name)","name":"\#(name)","albumCount":\#(albums)}"#.utf8))
        }
        let found = try [artist("HOODMAFIA & Roland Jones", 0), artist("Roland Jones & Mari", 0), artist("Roland Jones Tribute", 2),
                         artist("VaVa", 1), artist("Roland Jones", 41)]
        XCTAssertEqual(SearchResult.rankedArtists(found, for: "roland jones ").map(\.name), ["Roland Jones", "Roland Jones Tribute", "VaVa"])
    }

    /// Weekly mixes turn over on Monday: Sunday and Monday are different weeks, Monday to Sunday the same.
    func testMixWeekStartsMonday() throws {
        func day(_ d: Int) -> Date { DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: d, hour: 12).date! }
        XCTAssertNotEqual(WeeklyMixes.weekKey(day(6)), WeeklyMixes.weekKey(day(7)))  // Sun 6, Mon 7 Dec
        XCTAssertEqual(WeeklyMixes.weekKey(day(7)), WeeklyMixes.weekKey(day(13)))
    }
}

final class BackgroundTests: XCTestCase {
    /// Every patch of the mesh stays a proper (convex, same-way-round) shape for two hours of
    /// drift: a folded patch is the sharp, unblurred flash.
    func testTheMeshNeverFolds() {
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var worst = Float.greatestFiniteMagnitude
        for step in 0..<72_000 {
            let p = Background.points(at: Double(step) / 10)
            for r in 0..<2 {
                for c in 0..<2 {
                    let q = [p[r * 3 + c], p[r * 3 + c + 1], p[(r + 1) * 3 + c + 1], p[(r + 1) * 3 + c]]
                    for i in 0..<4 { worst = min(worst, cross(q[i], q[(i + 1) % 4], q[(i + 2) % 4])) }
                }
            }
        }
        XCTAssertGreaterThan(worst, 0.02)
    }

    /// Settings → Library: Songs by artist go artist, album, then as the album plays.
    func testSongsSortByArtistThenAlbumThenTrack() throws {
        func song(_ id: String, _ artist: String, _ album: String, _ track: Int) throws -> Song {
            try JSONDecoder().decode(Song.self, from: Data(#"{"id":"\#(id)","title":"T\#(id)","artist":"\#(artist)","album":"\#(album)","track":\#(track)}"#.utf8))
        }
        let songs = [try song("1", "Zed", "A", 1), try song("2", "Abba", "B", 2), try song("3", "Abba", "B", 1), try song("4", "Abba", "A", 9)]
        XCTAssertEqual(SongOrder.artist.sorted(songs).map(\.id), ["4", "3", "2", "1"])
        XCTAssertEqual(SongOrder.album.sorted(songs).map(\.id), ["1", "4", "3", "2"])
        XCTAssertEqual(HomeRow.off("Pinned,Most Played,gone"), [.pinned, .frequent])
    }

    /// Plain lyrics are read a few lines at a time: a new piece at each blank line and after four lines.
    func testPlainLyricsAreCutIntoPieces() {
        let pieces = PlainLyricsView.pieces(["a", "b", "", "", "c", "d", "e", "f", "g", " "])
        XCTAssertEqual(pieces, [.init(text: "a\nb", opensVerse: false), .init(text: "c\nd\ne\nf", opensVerse: true),
                                .init(text: "g", opensVerse: false)])
    }
}
