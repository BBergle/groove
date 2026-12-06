#if DEBUG
import Foundation
import os

/// Test hooks for simulator runs, driven by launch variables (debug builds only):
///   GROOVE_TEST_PLAY      random | album:<id> | search:<words>   start playing on launch
///   GROOVE_TEST_TRACK     index in the album to start from (default 0)
///   GROOVE_TEST_SEEK_END  seconds before the track's end to jump to, to hear the join
///   GROOVE_TEST_SEARCH   words_with_underscores: log what the server finds for them
///   GROOVE_TEST_SCRIPT    timed remote presses, e.g. "pause@3;resume@5;seek:60@7;next@9;prev@11"
///                         (also playnext@t, playlater@t: queue the album's last song; remove@t: drop the next one)
/// Track changes and positions are logged under subsystem com.bbergle.groove, category test.
@MainActor
enum DebugHooks {
    private static let log = Logger(subsystem: "com.bbergle.groove", category: "test")

    /// GROOVE_TEST_OPEN = album:<id> | artist:<id> | playlist:<id>: a page to open on launch.
    static var openRoute: Route? {
        guard let value = ProcessInfo.processInfo.environment["GROOVE_TEST_OPEN"] else { return nil }
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "album": return .album(parts[1])
        case "artist": return .artist(parts[1])
        case "playlist": return .playlist(parts[1])
        default: return nil
        }
    }

    /// True when it started playback (the caller then shows Now Playing).
    static func run(account: Account, playback: Playback) async -> Bool {
        let env = ProcessInfo.processInfo.environment
        if env["GROOVE_TEST_API"] != nil { await smokeTest(account) }
        if let words = env["GROOVE_TEST_SEARCH"]?.replacingOccurrences(of: "_", with: " ") {
            for _ in 0..<50 where account.client == nil { try? await Task.sleep(for: .milliseconds(200)) }
            if let result = try? await account.client?.search(words, artists: 50) {
                log.info("TEST: search \(words, privacy: .public): artists \(SearchResult.rankedArtists(result.artist, for: words).map { "\($0.name)(\($0.albumCount)) \($0.id)" }.joined(separator: " | "), privacy: .public)")
                log.info("TEST: search albums \(result.album.map { "\($0.name) [\($0.artist)] \($0.id)" }.joined(separator: " | "), privacy: .public)")
            }
        }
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
            if let song = album.song[safe: start] {
                log.info("TEST: start song suffix \(song.suffix ?? "nil", privacy: .public) type \(song.contentType ?? "nil", privacy: .public) rate \(song.samplingRate ?? 0) ch \(song.channelCount ?? 0) id \(song.id, privacy: .public)")
            }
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

    /// Calls every read-only endpoint the screens use and logs what came back.
    private static func smokeTest(_ account: Account) async {
        for _ in 0..<50 where account.client == nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard let client = account.client else { return log.error("API: not signed in") }
        func check(_ name: String, _ body: () async throws -> String) async {
            do {
                let result = try await body()
                log.info("API ok \(name, privacy: .public): \(result, privacy: .public)")
            }
            catch { log.error("API FAIL \(name, privacy: .public): \(error.localizedDescription, privacy: .public)") }
        }
        log.info("API profile: \(account.profile?.serverVersion ?? "?", privacy: .public) octo \(account.isOcto) ext \(account.profile?.extensions.count ?? 0)")
        var albumId = "", artistId = "", songForLyrics: Song?
        await check("albumList") {
            let list = try await client.albumList(.alphabetical, size: 60, offset: 60)
            albumId = list.first?.id ?? ""
            return "\(list.count) albums, first \(list.first?.name ?? "-")"
        }
        for type in [AlbumListType.newest, .recent, .frequent, .random, .starred] {
            await check("albumList \(type.rawValue)") { "\(try await client.albumList(type, size: 10).count) albums" }
        }
        await check("artists") {
            let artists = try await client.artists()
            artistId = artists.first { $0.albumCount > 1 }?.id ?? artists.first?.id ?? ""
            return "\(artists.count) artists"
        }
        await check("artist") { let a = try await client.artist(artistId); return "\(a.name): \(a.album.count) albums" }
        await check("album") {
            let a = try await client.album(albumId)
            songForLyrics = a.song.first
            return "\(a.name): \(a.song.count) songs, year \(a.year.map(String.init) ?? "-")"
        }
        await check("search") { let r = try await client.search("the"); return "\(r.artist.count) artists, \(r.album.count) albums, \(r.song.count) songs" }
        await check("playlists") {
            let lists = try await client.playlists()
            guard let first = lists.first else { return "none" }
            let full = try await client.playlist(first.id)
            return "\(lists.count) playlists; \(full.name) has \(full.entry.count) songs"
        }
        await check("starred") { let r = try await client.starred(); return "\(r.song.count) songs, \(r.album.count) albums, \(r.artist.count) artists" }
        await check("lyrics") {
            guard let song = songForLyrics else { return "no song" }
            let lyrics = try await client.lyrics(for: song, profile: account.profile)
            return "\(song.title): \(lyrics.map { "\($0.lines.count) lines, synced \($0.synced)" } ?? "none on server")"
        }
        await check("cover") {
            let (data, response) = try await URLSession.shared.data(from: client.coverURL(songForLyrics?.coverArt ?? albumId, size: 300))
            return "\((response as? HTTPURLResponse)?.statusCode ?? 0), \(data.count) bytes"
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
                case "station": if let song = playback.current { playback.startStation(from: song) }
                case "shuffle": playback.shuffleLibrary()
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
