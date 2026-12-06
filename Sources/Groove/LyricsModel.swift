import Observation
import SwiftUI

/// The lyrics of the song playing: the server's first, then LRCLIB's. Keeps the last 20.
@MainActor @Observable
final class LyricsModel {
    private(set) var songId: String?
    /// The lyrics shown, and whose they are. While the next song's are found, the last ones stay
    /// (faded, see `loading`) so the layout doesn't jump; then both change in one animated step.
    private(set) var lyrics: Lyrics?
    private(set) var lyricsId: String?
    private(set) var loading = false

    /// Shared: Now Playing makes a new model each time it opens, and must not look the same
    /// song up again (LRCLIB takes a second or two).
    private static var cache: [String: Lyrics?] = [:]
    private static var order: [String] = []

    var hasSynced: Bool { lyrics?.synced == true }
    var hasAny: Bool { lyrics.map { !$0.isEmpty } ?? false }

    func load(_ song: Song?, client: (any MusicServer)?, profile: ServerProfile?) async {
        guard let song, let client else { songId = nil; lyrics = nil; lyricsId = nil; return }
        guard song.id != songId else { return }
        songId = song.id
        let found: Lyrics?
        if let known = Self.cache[song.id] {
            found = known
        } else {
            withAnimation(.easeOut(duration: 0.2)) { loading = true }
            let fromServer = (try? await client.lyrics(for: song, profile: profile)) ?? nil
            if let fromServer, !fromServer.isEmpty {
                found = fromServer
            } else if UserDefaults.standard.bool(forKey: LRCLib.offKey) {
                found = nil  // Settings → Playback → Lyrics from LRCLIB is off
            } else {
                found = await LRCLib.find(song)
            }
            // A search cut short (song changed, screen closed) found nothing; don't remember that.
            if Task.isCancelled {
                if songId == song.id { songId = nil; loading = false }  // so the next look tries again
                return
            }
            Self.cache[song.id] = found
            Self.order.append(song.id)
            if Self.order.count > 20 { Self.cache.removeValue(forKey: Self.order.removeFirst()) }
        }
        guard songId == song.id else { return }  // the song changed while this looked
        #if DEBUG
        // GROOVE_TEST_PLAIN_LYRICS: the lyrics without their timings, to try the plain view.
        let plain = ProcessInfo.processInfo.environment["GROOVE_TEST_PLAIN_LYRICS"] != nil
        #else
        let plain = false
        #endif
        let shown = plain ? found.map { Lyrics(synced: false, lines: $0.lines.map { LyricLine(startMs: nil, text: $0.text) }) } : found
        withAnimation(.smooth) {
            lyrics = shown?.trimmingShortPauses()
            lyricsId = song.id
            loading = false
        }
    }
}
