import SwiftUI

/// Apple Music-style player: the cover's colors drift behind; cover and song on the left, synced
/// lyrics (or Up Next) on the right; progress and buttons along the bottom. Clickpad left/right
/// skips 10 s.
struct NowPlayingView: View {
    @Environment(Playback.self) private var playback
    @Environment(Account.self) private var account
    @State private var lyrics = LyricsModel()
    @State private var colors = CoverPalette.quiet
    @State private var panel = NowPlayingView.initialPanel
    @State private var starred: Set<String> = []

    enum Panel: String { case lyrics, upNext, audio, none }

    private static var initialPanel: Panel {
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["GROOVE_TEST_PANEL"], let panel = Panel(rawValue: name) { return panel }
        #endif
        return .lyrics
    }

    var body: some View {
        ZStack {
            Background(colors: colors).ignoresSafeArea()
            if let song = playback.current {
                VStack(spacing: 40) {
                    HStack(alignment: .center, spacing: 80) {
                        songInfo(song, compact: showsPanel)
                        if showsPanel { panelView.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }
                    .frame(maxHeight: .infinity)
                    controls(song)
                }
                .padding(.horizontal, 80)
                .padding(.top, 150)  // below the tab bar
                .padding(.bottom, 60)
                .onPlayPauseCommand { playback.toggle() }
                .onMoveCommand { direction in
                    switch direction {
                    case .left: playback.skip(by: -10)
                    case .right: playback.skip(by: 10)
                    default: break
                    }
                }
            } else {
                Text("Nothing is playing").foregroundStyle(.secondary)
            }
        }
        // No screen saver while music plays on this screen; elsewhere tvOS decides as usual.
        .onChange(of: playback.isPlaying, initial: true) { UIApplication.shared.isIdleTimerDisabled = playback.isPlaying }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task(id: playback.current?.id) {
            let song = playback.current
            if let song { starred = song.isStarred ? [song.id] : starred.subtracting([song.id]) }
            if let cover = song?.coverArt, let client = account.client {
                let found = await CoverPalette.colors(cover, client: client)
                withAnimation(.easeInOut(duration: 1.2)) { colors = found }
            }
            await lyrics.load(song, client: account.client, profile: account.profile)
        }
    }

    private var showsPanel: Bool {
        switch panel {
        case .lyrics: lyrics.hasAny
        case .upNext, .audio: true
        case .none: false
        }
    }

    @ViewBuilder
    private var panelView: some View {
        switch panel {
        case .lyrics:
            if lyrics.hasSynced, let synced = lyrics.lyrics {
                LyricsView(lyrics: synced).id(lyrics.songId)
            } else if let plain = lyrics.lyrics {
                PlainLyricsView(lyrics: plain)
            }
        case .upNext: UpNextView()
        case .audio: AudioDetailsView()
        case .none: EmptyView()
        }
    }

    private func songInfo(_ song: Song, compact: Bool) -> some View {
        VStack(alignment: compact ? .leading : .center, spacing: 16) {
            CoverImage(coverId: song.coverArt, size: compact ? 440 : 500)
                .shadow(color: .black.opacity(0.4), radius: 30, y: 20)
            Text(song.title).font(.title2.bold()).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(song.displayArtist ?? song.artist ?? "").font(.title3).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: compact ? 440 : 900)
        .animation(.smooth, value: compact)
    }

    private func controls(_ song: Song) -> some View {
        VStack(spacing: 14) {
            ProgressView(value: min(playback.elapsed, playback.duration), total: max(playback.duration, 1))
                .tint(.white)
            HStack {
                Text(clock(Int(playback.elapsed)))
                Spacer()
                Text("-" + clock(max(0, Int(playback.duration - playback.elapsed))))
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 36) {
                Spacer()
                Button { favorite(song) } label: { Image(systemName: starred.contains(song.id) ? "heart.fill" : "heart") }
                Button { toggle(.lyrics) } label: { Image(systemName: "quote.bubble") }
                    .opacity(lyrics.hasAny ? 1 : 0.4)
                Button { toggle(.upNext) } label: { Image(systemName: "list.bullet") }
                Button { toggle(.audio) } label: { Image(systemName: "waveform") }
            }
            .font(.title3)
        }
    }

    private func toggle(_ choice: Panel) { withAnimation(.smooth) { panel = panel == choice ? .none : choice } }

    private func favorite(_ song: Song) {
        guard let client = account.client else { return }
        let on = !starred.contains(song.id)
        if on { starred.insert(song.id) } else { starred.remove(song.id) }
        Task {
            do {
                if on { try await client.star(songId: song.id) } else { try await client.unstar(songId: song.id) }
            } catch {
                if on { starred.remove(song.id) } else { starred.insert(song.id) }  // put it back
            }
        }
    }
}

/// The cover's four colors, drifting slowly, darkened so white text reads over them.
private struct Background: View {
    let colors: [Color]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate / 8
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [Float(0.5 + 0.2 * sin(t)), Float(0.5 + 0.2 * cos(t * 0.8))], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: palette)
            .overlay(Color.black.opacity(0.35))
        }
    }

    private var palette: [Color] {
        let c = colors.count == 4 ? colors : CoverPalette.quiet
        return [c[0], c[1], c[2], c[1], c[0], c[3], c[2], c[3], c[0]]
    }
}
