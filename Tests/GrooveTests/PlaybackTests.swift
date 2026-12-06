import XCTest
@testable import Groove

@MainActor
final class PlaybackTests: XCTestCase {
    private func song(_ id: String) throws -> Song {
        try JSONDecoder().decode(Song.self, from: Data(#"{"id":"\#(id)","title":"Song \#(id)","suffix":"flac","duration":200}"#.utf8))
    }

    /// With the server gone every song fails: playback stops where it was and says why, rather
    /// than skipping through the whole queue to its end.
    func testADeadServerStopsPlaybackWhereItWas() async throws {
        let playback = Playback()
        playback.client = FakeServer(key: "a")  // streams nothing: every download fails
        playback.setQueue(try (1...8).map { try song("test-missing-\($0)") })
        for _ in 0..<50 where playback.wantsPlay { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(playback.wantsPlay)
        XCTAssertEqual(playback.index, 0)
        XCTAssertNotNil(playback.error)
        XCTAssertFalse(playback.isLoading)
    }
}
