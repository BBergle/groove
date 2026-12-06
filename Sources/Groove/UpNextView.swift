import SwiftUI

/// The songs still to play, in order, set like the rest of Now Playing: a heading with how much
/// is left, then rows the width of the column that fade out at the top and bottom as the lyrics
/// do. Select one to play it; long-press to reorder or remove.
struct UpNextView: View {
    @Environment(Playback.self) private var playback

    var body: some View {
        let upNext = playback.upNext
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Up Next").font(.title2.bold())
                Text(summary(upNext)).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Self.inset + 24)  // in line with the rows' words, inside their platters
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(upNext) { entry in
                        Button { playback.jump(to: entry) } label: { row(entry.song) }
                            .buttonStyle(RowButtonStyle())
                            .contextMenu {
                                Button("Move Up", systemImage: "arrow.up") { playback.move(entry, by: -1) }
                                Button("Move Down", systemImage: "arrow.down") { playback.move(entry, by: 1) }
                                Button("Remove", systemImage: "minus.circle", role: .destructive) { playback.remove(entry) }
                            }
                    }
                }
                // Room for the focused row's platter and shadow inside the fade.
                .padding(.horizontal, Self.inset)
                .padding(.vertical, 36)
            }
            .scrollClipDisabled()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
        .frame(maxWidth: 900, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let inset: CGFloat = 20

    private func row(_ song: Song) -> some View {
        HStack(spacing: 24) {
            CoverImage(coverId: song.coverArt, size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(song.displayArtist ?? song.artist ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 24)
            Text(clock(song.duration)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    /// "6 songs · 28 min", or that nothing follows.
    private func summary(_ upNext: [QueueEntry]) -> String {
        guard !upNext.isEmpty else { return "Nothing else is queued." }
        let songs = upNext.count == 1 ? "1 song" : "\(upNext.count) songs"
        return songs + " · " + length(upNext.reduce(0) { $0 + $1.song.duration })
    }
}
