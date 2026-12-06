import SwiftUI

/// Apple Music-style player: the cover's colors drift behind; cover and song on the left, synced
/// lyrics (or Up Next) on the right; progress and buttons along the bottom. Left alone while music
/// plays, the tab bar and buttons fade away and the cover grows; the next press only brings them back.
struct NowPlayingView: View {
    @Environment(Playback.self) private var playback
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @Environment(\.dismiss) private var dismiss
    /// Opens a page behind Now Playing and closes it.
    var open: (Route) -> Void = { _ in }
    @State private var lyrics = LyricsModel()
    @State private var colors = CoverPalette.quiet
    @State private var panel = NowPlayingView.initialPanel
    @State private var idle = false
    @State private var lastActivity = Date()
    @FocusState private var timelineFocused: Bool
    @FocusState private var heartFocused: Bool
    /// The Up Next and Audio buttons: Menu closes their panel and puts focus back on the button.
    @FocusState private var panelButton: Panel?
    /// What showed before Up Next or Audio was opened (the lyrics, or nothing), to go back to.
    @State private var panelBefore = Panel.none
    @State private var queuesSeen = 0
    /// Focus is in the plain lyrics. The controls still fade; hidden, up and down go on reading
    /// instead of bringing them back, and Menu leaves the lyrics.
    @State private var readingLyrics = false
    /// A song in Up Next is being moved: the controls stay up meanwhile.
    @State private var arranging = false
    /// The Lyrics button's choice: only lyrics timed to the song, or any there are.
    @AppStorage("lyrics.syncedOnly") private var syncedOnly = false

    private enum LyricsChoice: Hashable { case all, synced, off }

    /// The lyrics the panel shows: with Time-Synced Only chosen, none for a song that only has
    /// its words.
    private var shownLyrics: Lyrics? {
        guard let found = lyrics.lyrics, !found.isEmpty, found.synced || !syncedOnly else { return nil }
        return found
    }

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
                HStack(alignment: .center, spacing: 80) {
                    songInfo(song, compact: showsPanel)
                    if showsPanel {
                        // Audio details are short: as wide as they need, so cover and details sit centered together.
                        panelView.fixedSize(horizontal: panel == .audio, vertical: false)
                            .frame(maxWidth: panel == .audio ? nil : .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, idle ? 0 : 40)
                .padding(.bottom, idle ? 0 : 190)  // above the controls
                // In turn, so nothing crosses: going idle the controls fade before the cover
                // grows into their space; waking, the cover settles before they come back.
                .animation(.smooth(duration: 0.8).delay(idle ? 0.25 : 0), value: idle)
                // Faded, not removed, so focus stays on the same button when they come back.
                .overlay(alignment: .bottom) {
                    controls(song).opacity(idle ? 0 : 1)
                        .animation(.easeInOut(duration: 0.25).delay(idle ? 0 : 0.65), value: idle)
                }
                .padding(.horizontal, 80)
                .padding(.bottom, 60)
            } else {
                Text("Nothing is playing").foregroundStyle(.secondary)
            }
        }
        // No screen saver while music plays on this screen; elsewhere tvOS decides as usual.
        .onChange(of: playback.isPlaying, initial: true) { UIApplication.shared.isIdleTimerDisabled = playback.isPlaying }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // Menu wakes first; then closes Up Next or Audio if one is open; then leaves Now Playing.
        .onExitCommand {
            if readingLyrics {
                // Out of the lyrics, back to the controls.
                if idle { wake() } else { timelineFocused = true }
            } else if idle {
                wake()
            } else if panel == .upNext || panel == .audio {
                let closing = panel
                withAnimation(.smooth) { panel = panelBefore }
                panelButton = closing
                lastActivity = Date()
            } else {
                dismiss()
            }
        }
        // Paused, no sound goes out, so tvOS hands the play/pause button to the screen instead of
        // the remote commands (invariant #3). A full-screen cover isn't under RootView's handler.
        .onPlayPauseCommand { playback.toggle() }
        .background {
            // Reading the lyrics with the controls hidden, up and down move through them: they
            // aren't swallowed, and they don't wake the screen.
            RemoteActivity(swallow: idle && !readingLyrics, touched: { if !(idle && readingLyrics) { wake() } }, nudged: keepAwake)
        }
        .task(id: lastActivity) {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, playback.isPlaying, !arranging else { return }
            idle = true
        }
        // Pausing (the listener's, not the engine's gap between songs) shows the controls. Sound
        // starting again (after a pause, a seek or the next song loading) starts the idle wait
        // over without showing them: a seek caught mid-load at the 6 s check would otherwise
        // leave them up for good, and the next song must not bring them back.
        .onChange(of: playback.wantsPlay) { if !playback.wantsPlay { wake() } }
        .onChange(of: playback.isPlaying) { if playback.isPlaying { lastActivity = Date() } }
        .onChange(of: arranging) { lastActivity = Date() }  // the song is set down: the idle wait starts over
        // Arriving because a song was picked starts on the progress bar, not the tab bar. (Browsing
        // past this tab leaves focus in the tab bar.)
        .task(id: playback.queueStarts) {
            guard playback.queueStarts != queuesSeen else { return }
            queuesSeen = playback.queueStarts
            try? await Task.sleep(for: .milliseconds(150))  // let the tab switch settle first
            timelineFocused = true
        }
        .task(id: playback.current?.id) {
            let song = playback.current
            if let cover = song?.coverArt, let client = account.client {
                let found = await CoverPalette.colors(cover, client: client)
                withAnimation(CoverPalette.fade) { colors = found }
            }
            await lyrics.load(song, client: account.client, profile: account.profile)
        }
    }

    private var showsPanel: Bool {
        switch panel {
        case .lyrics: shownLyrics != nil
        case .upNext, .audio: true
        case .none: false
        }
    }

    @ViewBuilder
    private var panelView: some View {
        switch panel {
        case .lyrics:
            Group {
                if let shown = shownLyrics {
                    if shown.synced {
                        LyricsView(lyrics: shown).id(lyrics.lyricsId)
                    } else {
                        PlainLyricsView(lyrics: shown, reading: $readingLyrics).id(lyrics.lyricsId)
                    }
                }
            }
            .opacity(lyrics.loading ? 0 : 1)
        case .upNext: UpNextView(arranging: $arranging)
        case .audio: AudioDetailsView()
        case .none: EmptyView()
        }
    }

    /// The column keeps its width while the cover grows (idle), so the title never re-wraps
    /// mid-animation. Opening or closing a panel does change it: the title then cross-fades from
    /// one layout to the other instead of morphing between line breaks.
    private func songInfo(_ song: Song, compact: Bool) -> some View {
        VStack(alignment: compact ? .leading : .center, spacing: 16) {
            // Sized so a two-line title, the timeline and the buttons always fit below.
            CoverImage(coverId: song.coverArt, size: idle ? (compact ? 520 : 640) : (compact ? 420 : 460), holdsPrevious: true)
                .shadow(color: .black.opacity(0.4), radius: 30, y: 20)
            ZStack(alignment: compact ? .leading : .center) {
                // The title opens its album, the artist their page (Now Playing closes on the way).
                VStack(alignment: compact ? .leading : .center, spacing: 16) {
                    Button { act { song.albumId.map { open(.album($0)) } } } label: {
                        Text(song.title).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(TextLinkStyle(font: .title2.bold(), bright: true, anchor: compact ? .leading : .center))
                    // Not while the controls are hidden: focus, leaving the faded buttons, would
                    // land here and light the name up on the resting screen.
                    .disabled(idle || song.albumId == nil)
                    Button { act { song.artistId.map { open(.artist($0)) } } } label: {
                        Text(song.displayArtist ?? song.artist ?? "").lineLimit(1)
                    }
                    .buttonStyle(TextLinkStyle(anchor: compact ? .leading : .center))
                    .disabled(idle || song.artistId == nil)
                }
                .focusSection()
                .multilineTextAlignment(compact ? .leading : .center)
                .id(compact)
                // The old layout goes at once; the new one shows as the cover arrives.
                .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.2).delay(0.3)),
                                        removal: .opacity.animation(.easeOut(duration: 0.08))))
            }
        }
        .frame(width: compact ? 520 : 900, alignment: compact ? .leading : .center)
    }

    private func controls(_ song: Song) -> some View {
        VStack(spacing: 14) {
            // Why a song was skipped or the music stopped (the server is away, a file won't play).
            if let error = playback.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.center).transition(.opacity)
            } else if playback.isWaiting {
                // Silence with a reason: the song's file is still on its way.
                Label("Downloading “\(song.title)”…", systemImage: "arrow.down.circle").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).transition(.opacity)
            }
            Timeline(focus: $timelineFocused, hidden: idle, activity: wake, nudge: keepAwake) { act { playback.toggle() } }
            HStack(spacing: 36) {
                playMode
                lyricsMode
                // The heart sits in the middle, where focus lands coming down from the timeline.
                Button { act { actions.toggleStar(song) } } label: { icon(actions.isStarred(song) ? "heart.fill" : "heart") }
                    .focused($heartFocused)
                    .accessibilityLabel(actions.isStarred(song) ? "Unlike" : "Like")
                Button { act { toggle(.upNext) } } label: { icon("list.bullet", on: panel == .upNext) }
                    .focused($panelButton, equals: .upNext)
                    .accessibilityLabel("Up Next")
                Button { act { toggle(.audio) } } label: { icon("waveform", on: panel == .audio) }
                    .focused($panelButton, equals: .audio)
                    .accessibilityLabel("Audio Details")
            }
            .buttonStyle(IconButtonStyle())
            .font(.title3)
            .focusSection()
            .defaultFocus($heartFocused, true, priority: .userInitiated)
        }
        .animation(.easeInOut(duration: 0.3), value: playback.error)
        .animation(.easeInOut(duration: 0.3), value: playback.isWaiting)
    }

    /// The same size for every symbol, so the focus circles match.
    /// Shuffle and Repeat in one button: a menu with both. It shows the shuffle mark, or the
    /// repeat mark when only repeat is on, with the dot under it while either is on.
    private var playMode: some View {
        return Menu {
            Toggle(isOn: Binding(get: { playback.shuffle }, set: { _ in wake(); playback.toggleShuffle() })) {
                Label { Text("Shuffle") } icon: { ShuffleImage() }
            }
            Picker("Repeat", selection: Binding(get: { playback.repeatMode }, set: { wake(); playback.repeatMode = $0 })) {
                Text("Repeat Off").tag(Playback.RepeatMode.off)
                Label("Repeat All", systemImage: "repeat").tag(Playback.RepeatMode.all)
                Label("Repeat One", systemImage: "repeat.1").tag(Playback.RepeatMode.one)
            }
            .pickerStyle(.inline)
        } label: {
            let on = playback.shuffle || playback.repeatMode != .off
            if !playback.shuffle && playback.repeatMode != .off {
                toggle(Image(systemName: playback.repeatMode == .one ? "repeat.1" : "repeat"), on: on)
            } else {
                toggle(ShuffleIcon().frame(width: 48, height: 32), on: on)
            }
        }
        .accessibilityLabel("Shuffle and Repeat")
    }

    /// Lyrics in one button, like Shuffle and Repeat: a menu to show every song's lyrics, only
    /// the ones timed to the song, or none. Dim while the song playing has none to show.
    private var lyricsMode: some View {
        Menu {
            Picker("Lyrics", selection: Binding(get: { panel != .lyrics ? LyricsChoice.off : syncedOnly ? .synced : .all }, set: { choice in
                wake()
                if choice != .off { syncedOnly = choice == .synced }
                withAnimation(.smooth) { panel = choice == .off ? .none : .lyrics }
            })) {
                Text("All Lyrics").tag(LyricsChoice.all)
                Text("Time-Synced Only").tag(LyricsChoice.synced)
                Text("Lyrics Off").tag(LyricsChoice.off)
            }
            .pickerStyle(.inline)
        } label: {
            icon("quote.bubble", on: panel == .lyrics)
        }
        .opacity(shownLyrics != nil ? 1 : 0.4)
        .accessibilityLabel("Lyrics")
    }

    private func icon(_ name: String, on: Bool = false) -> some View { toggle(Image(systemName: name), on: on) }

    /// `on`: a switch that is on (shuffle, repeat, an open panel) has a small dot under it. (The
    /// owner didn't like a filled circle behind it.) The dot takes the symbol's color, so it
    /// turns dark with it on the focused button's light glass.
    private func toggle(_ symbol: some View, on: Bool) -> some View {
        symbol.frame(width: 44, height: 44)
            .overlay(alignment: .bottom) { Circle().frame(width: 7, height: 7).offset(y: 11).opacity(on ? 1 : 0) }
            .animation(.easeOut(duration: 0.2), value: on)
    }

    /// A press while the controls are hidden only brings them back. Any press starts the idle wait
    /// over: a click on a button counts as much as an arrow, or the controls could fade a moment
    /// after one was used.
    private func act(_ action: () -> Void) {
        if idle { return wake() }
        lastActivity = Date()
        action()
    }

    /// A skip: keeps the controls up if they are, but doesn't bring them back.
    private func keepAwake() { if !idle { lastActivity = Date() } }

    private func wake() {
        lastActivity = Date()
        guard idle else { return }
        idle = false
        // The controls come back with the progress bar focused. Asked a moment later, once they
        // are showing again: tvOS won't focus a faded view.
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            if !idle { timelineFocused = true }
        }
    }

    private func toggle(_ choice: Panel) {
        if panel == .lyrics || panel == .none { panelBefore = panel }
        withAnimation(.smooth) { panel = panel == choice ? .none : choice }
    }
}

/// Now Playing's icon buttons, as Apple Music draws them: a plain symbol, and a glass circle that
/// lifts only on the one with focus.
private struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Icon(configuration: configuration) }

    private struct Icon: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(16)
                // Light glass with a dark symbol, as tvOS's own glass buttons look when focused.
                .glassEffect(focused ? .regular.tint(.white.opacity(0.85)).interactive() : .identity, in: .circle)
                .scaleEffect(focused && !configuration.isPressed ? 1.15 : 1)
                .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 12, y: 8)
                .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}

/// The cover's colors, flowing slowly like a lava lamp: the mesh's middle point roams most of the
/// screen and the edge midpoints slide most of the way along their edges, each on its own blend of slow waves with
/// unrelated periods, so the pattern never visibly repeats. Dimmed a touch so white text reads
/// over it (more on pages with lists).
struct Background: View {
    let colors: [Color]
    var dim = 0.15
    @Environment(\.coveredByNowPlaying) private var covered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A page under Now Playing isn't seen: its background rests rather than draw 30 unseen
        // frames a second. With Reduce Motion on it keeps still too.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: covered || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            MeshGradient(width: 3, height: 3, points: Self.points(at: t), colors: palette)
                .overlay(Color.black.opacity(dim))
        }
    }

    /// The mesh at time `t`. The middle point wanders over most of the screen; the edge points
    /// follow it (with a little drift of their own), so no patch of the mesh ever folds over. A
    /// fold shows as a sharp crease, the background going suddenly unblurred.
    nonisolated static func points(at t: Double) -> [SIMD2<Float>] {
        let cx = 0.5 + 0.32 * wave(t, 1), cy = 0.5 + 0.32 * wave(t, 2)
        func edge(_ center: Double, _ seed: Double) -> Float { Float(0.1 + 0.8 * center + 0.08 * wave(t, seed)) }
        return [
            [0, 0], [edge(cx, 3), 0], [1, 0],
            [0, edge(cy, 5)], [Float(cx), Float(cy)], [1, edge(cy, 6)],
            [0, 1], [edge(cx, 4), 1], [1, 1],
        ]
    }

    /// -1...1, slow: two sines with periods between about 30 and 90 seconds that never line up,
    /// so a color takes the better part of a minute to cross the screen.
    nonisolated private static func wave(_ t: Double, _ seed: Double) -> Double {
        let f = seed / 6
        // Mostly the first wave, so it swings all the way across; the second keeps it irregular.
        return 0.75 * sin(t * (0.12 + 0.08 * f) + seed * 2.3) + 0.25 * sin(t * (0.07 + 0.05 * f) + seed * 5.1)
    }

    /// The strongest color in the middle, the other five around it (two of them twice, never
    /// beside themselves).
    private var palette: [Color] {
        let c = colors.count == CoverPalette.count ? colors : CoverPalette.quiet
        return [c[1], c[2], c[3],
                c[4], c[0], c[5],
                c[3], c[1], c[2]]
    }
}

/// Calls `touched` on every arrow press. With `swallow` on, up and down do nothing else: they only
/// wake the screen. Left and right always do their job too (skip, scrub); sliding on the clickpad
/// wakes it through the timeline. (Select never reaches a window recognizer, as the focused
/// SwiftUI button takes it first, so the buttons check for idle themselves; see `act`. On the remote
/// a click starts with a touch, which this does see.)
private struct RemoteActivity: UIViewRepresentable {
    let swallow: Bool
    /// Up and down: wake the screen.
    let touched: () -> Void
    /// Left and right: a skip, which leaves the screen as it is (a hold-scrub wakes it via the timeline).
    let nudged: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Host { Host(coordinator: context.coordinator) }
    func updateUIView(_ view: Host, context: Context) {
        context.coordinator.touched = touched
        context.coordinator.nudged = nudged
        context.coordinator.swallow = swallow
    }
    static func dismantleUIView(_ view: Host, coordinator: Coordinator) { coordinator.detach() }

    final class Host: UIView {
        let coordinator: Coordinator
        init(coordinator: Coordinator) { self.coordinator = coordinator; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() { coordinator.attach(to: window) }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var touched: () -> Void = {}
        var nudged: () -> Void = {}
        var swallow = false { didSet { waking?.cancelsTouchesInView = swallow } }
        /// Up, down: asleep, they only wake the screen.
        private var waking: UILongPressGestureRecognizer?
        /// Left, right: they do their job (skip, scrub) without waking the screen.
        private var passing: UILongPressGestureRecognizer?

        func attach(to window: UIWindow?) {
            detach()
            guard let window else { return }
            waking = watcher(on: window, presses: [.upArrow, .downArrow], touches: false)
            // Not touches: a thumb resting on the clickpad would keep the screen from ever going idle.
            passing = watcher(on: window, presses: [.leftArrow, .rightArrow], touches: false)
        }

        private func watcher(on window: UIWindow, presses: [UIPress.PressType], touches: Bool) -> UILongPressGestureRecognizer {
            let watcher = UILongPressGestureRecognizer(target: self, action: #selector(fired))
            watcher.minimumPressDuration = 0
            watcher.allowedPressTypes = presses.map { NSNumber(value: $0.rawValue) }
            watcher.allowedTouchTypes = touches ? [NSNumber(value: UITouch.TouchType.indirect.rawValue)] : []
            watcher.cancelsTouchesInView = false
            watcher.delaysTouchesEnded = false
            watcher.delegate = self
            window.addGestureRecognizer(watcher)
            return watcher
        }

        func detach() {
            for r in [waking, passing] { r.map { $0.view?.removeGestureRecognizer($0) } }
            waking = nil
            passing = nil
        }

        @objc private func fired(_ r: UILongPressGestureRecognizer) {
            guard r.state == .began else { return }
            r === passing ? nudged() : touched()
            // Let go at once: a thumb resting on the clickpad would otherwise keep this gesture
            // alive and hold up every other press, play/pause included.
            r.isEnabled = false
            r.isEnabled = true
        }

        /// The waking watcher, asleep, keeps its press from everything else; otherwise all share.
        private func swallows(_ g: UIGestureRecognizer) -> Bool { swallow && g === waking }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !swallows(g)
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            swallows(g)
        }
    }
}
