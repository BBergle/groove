import SwiftUI

/// Synced lyrics, Apple Music style: the line being sung stays a third of the way down, bright
/// and full size; the others are dimmer and smaller, and everything glides when the line changes.
struct LyricsView: View {
    let lyrics: Lyrics
    /// The line being sung. `LineFollower` keeps it, so the lines are laid out again when the line
    /// changes, not ten times a second with the playing position.
    @State private var active: Int?
    @State private var placed = false

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        Color.clear.frame(height: geo.size.height / 3)
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                            row(line, index: index, active: active)
                                .id(index)
                        }
                        Color.clear.frame(height: geo.size.height * 2 / 3)
                    }
                }
                .scrollDisabled(true)
                .onChange(of: active) { _, line in
                    guard let line else { return }
                    // Opened mid-song, the lyrics start at the line being sung; after that they glide.
                    withAnimation(placed ? .spring(duration: 0.6, bounce: 0.15) : nil) {
                        scroller.scrollTo(line, anchor: UnitPoint(x: 0, y: 1.0 / 3))
                    }
                    placed = true
                }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .background { LineFollower(lyrics: lyrics, active: $active) }
    }

    /// Reads the playing position, which changes ten times a second, so `LyricsView` needn't.
    private struct LineFollower: View {
        @Environment(Playback.self) private var playback
        let lyrics: Lyrics
        @Binding var active: Int?

        var body: some View {
            let line = lyrics.lineIndex(at: playback.positionMs)
            Color.clear.onChange(of: line, initial: true) { active = line }
        }
    }

    private func row(_ line: LyricLine, index: Int, active: Int?) -> some View {
        let isActive = index == active
        let distance = active.map { abs(index - $0) } ?? 0
        return Text(line.text.isEmpty ? "♪" : line.text)
            .font(.system(size: 60, weight: .bold))
            .foregroundStyle(.white.opacity(isActive ? 1 : 0.35))
            .scaleEffect(isActive ? 1 : 0.94, anchor: .leading)
            .blur(radius: isActive ? 0 : min(Double(distance), 3) * 0.8)
            .animation(.easeOut(duration: 0.35), value: isActive)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lyrics without timings, in the same hand as the synced ones: big and bold, the part being
/// read bright and the rest dim. tvOS scrolls by moving focus, so the words are cut into pieces
/// a few lines long, each of which takes focus: up and down read through the song.
struct PlainLyricsView: View {
    let lyrics: Lyrics
    /// A piece has focus: someone is reading, and Now Playing keeps its controls up meanwhile
    /// (hidden, up and down would only bring them back, and the place would be lost).
    @Binding var reading: Bool
    @FocusState private var focused: Int?

    var body: some View {
        let pieces = Self.pieces(lyrics.lines.map(\.text))
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: geo.size.height / 6)
                    ForEach(pieces.indices, id: \.self) { index in
                        Text(pieces[index].text)
                            .font(.system(size: 46, weight: .bold))
                            .lineSpacing(12)
                            .foregroundStyle(.white.opacity(focused == index || focused == nil && index == 0 ? 1 : 0.4))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, index == 0 ? 0 : pieces[index].opensVerse ? 56 : 12)
                            .focusable()
                            .focused($focused, equals: index)
                            .focusEffectDisabled()
                            .animation(.easeOut(duration: 0.25), value: focused)
                    }
                    Color.clear.frame(height: geo.size.height / 2)
                }
            }
        }
        .focusSection()
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .onChange(of: focused) { reading = focused != nil }
        .onDisappear { reading = false }
    }

    struct Piece: Equatable {
        var text: String
        /// After a blank line in the lyrics: set a little apart from the piece before.
        var opensVerse: Bool
    }

    /// The lines in pieces of at most four, a new one at each blank line (a verse).
    nonisolated static func pieces(_ lines: [String]) -> [Piece] {
        var pieces: [Piece] = [], current: [String] = [], opens = false
        func close() {
            if !current.isEmpty { pieces.append(Piece(text: current.joined(separator: "\n"), opensVerse: opens)) }
            current = []
        }
        for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.isEmpty {
                close()
                opens = true
            } else {
                if current.count == 4 {
                    close()
                    opens = false
                }
                current.append(line)
            }
        }
        close()
        return pieces
    }
}
