import SwiftUI

/// Settings as tvOS draws it: a short list of kinds of setting, each opening its own page, and
/// every choice opening a page of its options.
struct SettingsView: View {
    @Environment(Account.self) private var account
    @AppStorage(CacheSize.key) private var gigabytes = CacheSize.standard

    var body: some View {
        NavigationStack {
            SettingsPage(nil) {
                SettingsGroup {
                    PageLink("Servers", icon: "server.rack", value: "\(account.allServers.count)") { ServersSettings() }
                    PageLink("Library", icon: "books.vertical") { LibrarySettings() }
                    PageLink("Playback", icon: "play.circle") { PlaybackSettings() }
                    PageLink("Cache", icon: "internaldrive", value: "\(gigabytes) GB") { CacheSettings() }
                }
            }
        }
    }
}

private struct ServersSettings: View {
    @Environment(Account.self) private var account
    @State private var adding = false

    var body: some View {
        @Bindable var account = account
        SettingsPage("Servers") {
            SettingsGroup(footer: "All connected servers appear together in one library. Hiding a server removes its music from your library without signing out.") {
                ForEach(account.allServers) { server in
                    PageLink(server.name, detail: server.detail + (server.kind == .subsonic && account.isOcto ? " · Octo" : ""),
                             value: account.refused.contains(server.key) ? "Sign-In Refused" : account.isHidden(server) ? "Hidden" : nil) { ServerPage(server: server) }
                }
                Button { adding = true } label: { Label("Add Server", systemImage: "plus") }
                    .buttonStyle(RowButtonStyle(selected: true))
            }
            if account.allServers.count > 1 {
                SettingsGroup(footer: "Choose which server plays when a song exists on multiple servers. Best Quality prefers lossless audio, then higher resolution or bitrate, then local servers. Likes sync to all copies.") {
                    Choice("Play Duplicates From", selection: $account.preferred,
                           options: [(nil, "Best Quality")] + account.allServers.map { ($0.key, $0.name) })
                }
            }
        }
        .fullScreenCover(isPresented: $adding) { SignInView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black) }
        // Any sign-in closes the screen, one that renews a server already listed too.
        .onChange(of: account.signIns) { adding = false }
    }
}

/// One server: what it is, and showing, hiding or signing out of it.
private struct ServerPage: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    let server: Account.Server
    @State private var confirmSignOut = false

    var body: some View {
        let hidden = account.isHidden(server)
        SettingsPage(server.name) {
            SettingsGroup {
                InfoRow(title: "Type", value: server.kindName + (server.kind == .subsonic && account.isOcto ? " · Octo" : ""))
                if server.kind == .subsonic { InfoRow(title: "Address", value: server.address) }
                if let plex = server.plex { InfoRow(title: "Library", value: plex.title) }
                if !server.user.isEmpty { InfoRow(title: "Signed In As", value: server.user) }
            }
            let refused = account.refused.contains(server.key)
            SettingsGroup(footer: refused ? "Sign-in was rejected, so this server's music is currently hidden. Groove retries on launch. If your password changed, add the server again."
                          : hidden ? "This server is hidden from your library." : "Hiding removes this server's music from your library without signing you out.") {
                Button(hidden ? "Show in Library" : "Hide from Library") { account.setHidden(server, !hidden) }
                    .buttonStyle(RowButtonStyle(selected: true))
                    .disabled(!hidden && account.shownServers.count < 2)
                Button { confirmSignOut = true } label: { Text("Sign Out").foregroundStyle(.red) }
                    .buttonStyle(RowButtonStyle(selected: true))
            }
        }
        .confirmationDialog("Sign out of \(server.name)?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { account.signOut(server); dismiss() }
        } message: {
            Text("Your hidden artists and pinned items won't be deleted.")
        }
    }
}

private struct LibrarySettings: View {
    @Environment(MyLibrary.self) private var library
    @Environment(Account.self) private var account
    @Environment(LibraryActions.self) private var actions
    @AppStorage(LibraryView.Section.startKey) private var start = LibraryView.Section.liked
    @AppStorage(AlbumOrder.key) private var albums = AlbumOrder.title
    @AppStorage(SongOrder.key) private var songs = SongOrder.title
    @AppStorage(HomeRow.offKey) private var rowsOff = ""
    @AppStorage("recentSearches") private var recentSearches = ""
    @AppStorage(WeeklyMixes.roundKey) private var mixesRound = 0
    @State private var refreshing = false
    /// The actions done on this visit, to say so on their rows.
    @State private var done: Set<String> = []
    @State private var confirmReset = false

    var body: some View {
        SettingsPage("Library") {
            SettingsGroup(footer: "Your library includes all music from your servers except artists you've removed. Liked songs and albums always remain visible, and Search includes everything.") {
                PageLink("Hidden Artists", value: library.hiddenArtistIds.isEmpty ? "None" : nil) { HiddenArtists() }
                PageLink("Pinned Items", value: "\(library.pins.count)") { PinnedItems() }
            }
            SettingsGroup(footer: "How the Library tab opens and orders your music.") {
                Choice("Library Opens On", selection: $start, options: LibraryView.Section.allCases.map { ($0, $0.rawValue) })
                Choice("Sort Albums By", selection: $albums, options: AlbumOrder.allCases.map { ($0, $0.rawValue) })
                Choice("Sort Songs By", selection: $songs, options: SongOrder.allCases.map { ($0, $0.rawValue) })
            }
            SettingsGroup(footer: "Choose which rows appear on Home.") {
                PageLink("Home Rows", value: "\(HomeRow.allCases.count - HomeRow.off(rowsOff).count) of \(HomeRow.allCases.count)") { HomeRows() }
            }
            SettingsGroup(footer: "Refresh Library reads everything again from all connected servers, and retries a server that rejected its sign-in. Made for You otherwise updates every Monday.") {
                ActionRow("Refresh Library", status: refreshing ? "Refreshing…" : done.contains("library") ? "Up to Date" : nil) {
                    guard !refreshing else { return }
                    refreshing = true
                    Task {
                        await account.refresh()
                        actions.refresh()
                        refreshing = false
                        done.insert("library")
                    }
                }
                ActionRow("Refresh Made for You", status: done.contains("mixes") ? "New Mixes on Home" : nil) {
                    WeeklyMixes.forget()
                    mixesRound += 1
                    done.insert("mixes")
                }
                ActionRow("Clear Recently Searched", status: recentSearches.isEmpty ? "Empty" : nil) { recentSearches = "" }
                Button { confirmReset = true } label: { Text("Reset Library").foregroundStyle(.red) }
                    .buttonStyle(RowButtonStyle(selected: true))
            }
        }
        .confirmationDialog("Reset your library?", isPresented: $confirmReset) {
            Button("Reset Library", role: .destructive) {
                library.showAllArtists()
                library.removeAllPins()
            }
        } message: {
            Text("Every hidden artist returns to your library and every pin is removed. Nothing on your servers changes.")
        }
    }
}

/// The artists removed from the library, each of which a click puts back.
private struct HiddenArtists: View {
    @Environment(Account.self) private var account
    @Environment(MyLibrary.self) private var library
    @State private var artists: [Artist]?
    @State private var error: String?

    var body: some View {
        let hidden = artists?.filter { !library.includes($0.id) } ?? []
        SettingsPage("Hidden Artists") {
            SettingsGroup(footer: "Artists you removed from your library. Select one to show it in your library again.") {
                if hidden.isEmpty {
                    InfoRow(title: error ?? (artists == nil ? "Loading…" : "No hidden artists"), value: "")
                }
                ForEach(hidden) { artist in
                    Button { library.toggle(artist.id) } label: {
                        HStack(spacing: 20) {
                            CoverImage(coverId: artist.coverArt, size: SongRow.cover, round: true)
                            Text(artist.name)
                            Spacer()
                            Text("Show in Library").opacity(0.6)
                        }
                    }
                    .buttonStyle(RowButtonStyle(selected: true))
                }
            }
            if !library.hiddenArtistIds.isEmpty {
                SettingsGroup { ActionRow("Show All Artists") { library.showAllArtists() } }
            }
        }
        .task {
            do { artists = try await account.client?.artists() ?? [] } catch { self.error = error.localizedDescription }
        }
    }
}

/// What is pinned to the top of Home; a click unpins.
private struct PinnedItems: View {
    @Environment(MyLibrary.self) private var library
    @State private var confirmRemoveAll = false

    var body: some View {
        SettingsPage("Pinned Items") {
            SettingsGroup(footer: "Pinned items appear at the top of Home. Select one to unpin it.") {
                if library.pins.isEmpty { InfoRow(title: "Nothing is pinned", value: "") }
                ForEach(library.pins) { pin in
                    Button { library.togglePin(pin) } label: {
                        HStack(spacing: 20) {
                            CoverImage(coverId: pin.coverArt, size: SongRow.cover, round: pin.kind == .artist)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pin.title).lineLimit(1)
                                if let subtitle = pin.subtitle { Text(subtitle).font(.rowDetail).opacity(0.6).lineLimit(1) }
                            }
                            Spacer()
                            Text("Unpin").opacity(0.6)
                        }
                    }
                    .buttonStyle(RowButtonStyle(selected: true))
                }
            }
            if !library.pins.isEmpty {
                SettingsGroup {
                    Button { confirmRemoveAll = true } label: { Text("Remove All Pins").foregroundStyle(.red) }
                        .buttonStyle(RowButtonStyle(selected: true))
                }
            }
        }
        .confirmationDialog("Remove all pins?", isPresented: $confirmRemoveAll) {
            Button("Remove All Pins", role: .destructive) { library.removeAllPins() }
        }
    }
}

/// Home's rows, each switched on or off with a click.
private struct HomeRows: View {
    @AppStorage(HomeRow.offKey) private var rowsOff = ""

    var body: some View {
        let off = HomeRow.off(rowsOff)
        SettingsPage("Home Rows") {
            SettingsGroup(footer: "A row also stays away while it has nothing to show.") {
                ForEach(HomeRow.allCases, id: \.self) { row in
                    ActionRow(row.rawValue, status: off.contains(row) ? "Off" : "On") {
                        rowsOff = off.symmetricDifference([row]).map(\.rawValue).sorted().joined(separator: ",")
                    }
                }
            }
        }
    }
}

private struct PlaybackSettings: View {
    @Environment(Playback.self) private var playback
    @AppStorage(LRCLib.offKey) private var lyricsOff = false

    var body: some View {
        @Bindable var playback = playback
        SettingsPage("Playback") {
            SettingsGroup(footer: "Songs on the same album always play gaplessly. FLAC and AIFF files start playing while downloading; Download Ahead preloads upcoming songs to prevent pauses on slower networks.") {
                Choice("Between Albums", selection: $playback.crossfadeSeconds,
                       options: [(0, "Gapless")] + [3, 6, 9, 12].map { ($0, "Crossfade \($0) s") })
                Choice("Download Ahead", selection: $playback.downloadAhead,
                       options: [(1, "Next Song"), (3, "Next 3 Songs"), (5, "Next 5 Songs"), (10, "Next 10 Songs")])
            }
            SettingsGroup(footer: "When your server doesn't have lyrics for a song, Groove looks them up on lrclib.net using its title, artist, album, and duration. No other listening data is sent.") {
                Choice("Lyrics from LRCLIB", selection: $lyricsOff, options: [(false, "On"), (true, "Off")])
            }
        }
    }
}

/// The songs and covers kept on the device: how much room they may take, how much they take
/// now, and clearing them.
private struct CacheSettings: View {
    @Environment(Playback.self) private var playback
    @AppStorage(CacheSize.key) private var gigabytes = CacheSize.standard
    @State private var songs: Int64?
    @State private var covers: Int64?

    var body: some View {
        SettingsPage("Cache") {
            SettingsGroup(footer: "Played songs and cover art are cached on this Apple TV for instant playback. When the cache fills up, the least recently played songs are removed first, while liked and pinned items are kept longest. tvOS may also clear cached files when storage is low.") {
                Choice("Cache Size", selection: $gigabytes, options: CacheSize.choices.map { ($0, "\($0) GB") })
                InfoRow(title: "Songs", value: songs.map(Self.size) ?? "")
                InfoRow(title: "Cover Art", value: covers.map(Self.size) ?? "")
            }
            SettingsGroup(footer: "The currently playing song and upcoming preloaded songs are kept.") {
                Button("Clear Cache") {
                    Task {
                        await TrackLoader.shared.clear(keeping: playback.keepIds)
                        CoverCache.shared.clearDisk()
                        await measure()
                    }
                }
                .buttonStyle(RowButtonStyle(selected: true))
            }
        }
        // On every showing (back from choosing a size too), and when the size changes.
        .task(id: gigabytes) {
            await TrackLoader.shared.trim(keeping: playback.keepIds)
            await measure()
        }
    }

    private func measure() async {
        songs = await TrackLoader.shared.usage()
        covers = CoverCache.shared.diskBytes
    }

    private static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, allowedUnits: [.mb, .gb], spellsOutZero: false)) }
}

// MARK: Parts

/// A centered column, as tvOS Settings draws it. The scroll view doesn't clip, so a focused row
/// can grow past the column without its corners being cut off.
private struct SettingsPage<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    init(_ title: String?, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                if let title { Text(title).font(.largeTitle.bold()).padding(.horizontal, 24) }
                content
            }
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
        }
        .scrollClipDisabled()
    }
}

private struct SettingsGroup<Rows: View>: View {
    var footer: String?
    @ViewBuilder let rows: Rows
    init(footer: String? = nil, @ViewBuilder rows: () -> Rows) { self.footer = footer; self.rows = rows() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 6) { rows }.font(.row)
            if let footer {
                Text(footer).font(.rowDetail).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 6)
            }
        }
    }
}

/// A row that opens a page: title (and a line under it), the current value, a chevron.
private struct PageLink<Destination: View>: View {
    let title: String
    var icon: String?
    var detail: String?
    var value: String?
    @ViewBuilder let destination: () -> Destination

    init(_ title: String, icon: String? = nil, detail: String? = nil, value: String? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title; self.icon = icon; self.detail = detail; self.value = value; self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 20) {
                if let icon { Image(systemName: icon).frame(width: 40) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    if let detail { Text(detail).font(.rowDetail).opacity(0.6) }
                }
                Spacer()
                if let value { Text(value).opacity(0.6) }
                Image(systemName: "chevron.right").font(.callout.bold()).opacity(0.4)
            }
        }
        .buttonStyle(RowButtonStyle(selected: true))
    }
}

/// Something to read, not change. It takes focus like any row (as tvOS's own Settings does): a
/// page with nothing to focus leaves focus on the tab bar, where Menu leaves Groove.
private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        Button {} label: {
            HStack {
                Text(title)
                Spacer()
                Text(value).opacity(0.6).lineLimit(1)
            }
        }
        .buttonStyle(RowButtonStyle(selected: true))
    }
}

/// A row that does something at once; `status` says on the right what came of it.
private struct ActionRow: View {
    let title: String
    var status: String?
    let action: () -> Void

    init(_ title: String, status: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.status = status; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let status { Text(status).opacity(0.6) }
            }
        }
        .buttonStyle(RowButtonStyle(selected: true))
    }
}

/// A setting with a few options: its row shows the current one and opens a page to pick another.
private struct Choice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]

    init(_ title: String, selection: Binding<Value>, options: [(Value, String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        PageLink(title, value: options.first { $0.0 == selection }?.1) { Options(title: title, selection: $selection, options: options) }
    }

    private struct Options: View {
        let title: String
        @Binding var selection: Value
        let options: [(Value, String)]
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            SettingsPage(title) {
                SettingsGroup {
                    ForEach(options.indices, id: \.self) { i in
                        Button { selection = options[i].0; dismiss() } label: {
                            HStack {
                                Text(options[i].1)
                                Spacer()
                                if options[i].0 == selection { Image(systemName: "checkmark").font(.callout.bold()) }
                            }
                        }
                        .buttonStyle(RowButtonStyle(selected: true))
                    }
                }
            }
        }
    }
}
