import SwiftUI

struct ArtistView: View {
    @Environment(Account.self) private var account
    @Environment(Playback.self) private var playback
    let artistId: String
    @State private var artist: Artist?
    /// Every album's songs, read once the page is up, so Play and Shuffle start at once.
    @State private var songs: [String: [Song]] = [:]
    @FocusState private var playFocused: Bool
    @State private var landed = false
    /// The songs have been read. Play and Shuffle can be pressed before: `wanted` remembers which
    /// (shuffled or not) and it starts when they arrive.
    @State private var loaded = false
    @State private var wanted: Bool?
    @State private var error: String?
    @State private var kind = AlbumKind.all
    @AppStorage("artistAlbumSort") private var sort = AlbumSort.newest

    var body: some View {
        ScrollView {
            if let artist {
                let kinds = AlbumKind.allCases.filter { $0 == .all || artist.album.contains(where: $0.includes) }
                HStack(spacing: 40) {
                    CoverImage(coverId: artist.coverArt, size: 180, round: true)
                    VStack(alignment: .leading, spacing: 20) {
                        Text(artist.name).font(.largeTitle.bold())
                        // Play goes through the albums shown, in their order; Shuffle mixes the same songs.
                        // Never disabled while the songs load: Play is where focus lands on arriving,
                        // and a disabled button can't take it.
                        HStack(spacing: 24) {
                            Button { play(shuffled: false) } label: { Label("Play", systemImage: "play.fill") }
                                .focused($playFocused)
                            Button { play(shuffled: true) } label: { ShuffleLabel() }
                        }
                        .buttonStyle(.glass)
                        // Filters only for the kinds this artist has; the sort sticks between artists.
                        HStack(spacing: 16) {
                            if kinds.count > 2 {
                                ForEach(kinds, id: \.self) { choice in
                                    // One button whose fill shows the choice, so focus stays put when it changes.
                                    Button(choice.rawValue) { kind = choice }
                                        .buttonStyle(ChipStyle(selected: choice == kind))
                                }
                            }
                            Menu {
                                Picker("Sort", selection: $sort) {
                                    ForEach(AlbumSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                            } label: {
                                Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
                .focusSection()
                .defaultFocus($playFocused, true, priority: .userInitiated)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 40)
                LazyVGrid(columns: Layout.grid(), alignment: .leading, spacing: 60) {
                    ForEach(sort.sorted(artist.album.filter(kind.includes))) { AlbumCard(album: $0) }
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task {
            guard let client = account.client else { return }
            if artist == nil {
                do { artist = try await client.artist(artistId) } catch { if !Task.isCancelled { self.error = error.localizedDescription }; return }
            }
            if !landed {
                // Arriving, focus goes to Play. It has to be asked for: the page was empty when
                // it was pushed, so focus stayed behind on the tab bar.
                landed = true
                Task {
                    try? await Task.sleep(for: .milliseconds(200))  // the header is drawn
                    playFocused = true
                    // Once more, for a page opened from Now Playing: its cover is still closing
                    // at the first try, and focus can't come in under it.
                    try? await Task.sleep(for: .milliseconds(600))
                    if !playFocused { playFocused = true }
                }
            }
            // Again after leaving mid-read (an album opened at once), or Play would stay off for good.
            guard songs.isEmpty, let ids = artist?.album.map(\.id) else { return }
            let all = await withTaskGroup(of: (String, [Song]).self) { group in
                // Six albums at a time: an artist with a hundred releases must not send a hundred
                // requests at once, ahead of the page's covers.
                var waiting = ids[...]
                var all: [String: [Song]] = [:]
                for id in waiting.prefix(6) { group.addTask { (id, (try? await client.album(id))?.song ?? []) } }
                waiting = waiting.dropFirst(6)
                for await (id, list) in group {
                    all[id] = list
                    if let id = waiting.popFirst() { group.addTask { (id, (try? await client.album(id))?.song ?? []) } }
                }
                return all
            }
            guard !Task.isCancelled else { return }
            songs = all
            loaded = true
            if let wanted {
                self.wanted = nil
                play(shuffled: wanted)
            }
        }
    }

    /// The albums shown, in their order, or mixed.
    private func play(shuffled: Bool) {
        guard loaded else { return wanted = shuffled }
        let shown = sort.sorted(artist?.album.filter(kind.includes) ?? []).flatMap { songs[$0.id] ?? [] }
        playback.setQueue(shuffled ? shown.shuffled() : shown)
    }
}

/// A filter pill: glass, filled when chosen, light with dark text when focused (as tvOS's own
/// glass buttons are).
struct ChipStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Chip(configuration: configuration, selected: selected) }

    private struct Chip: View {
        let configuration: Configuration
        let selected: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(.horizontal, 28).padding(.vertical, 14)
                .glassEffect(.regular.tint(.white.opacity(focused ? 0.85 : selected ? 0.3 : 0)), in: .capsule)
                .scaleEffect(focused && !configuration.isPressed ? 1.06 : 1)
                .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 10, y: 6)
                .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}

/// Apple Music's split of an artist's releases. The server's release types decide (OpenSubsonic);
/// without them, a short release counts as a single or EP.
enum AlbumKind: String, CaseIterable {
    case all = "All", albums = "Albums", singles = "Singles & EPs", compilations = "Compilations"

    func includes(_ album: Album) -> Bool { self == .all || Self.of(album) == self }

    static func of(_ album: Album) -> AlbumKind {
        let types = album.releaseTypes
        if album.isCompilation || types.contains("compilation") { return .compilations }
        if types.contains("album") { return .albums }
        if types.contains("single") || types.contains("ep") { return .singles }
        // ponytail: song-count guess for servers without release types; 6 songs or fewer is an EP.
        return (1...6).contains(album.songCount) ? .singles : .albums  // 0: not known (Plex lists)
    }
}

enum AlbumSort: String, CaseIterable {
    case newest = "Newest", oldest = "Oldest", name = "A–Z", mostPlayed = "Most Played"

    func sorted(_ albums: [Album]) -> [Album] {
        switch self {
        case .newest: albums.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        case .oldest: albums.sorted { ($0.year ?? .max) < ($1.year ?? .max) }
        case .name: albums.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .mostPlayed: albums.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        }
    }
}
