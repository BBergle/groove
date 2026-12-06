import Foundation

/// A playlist Groove makes itself from the library.
struct Mix: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case weekly, rediscover, liked, deepCuts }
    var kind: Kind
    var title: String
    var blurb: String
    var songs: [Song]
    var id: Kind { kind }
}

/// Made for You: mixes built on the device from what the server knows about your listening (most
/// and recently played, liked, never played). Made once a week (weeks start Monday) and kept, so
/// they stay put until the next one. No backend beyond the music server.
// ponytail: library-only picks; discovery mixes (music outside the library) join this list later.
enum WeeklyMixes {
    private struct Saved: Codable { var week: String; var mixes: [Mix] }

    private static var file: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("weekly-mixes.json")
    }

    /// This week's mixes: the saved ones, or new ones on the first visit of the week.
    /// `hidden`: the artists you hid, whose albums Deep Cuts leaves out unless you liked them.
    static func thisWeek(client: any MusicServer, hidden: Set<String>, now: Date = .now) async -> [Mix] {
        let scope = "hidden:\(hidden.count)"
        let week = weekKey(now) + " " + client.key + " " + scope
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.week == week {
            return saved.mixes
        }
        let mixes = await make(client: client, hidden: hidden)
        if !mixes.isEmpty, let data = try? JSONEncoder().encode(Saved(week: week, mixes: mixes)) {
            try? data.write(to: file, options: .atomic)
        }
        return mixes
    }

    /// Counts the times new mixes were asked for (Settings → Library), so Home makes them again.
    static let roundKey = "home.mixesRound"

    /// Throws this week's mixes away; the next look at Home makes new ones.
    static func forget() { try? FileManager.default.removeItem(at: file) }

    static func weekKey(_ date: Date) -> String {
        let parts = Calendar(identifier: .iso8601).dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return "\(parts.yearForWeekOfYear ?? 0)-W\(parts.weekOfYear ?? 0)"
    }

    private static func make(client: any MusicServer, hidden: Set<String>) async -> [Mix] {
        async let frequentList = client.albumList(.frequent, size: 60)
        async let recentList = client.albumList(.recent, size: 60)
        async let randomList = client.albumList(.random, size: 150)
        async let starredResult = client.starred()
        let frequent = (try? await frequentList) ?? [], recent = (try? await recentList) ?? []
        let random = (try? await randomList) ?? [], starred = (try? await starredResult) ?? SearchResult()

        // Your artists: counted over what you play most, lately, and like.
        var weight: [String: Int] = [:]
        for album in frequent + recent + starred.album { if let id = album.artistId { weight[id, default: 0] += 1 } }
        for song in starred.song { if let id = song.artistId { weight[id, default: 0] += 1 } }
        let topArtists = weight.sorted { $0.value > $1.value }.prefix(16).map(\.key).shuffled().prefix(8)
        let artistAlbums = await withTaskGroup(of: [Album].self) { group in
            for id in topArtists { group.addTask { ((try? await client.artist(id))?.album ?? []).shuffled().prefix(2).map { $0 } } }
            return await group.reduce(into: []) { $0 += $1 }
        }

        let recentIds = Set(recent.prefix(40).map(\.id))
        let forgotten = frequent.filter { !recentIds.contains($0.id) }
        let played = Set((frequent + recent).map(\.id))
        let unplayed = random.filter { album in
            (album.playCount ?? 0) == 0 && !played.contains(album.id)
                && MyLibrary.includes(album, hidden: hidden)
        }

        async let weekly = songs(from: artistAlbums, client: client)
        async let rediscover = songs(from: Array(forgotten.shuffled().prefix(14)), client: client)
        async let deepCuts = songs(from: Array(unplayed.shuffled().prefix(14)), client: client)
        let liked = Array(starred.song.shuffled().prefix(50))

        return [
            Mix(kind: .weekly, title: "Weekly Mix", blurb: "Your artists, the hits and the ones you missed.", songs: await weekly),
            Mix(kind: .rediscover, title: "Rediscover", blurb: "Albums you loved and haven't played lately.", songs: await rediscover),
            Mix(kind: .liked, title: "Liked Mix", blurb: "A fresh pick from your liked songs.", songs: liked),
            Mix(kind: .deepCuts, title: "Deep Cuts", blurb: "From albums in your library you've never played.", songs: await deepCuts),
        ].filter { $0.songs.count >= 8 }
    }

    /// A few songs from each album (skipping intros and skits under a minute), mixed up, at most 50.
    private static func songs(from albums: [Album], client: any MusicServer) async -> [Song] {
        let picked = await withTaskGroup(of: [Song].self) { group in
            for album in albums {
                group.addTask {
                    let songs = (try? await client.album(album.id))?.song ?? []
                    return Array(songs.filter { $0.duration >= 60 }.shuffled().prefix(3))
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
        return Array(picked.shuffled().prefix(50))
    }
}
