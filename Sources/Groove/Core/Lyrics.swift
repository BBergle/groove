import Foundation

/// A song's lyrics: timed lines when `synced`, else plain lines in order.
struct Lyrics: Sendable, Equatable {
    var synced: Bool
    var lines: [LyricLine]

    var isEmpty: Bool { !lines.contains { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty } }

    /// Blank lines kept only where they mark a real pause (5 s or more before the next line),
    /// which the lyrics view shows as ♪; shorter blanks are just spacing in the file.
    func trimmingShortPauses() -> Lyrics {
        guard synced else { return self }
        var kept: [LyricLine] = []
        for (i, line) in lines.enumerated() {
            let blank = line.text.trimmingCharacters(in: .whitespaces).isEmpty
            if blank {
                let next = lines[(i + 1)...].first { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
                guard kept.last.map({ !$0.text.isEmpty }) ?? false,
                      let start = line.startMs, let nextStart = next?.startMs, nextStart - start >= 5_000 else { continue }
            }
            kept.append(line)
        }
        return Lyrics(synced: true, lines: kept)
    }

    /// The line being sung at `ms`: the last line that has started.
    func lineIndex(at ms: Int) -> Int? {
        guard synced else { return nil }
        return lines.lastIndex { ($0.startMs ?? .max) <= ms }
    }
}

struct LyricLine: Sendable, Equatable {
    /// When the line starts, in ms from the song's start; nil for plain lyrics.
    var startMs: Int?
    var text: String
}

/// Reads LRC ("[01:02.34]words", several stamps per line allowed, "[offset:+250]") or, when no
/// line has a stamp, plain text. Nil when there is nothing to show.
func parseLRC(_ text: String) -> Lyrics? {
    var offset = 0
    var timed: [LyricLine] = []
    var plain: [LyricLine] = []
    for raw in text.components(separatedBy: .newlines) {
        var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
        var stamps: [Int] = []
        while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            let tag = rest[rest.index(after: rest.startIndex)..<close]
            rest = rest[rest.index(after: close)...]
            if let ms = lrcTime(tag) {
                stamps.append(ms)
            } else if tag.lowercased().hasPrefix("offset:"), let value = Int(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) {
                offset = value
            }
        }
        let words = rest.trimmingCharacters(in: .whitespaces)
        if stamps.isEmpty {
            if !raw.hasPrefix("[") { plain.append(LyricLine(startMs: nil, text: words)) }
        } else {
            timed += stamps.map { LyricLine(startMs: $0, text: words) }
        }
    }
    if !timed.isEmpty {
        // A positive offset shows lines sooner.
        let lines = timed.map { LyricLine(startMs: max(0, ($0.startMs ?? 0) - offset), text: $0.text) }
            .sorted { ($0.startMs ?? 0) < ($1.startMs ?? 0) }
        return Lyrics(synced: true, lines: lines)
    }
    let lyrics = Lyrics(synced: false, lines: plain)
    return lyrics.isEmpty ? nil : lyrics
}

/// "mm:ss", "mm:ss.xx" or "mm:ss.xxx" in ms; nil for any other tag.
private func lrcTime(_ tag: Substring) -> Int? {
    let parts = tag.split(separator: ":", maxSplits: 1)
    guard parts.count == 2, let minutes = Int(parts[0]), let seconds = Double(parts[1]) else { return nil }
    return minutes * 60_000 + Int((seconds * 1000).rounded())
}

/// LRCLIB (lrclib.net), the free lyrics library, for songs the server has no lyrics for. The one
/// thing Groove asks outside your servers: it is sent the song's artist, title, album and length.
enum LRCLib {
    /// The setting that turns it off (UserDefaults; on unless set).
    static let offKey = "lyrics.lrclib.off"

    static func find(_ song: Song) async -> Lyrics? {
        var parts = URLComponents(string: "https://lrclib.net/api/get")!
        parts.queryItems = [
            URLQueryItem(name: "artist_name", value: song.artist ?? song.displayArtist ?? ""),
            URLQueryItem(name: "track_name", value: song.title),
            URLQueryItem(name: "album_name", value: song.album ?? ""),
            URLQueryItem(name: "duration", value: "\(song.duration)"),
        ]
        var request = URLRequest(url: parts.url!)
        request.setValue("Groove/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let found = try? JSONDecoder().decode(Found.self, from: data) else { return nil }
        return (found.syncedLyrics ?? found.plainLyrics).flatMap(parseLRC)
    }

    private struct Found: Decodable {
        var syncedLyrics: String?
        var plainLyrics: String?
    }
}
