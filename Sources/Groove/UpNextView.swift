import SwiftUI

/// The songs still to play, in order. Select one to play it; long-press to reorder or remove.
struct UpNextView: View {
    @Environment(Playback.self) private var playback

    var body: some View {
        let upNext = playback.upNext
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text("Up Next").font(.title3.bold())
                if upNext.isEmpty {
                    Text("Nothing else is queued.").foregroundStyle(.secondary)
                }
                ForEach(upNext) { entry in
                    Button { playback.jump(to: entry) } label: {
                        HStack(spacing: 20) {
                            CoverImage(coverId: entry.song.coverArt, size: 70)
                            VStack(alignment: .leading) {
                                Text(entry.song.title).lineLimit(1)
                                Text(entry.song.displayArtist ?? entry.song.artist ?? "").font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(RowButtonStyle())
                    .contextMenu {
                        Button("Move Up", systemImage: "arrow.up") { playback.move(entry, by: -1) }
                        Button("Move Down", systemImage: "arrow.down") { playback.move(entry, by: 1) }
                        Button("Remove", systemImage: "minus.circle", role: .destructive) { playback.remove(entry) }
                    }
                }
            }
        }
    }
}
