import XCTest
@testable import Groove

final class TrackLoaderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func song(_ id: String) throws -> Song {
        try JSONDecoder().decode(Song.self, from: Data(#"{"id":"\#(id)","title":"Song \#(id)","suffix":"flac"}"#.utf8))
    }

    /// A file of `bytes` bytes on the "server".
    private func source(_ name: String, bytes: Int = 100) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    /// Ids of another server ("tag~id") and of several copies ("a|b~c") are not file names as
    /// they are; the songs to keep must still be recognized when the cache is trimmed.
    func testTrimmingKeepsTheSongsPlayingWhateverTheirIds() async throws {
        let playing = try song("b~1|2"), next = try song("b~3"), old = try song("4")
        let server = FakeServer(key: "a", streams: [playing.id: try source("one"), next.id: try source("two"), old.id: try source("three")])
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"), limitBytes: 250)
        _ = try await loader.file(for: playing, client: server, keep: [playing.id])  // the oldest file: first in line to go
        _ = try await loader.file(for: old, client: server, keep: [playing.id])
        _ = try await loader.file(for: next, client: server, keep: [playing.id, next.id])  // 300 bytes: one must go
        let (hasPlaying, hasNext, hasOld) = await (loader.cached(playing), loader.cached(next), loader.cached(old))
        XCTAssertNotNil(hasPlaying)
        XCTAssertNotNil(hasNext)
        XCTAssertNil(hasOld)
    }

    /// A Subsonic server reports a failure as words with status 200; that must not become the song's file.
    func testAnErrorMessageIsNotKeptAsAudio() async throws {
        let broken = try song("5")
        let message = folder.appendingPathComponent("error.json")
        try Data(#"{"subsonic-response":{"status":"failed"}}"#.utf8).write(to: message)
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"))
        do {
            _ = try await loader.file(for: broken, client: FakeServer(key: "a", streams: [broken.id: message]))
            XCTFail("an error message was taken for audio")
        } catch {}
        let kept = await loader.cached(broken)
        XCTAssertNil(kept)
    }

    /// A song skipped past and then wanted after all downloads again.
    func testADownloadStoppedCanStartAgain() async throws {
        let one = try song("7")
        let server = FakeServer(key: "a", streams: [one.id: try source("seven")])
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"))
        async let first = loader.file(for: one, client: server)
        await loader.cancelDownloads(except: [])
        _ = try? await first  // stopped, or already done: either is fine
        _ = try await loader.file(for: one, client: server)
        let kept = await loader.cached(one)
        XCTAssertNotNil(kept)
    }

    /// A file the decoder couldn't read is dropped, so the next try downloads it again.
    func testDiscardForgetsTheFile() async throws {
        let one = try song("6")
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"))
        _ = try await loader.file(for: one, client: FakeServer(key: "a", streams: [one.id: try source("six")]))
        await loader.discard(one)
        let kept = await loader.cached(one)
        XCTAssertNil(kept)
    }
}
