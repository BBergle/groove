import SwiftUI

/// Synced lyrics, Apple Music style: the line being sung stays a third of the way down, bright
/// and full size; the others are dimmer and smaller, and everything glides when the line changes.
struct LyricsView: View {
    @Environment(Playback.self) private var playback
    let lyrics: Lyrics

    var body: some View {
        let active = lyrics.lineIndex(at: playback.positionMs)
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
                    withAnimation(.spring(duration: 0.6, bounce: 0.15)) {
                        scroller.scrollTo(line, anchor: UnitPoint(x: 0, y: 1.0 / 3))
                    }
                }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                     .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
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

/// Lyrics without timings: just the words, to scroll through with the remote.
struct PlainLyricsView: View {
    let lyrics: Lyrics

    var body: some View {
        ScrollView {
            Text(lyrics.lines.map(\.text).joined(separator: "\n"))
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusable()
        }
    }
}
