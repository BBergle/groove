import Foundation
import Observation

/// The lyrics of the song playing: the server's first, then LRCLIB's. Keeps the last 20.
@MainActor @Observable
final class LyricsModel {
    private(set) var songId: String?
    private(set) var lyrics: Lyrics?

    @ObservationIgnored private var cache: [String: Lyrics?] = [:]
    @ObservationIgnored private var order: [String] = []

    var hasSynced: Bool { lyrics?.synced == true }
    var hasAny: Bool { lyrics.map { !$0.isEmpty } ?? false }

    func load(_ song: Song?, client: (any MusicServer)?, profile: ServerProfile?) async {
        guard let song, let client else { songId = nil; lyrics = nil; return }
        guard song.id != songId else { return }
        songId = song.id
        lyrics = nil
        let found: Lyrics?
        if let known = cache[song.id] {
            found = known
        } else {
            let fromServer = (try? await client.lyrics(for: song, profile: profile)) ?? nil
            if let fromServer, !fromServer.isEmpty {
                found = fromServer
            } else {
                found = await LRCLib.find(song)
            }
            cache[song.id] = found
            order.append(song.id)
            if order.count > 20 { cache.removeValue(forKey: order.removeFirst()) }
        }
        guard songId == song.id else { return }  // the song changed while this looked
        lyrics = found?.trimmingShortPauses()
    }
}
