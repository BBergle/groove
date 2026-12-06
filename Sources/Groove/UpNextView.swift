import SwiftUI

/// The songs still to play, in order, set like the rest of Now Playing: a heading with how much
/// is left, then rows the width of the column that fade out at the top and bottom as the lyrics
/// do. Select one to play it. A long hold opens its menu: Move picks the song up, and up and
/// down then carry it through the queue until a click sets it down.
///
/// Carrying works through focus, which tvOS moves whatever a row says (disabled rows and
/// `onMoveCommand` didn't stop it): when focus steps to the row above or below, the carried song
/// changes places with it and takes focus back. The highlight moves a row; the songs swap under it.
struct UpNextView: View {
    @Environment(Playback.self) private var playback
    /// A song is picked up: Now Playing keeps its controls up meanwhile (hidden, up and down
    /// would only bring them back).
    @Binding var arranging: Bool
    /// The song picked up to be moved.
    @State private var moving: QueueEntry.ID?
    @FocusState private var focused: QueueEntry.ID?

    var body: some View {
        let upNext = playback.upNext
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Up Next").font(.title2.bold())
                Text(moving == nil ? summary(upNext) : "Move it with up and down. Click to set it down.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Self.inset + 24)  // in line with the rows' words, inside their platters
            ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(upNext) { entry in
                            Button {
                                if moving == entry.id { moving = nil } else { playback.jump(to: entry) }
                            } label: {
                                row(entry.song, moving: moving == entry.id)
                            }
                            .buttonStyle(RowButtonStyle())
                            .focused($focused, equals: entry.id)
                            .opacity(moving != nil && moving != entry.id ? 0.45 : 1)
                            .contextMenu {
                                if moving == nil {
                                    Button("Move", systemImage: "arrow.up.arrow.down") { pickUp(entry) }
                                    Button("Play Next", systemImage: "text.insert") { withAnimation(.snappy) { playback.moveToNext(entry) } }
                                    Button("Remove", systemImage: "minus.circle", role: .destructive) { withAnimation(.snappy) { playback.remove(entry) } }
                                }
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
        // The song that plays next takes focus: when the list opens, and whenever focus comes
        // into it. (Left to itself, tvOS picks the row nearest the button below, mid-list.)
        .focusSection()
        .defaultFocus($focused, upNext.first?.id, priority: .userInitiated)
        .task {
            try? await Task.sleep(for: .milliseconds(350))  // the panel has slid in
            if focused == nil { focused = playback.upNext.first?.id }
        }
        .animation(.easeOut(duration: 0.2), value: moving)
        // Menu sets the song down rather than closing Now Playing; so does focus leaving it, or
        // the song starting to play.
        .onExitCommand(perform: moving == nil ? nil : { moving = nil })
        .onChange(of: focused) { carry(to: focused, in: upNext) }
        .onChange(of: upNext.map(\.id)) { if let moving, !upNext.contains(where: { $0.id == moving }) { self.moving = nil } }
        .onChange(of: moving) { arranging = moving != nil }
        .onDisappear { arranging = false }
    }

    /// Focus has moved while a song is carried: to a row beside it, and the song goes that way
    /// and takes focus back; anywhere else, and the song is set down.
    private func carry(to row: QueueEntry.ID?, in upNext: [QueueEntry]) {
        guard let moving, row != moving else { return }
        guard let from = upNext.firstIndex(where: { $0.id == moving }), let to = upNext.firstIndex(where: { $0.id == row }) else {
            self.moving = nil
            return
        }
        withAnimation(.snappy) { playback.move(upNext[from], by: to > from ? 1 : -1) }
        focused = moving
    }

    /// Picks the song up once its menu has closed and focus is back on its row.
    private func pickUp(_ entry: QueueEntry) {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            focused = entry.id
            moving = entry.id
        }
    }

    private static let inset: CGFloat = 20

    private func row(_ song: Song, moving: Bool) -> some View {
        HStack(spacing: 24) {
            CoverImage(coverId: song.coverArt, size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(song.displayArtist ?? song.artist ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 24)
            if moving {
                Image(systemName: "chevron.up.chevron.down").font(.title3.weight(.semibold))
            } else {
                Text(clock(song.duration)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    /// "6 songs · 28 min", or that nothing follows.
    private func summary(_ upNext: [QueueEntry]) -> String {
        guard !upNext.isEmpty else { return "Nothing else is queued." }
        let songs = upNext.count == 1 ? "1 song" : "\(upNext.count) songs"
        return songs + " · " + length(upNext.reduce(0) { $0 + $1.song.duration })
    }
}
