#if DEBUG
import Foundation
import os

/// Test hooks for simulator runs, driven by launch variables (debug builds only):
///   GROOVE_TEST_PLAY      random | album:<id> | search:<words>   start playing on launch
///   GROOVE_TEST_TRACK     index in the album to start from (default 0)
///   GROOVE_TEST_SEEK_END  seconds before the track's end to jump to, to hear the join
///   GROOVE_TEST_SCRIPT    timed remote presses, e.g. "pause@3;resume@5;seek:60@7;next@9;prev@11"
///                         (also playnext@t, playlater@t: queue the album's last song; remove@t: drop the next one)
/// Track changes and positions are logged under subsystem com.bbergle.groove, category test.
@MainActor
enum DebugHooks {
    private static let log = Logger(subsystem: "com.bbergle.groove", category: "test")

    /// True when it started playback (the caller then shows Now Playing).
    static func run(account: Account, playback: Playback) async -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let what = env["GROOVE_TEST_PLAY"] else { return false }
        for _ in 0..<50 where account.client == nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard let client = account.client else {
            log.error("TEST: not signed in")
            return false
        }
        do {
            let albumId: String
            if what.hasPrefix("album:") {
                albumId = String(what.dropFirst(6))
            } else if what.hasPrefix("search:") {
                guard let found = try await client.search(String(what.dropFirst(7))).album.first else {
                    log.error("TEST: no album found")
                    return false
                }
                albumId = found.id
            } else {
                guard let found = try await client.albumList(.random, size: 1).first else { return false }
                albumId = found.id
            }
            let album = try await client.album(albumId)
            let start = min(Int(env["GROOVE_TEST_TRACK"] ?? "") ?? 0, max(0, album.song.count - 1))
            log.info("TEST: album \(album.name, privacy: .public) (\(album.id, privacy: .public)), \(album.song.count) songs, start \(start)")
            log.info("TEST: order \(album.song.prefix(4).map { "\($0.discNumber ?? 0)-\($0.track ?? 0) \($0.title)" }.joined(separator: " | "), privacy: .public)")
            playback.setQueue(album.song, startIndex: start)
            if let seekEnd = Double(env["GROOVE_TEST_SEEK_END"] ?? "") {
                for _ in 0..<100 where playback.isLoading || !playback.isPlaying { try? await Task.sleep(for: .milliseconds(100)) }
                playback.seek(to: max(0, playback.duration - seekEnd))
                log.info("TEST: seeked to \(playback.duration - seekEnd) of \(playback.duration)")
            }
            watch(playback)
            if let script = env["GROOVE_TEST_SCRIPT"] { perform(script, playback: playback, album: album) }
            return true
        } catch {
            log.error("TEST: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Runs "action@seconds" steps, timed from now, logging the state half a second after each.
    private static func perform(_ script: String, playback: Playback, album: Album) {
        Task {
            let begun = Date()
            for step in script.split(separator: ";") {
                let parts = step.split(separator: "@")
                guard parts.count == 2, let at = Double(parts[1]) else { continue }
                let wait = at - Date().timeIntervalSince(begun)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                let action = String(parts[0])
                switch action {
                case "pause": playback.pause()
                case "resume": playback.play()
                case "toggle": playback.toggle()
                case "next": playback.next()
                case "prev": playback.previous()
                case "playnext": if let last = album.song.last { playback.playNext([last]) }
                case "playlater": if let last = album.song.last { playback.playLater([last]) }
                case "remove": if let first = playback.upNext.first { playback.remove(first) }
                case let seek where seek.hasPrefix("seek:"): playback.seek(to: Double(seek.dropFirst(5)) ?? 0)
                default: log.error("TEST: unknown step \(action, privacy: .public)")
                }
                try? await Task.sleep(for: .milliseconds(700))
                log.info("TEST: after \(action, privacy: .public): \(playback.current?.title ?? "-", privacy: .public) [\(playback.index)] at \(playback.elapsed, format: .fixed(precision: 2)) playing \(playback.isPlaying) loading \(playback.isLoading); next \(playback.upNext.prefix(2).map(\.song.title).joined(separator: ", "), privacy: .public)")
            }
        }
    }

    /// Logs every track change and, every two seconds, the position and sound path.
    private static func watch(_ playback: Playback) {
        Task {
            var last: UUID?
            var beats = 0
            while true {
                try? await Task.sleep(for: .milliseconds(100))
                let entry = playback.currentEntry?.id
                if entry != last {
                    last = entry
                    let audio = playback.audio
                    log.info("TEST: now \(playback.current?.title ?? "-", privacy: .public) at \(playback.elapsed) s; file \(audio.sourceCodec, privacy: .public) \(audio.sourceRate) Hz \(audio.sourceChannels) ch -> player \(audio.playerRate) Hz, converting \(audio.converting)")
                }
                beats += 1
                if beats % 20 == 0 {
                    let output = AudioSession.snapshot()
                    log.info("TEST: pos \(playback.elapsed, format: .fixed(precision: 2)) / \(playback.duration) playing \(playback.isPlaying) loading \(playback.isLoading) error \(playback.error ?? "-", privacy: .public); out \(output.sampleRate) Hz \(output.channels)/\(output.maximumChannels) ch \(output.portName, privacy: .public)")
                }
            }
        }
    }
}
#endif
