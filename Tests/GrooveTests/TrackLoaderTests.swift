import AVFoundation
import os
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

    /// 20 s of noise (so it barely compresses) as a FLAC on the "server".
    private func flac() throws -> URL {
        let url = folder.appendingPathComponent("noise.flac")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100,
                                                               AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for _ in 0..<20 {
            for channel in 0..<2 { for i in 0..<44_100 { buffer.floatChannelData![channel][i] = .random(in: -0.5...0.5) } }
            try file.write(from: buffer)
        }
        file.close()
        return url
    }

    /// The left channel of everything `file` still has to give.
    private func samples(_ file: AVAudioFile) throws -> [Float] {
        var all: [Float] = []
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 22_050)!
        while file.framePosition < file.length {
            try file.read(into: buffer)
            all += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
        }
        return all
    }

    /// A FLAC played while it downloads: the decoder only sees what was there when the file was
    /// opened, so the engine opens it again as more comes. Every sample must be the whole file's.
    func testAFileReadWhileItArrivesGivesTheSameSamples() throws {
        let source = try flac(), bytes = try Data(contentsOf: source)
        let arriving = folder.appendingPathComponent("arriving.flac"), growing = Growing()
        let first = bytes.count / 4
        try bytes.prefix(first).write(to: arriving)
        growing.add(first)

        let file = try AVAudioFile(forReading: arriving)
        let run = Run(format: TrackFormat(file.processingFormat), output: file.processingFormat, next: .none)
        run.sources = [Source(track: TrackFile(entry: UUID(), url: arriving, growing: growing), file: file, startSeconds: 0,
                              partial: true, seenBytes: Int64(first))]
        var played: [Float] = [], stalls = 0
        while !run.finished {
            let chunk = run.read(log: Logger())
            XCTAssertFalse(chunk.failed)
            if let buffer = chunk.buffer {
                played += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            }
            guard run.stalled else { continue }
            // Read as far as it had come: the next piece arrives, then (the second time) the rest.
            stalls += 1
            XCTAssertLessThan(stalls, 3)
            let handle = try FileHandle(forWritingTo: arriving)
            try handle.seekToEnd()
            let have = Int(growing.bytes), more = stalls == 1 ? bytes.count / 4 : bytes.count - have
            try handle.write(contentsOf: bytes[have..<(have + more)])
            try handle.close()
            growing.add(more)
            if stalls == 2 { growing.finish(nil) }
            run.stalled = false
        }
        XCTAssertEqual(stalls, 2)
        XCTAssertEqual(played.count, 20 * 44_100)
        XCTAssertTrue(played == (try samples(AVAudioFile(forReading: source))))
    }

    /// A FLAC the server transcoded on the fly carries no length: the decoder sees a song of no
    /// frames. The loader counts them and writes the count into the header.
    func testATranscodedFLACGetsItsLength() throws {
        let file = try flac()
        let before = try samples(AVAudioFile(forReading: file))
        let handle = try FileHandle(forUpdating: file)
        let head = try XCTUnwrap(try handle.read(upToCount: 22))
        try handle.seek(toOffset: 21)
        try handle.write(contentsOf: Data([head[21] & 0xF0, 0, 0, 0, 0]))  // as ffmpeg leaves it, writing to a pipe
        try handle.close()
        XCTAssertEqual(try AVAudioFile(forReading: file).length, 0)

        TrackLoader.writeLength(of: file)
        let repaired = try AVAudioFile(forReading: file)
        XCTAssertEqual(repaired.length, 20 * 44_100)
        XCTAssertTrue(try samples(repaired) == before)
    }

    /// A FLAC is handed over to play before all of it is here; the file ends up whole either way.
    func testAFLACIsPlayableBeforeItIsWhole() async throws {
        let source = try flac()
        let noise = try JSONDecoder().decode(Song.self, from: Data(#"{"id":"8","title":"Noise","suffix":"flac","duration":20}"#.utf8))
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"))
        let (url, growing) = try await loader.playable(noise, client: FakeServer(key: "a", streams: [noise.id: source]))
        XCTAssertNoThrow(try AVAudioFile(forReading: url))
        await growing?.end()
        XCTAssertNil(growing?.failure)
        _ = try await loader.file(for: noise, client: FakeServer(key: "a"))  // from the cache: this server has no such song
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: source))
    }

    /// A full cache lets go of the oldest song that is neither liked nor pinned, and of those only
    /// once nothing else is left.
    func testLikedAndPinnedSongsAreTheLastToGo() async throws {
        let liked = try song("b~1|2")
        let pinned = try JSONDecoder().decode(Song.self, from: Data(#"{"id":"3","title":"From a pinned album","suffix":"flac","albumId":"al|b~al2"}"#.utf8))
        let plain = try song("4"), newest = try song("5")
        let server = FakeServer(key: "a", streams: [liked.id: try source("one"), pinned.id: try source("two"),
                                                    plain.id: try source("three"), newest.id: try source("four")])
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"), limitBytes: 350)
        await loader.setFavorites(Favorites(songs: ["2"], albums: ["b~al2"]))
        for one in [liked, pinned, plain, newest] { _ = try await loader.file(for: one, client: server) }  // 400 bytes: one must go
        var kept: [Bool] = []
        for one in [liked, pinned, plain, newest] { kept.append(await loader.cached(one) != nil) }
        XCTAssertEqual(kept, [true, true, false, true])  // not the two oldest: they are favorites

        await loader.setFavorites(Favorites(songs: ["2", "5"], albums: ["al"]))
        await loader.clear(keeping: [])  // Clear Cache takes favorites too
        let left = await loader.usage()
        XCTAssertEqual(left, 0)
    }

    /// Settings → Cache: what is used, and Clear Cache, which leaves the song playing alone.
    func testClearingTheCacheKeepsTheSongPlaying() async throws {
        let playing = try song("b~1"), other = try song("2")
        let server = FakeServer(key: "a", streams: [playing.id: try source("one"), other.id: try source("two", bytes: 50)])
        let loader = TrackLoader(folder: folder.appendingPathComponent("cache"), limitBytes: 1000)
        _ = try await loader.file(for: playing, client: server)
        _ = try await loader.file(for: other, client: server)
        let before = await loader.usage()
        XCTAssertEqual(before, 150)
        await loader.clear(keeping: [playing.id])
        let (after, hasPlaying, hasOther) = await (loader.usage(), loader.cached(playing), loader.cached(other))
        XCTAssertEqual(after, 100)
        XCTAssertNotNil(hasPlaying)
        XCTAssertNil(hasOther)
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
