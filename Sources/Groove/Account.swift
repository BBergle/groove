import Foundation
import Observation

/// The servers Groove is signed in to: any number of Navidrome (Subsonic) servers and Plex music
/// libraries, joined into one library by `MergedServer`. The list, with passwords and tokens,
/// lives in the Keychain; which servers are hidden and which copy to prefer, in UserDefaults.
@MainActor @Observable
final class Account {
    struct Server: Codable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable { case subsonic, plex }
        var kind: Kind
        /// Tags this server's ids in the joined library; empty for the library's first server.
        var tag: String
        var address = ""
        var user = ""
        var password = ""
        var plex: PlexLibrary?
        /// The Plex account's own token, to find the server again when its address changes.
        var plexAccountToken: String?

        var id: String { key }
        var key: String { client?.key ?? address }
        // ponytail: two Navidrome servers share the name; Settings tells them apart by address.
        var name: String {
            guard let plex else { return "Navidrome" }
            return plex.title == "Music" ? plex.serverName : plex.serverName + " · " + plex.title
        }
        /// Under the name in Settings: where it is and who's signed in.
        var detail: String {
            [kind == .plex ? "Plex" : Account.parse(address)?.host() ?? address, user].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        var kindName: String { kind == .plex ? "Plex" : "Navidrome" }

        var client: (any MusicServer)? {
            switch kind {
            case .plex: plex.map { PlexClient(library: $0) }
            case .subsonic: Account.parse(address).map { SubsonicClient(baseURL: $0, username: user, password: password) }
            }
        }
    }

    private(set) var servers: [Server] = []
    private var profiles: [String: ServerProfile] = [:]
    private(set) var restoring = true
    /// Bumped on every change to the servers, so the app hands the new library around.
    private(set) var revision = 0
    /// Bumped by each sign-in that worked, a server already listed signing in again too.
    private(set) var signIns = 0
    /// Servers that refused the saved sign-in at launch, by key. They stay saved (a proxy in front
    /// of a server can answer 401 for a moment) but out of the library until the next launch or
    /// sign-in.
    private(set) var refused: Set<String> = []
    private(set) var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: Keys.hidden) ?? [])
    /// The server whose copy plays when a song is on several, by key; nil: the best quality.
    var preferred: String? = UserDefaults.standard.string(forKey: Keys.preferred) {
        didSet { defaults.set(preferred, forKey: Keys.preferred); revision += 1 }
    }
    #if DEBUG
    /// A server for this run only (GROOVE_TEST_PLEX), never saved.
    private var testServer: Server?
    #endif

    /// Everything, as one server. Nil when signed in nowhere.
    var client: (any MusicServer)? { merged(only: nil) }

    /// The Library page's choice: one server's music, by key, or nil for every shown server.
    var libraryServer: String? = UserDefaults.standard.string(forKey: Keys.libraryServer) {
        didSet { defaults.set(libraryServer, forKey: Keys.libraryServer) }
    }
    /// The servers shown in Groove, for the Library's choice.
    var shownServers: [Server] { allServers.filter { !hidden.contains($0.key) && !refused.contains($0.key) } }
    /// What the Library page lists: one server's music when one is chosen (and still shown).
    var libraryClient: (any MusicServer)? {
        merged(only: shownServers.contains { $0.key == libraryServer } ? libraryServer : nil)
    }

    /// The servers as one; `only` keeps the lists to that server (the rest still play their songs).
    private func merged(only: String?) -> (any MusicServer)? {
        let all = allServers.filter { !refused.contains($0.key) }
        guard !all.isEmpty else { return nil }
        let members = all.compactMap { server -> MergedServer.Member? in
            guard let client = server.client else { return nil }
            let key = client.key  // the server's key, without making its client again for each use
            return MergedServer.Member(tag: server.tag, name: server.name, client: client, profile: profiles[key],
                                       hidden: hidden.contains(key) || (only != nil && only != key),
                                       local: MergedServer.isLocal(server.plex?.url ?? Account.parse(server.address)))
        }
        return MergedServer(members: members, preferred: preferred)
    }

    /// The first server's profile (Octo extensions, version).
    var profile: ServerProfile? { allServers.first { !refused.contains($0.key) }.flatMap { profiles[$0.key] } }
    var isOcto: Bool { profile?.isOcto ?? false }
    /// Names "your library" (hidden artists, pins): the first server the library was made with.
    var libraryKey: String? { client == nil ? nil : defaults.string(forKey: Keys.library) }

    /// Every server signed in, for Settings (with the test server in debug runs).
    var allServers: [Server] {
        #if DEBUG
        if let testServer { return servers + [testServer] }
        #endif
        return servers
    }

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let hidden = "servers.hidden", preferred = "servers.prefer", library = "library.key", libraryServer = "library.server"
        // Before several servers: one server, its address and user in UserDefaults.
        static let oldAddress = "server.address", oldUser = "server.user", oldKind = "server.kind"
    }
    private static let saved = KeychainItem(account: "servers")

    /// Adds a Navidrome server; throws the server's error (wrong password, unreachable) for the sign-in screen.
    func signIn(address: String, user: String, password: String) async throws {
        guard Self.parse(address) != nil else { throw SignInError.badAddress }
        try await add(Server(kind: .subsonic, tag: "", address: address, user: user, password: password))
    }

    /// Adds a Plex music library found through plex.tv (see `PlexSignIn`).
    func signIn(plex library: PlexLibrary, user: String, accountToken: String) async throws {
        try await add(Server(kind: .plex, tag: "", user: user, plex: library, plexAccountToken: accountToken))
    }

    private func add(_ new: Server) async throws {
        guard let client = new.client else { throw SignInError.badAddress }
        let profile = try await client.profile()
        var server = new
        if let same = servers.firstIndex(where: { $0.key == server.key }) {  // signing in again: same place in the list
            server.tag = servers[same].tag
            servers[same] = server
        } else {
            if servers.isEmpty { defaults.set(server.key, forKey: Keys.library) }
            server.tag = servers.isEmpty ? "" : MergedServer.tag(for: server.key)
            servers.append(server)
        }
        profiles[server.key] = profile
        refused.remove(server.key)
        signIns += 1
        save()
    }

    func signOut(_ server: Server) {
        #if DEBUG
        if testServer?.key == server.key { testServer = nil }
        #endif
        servers.removeAll { $0.key == server.key }
        refused.remove(server.key)
        setHidden(server, false)
        if preferred == server.key { preferred = nil }
        save()
    }

    func isHidden(_ server: Server) -> Bool { hidden.contains(server.key) }

    /// Hides a server's music from Groove, or shows it again. The last one shown stays shown.
    func setHidden(_ server: Server, _ hide: Bool) {
        if hide, allServers.filter({ !hidden.contains($0.key) && $0.key != server.key }).isEmpty { return }
        if hide { hidden.insert(server.key) } else { hidden.remove(server.key) }
        defaults.set(Array(hidden), forKey: Keys.hidden)
        revision += 1
    }

    @discardableResult
    private func save() -> Bool {
        revision += 1
        guard let data = try? JSONEncoder().encode(servers) else { return false }
        return Self.saved.save(String(decoding: data, as: UTF8.self))
    }

    /// Signs back in on launch from what was saved. Offline is fine: a server is kept and its
    /// profile is read again the next time this runs. A server that refuses the saved sign-in is
    /// kept too, out of the library for now: see `refused`.
    func restore() async {
        defer { restoring = false }
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        // scripts/sim-signin.sh hands a sign-in to a simulator build (the tvOS keyboard can't paste).
        if let user = env["GROOVE_SIGNIN_USER"], let password = env["GROOVE_SIGNIN_PASSWORD"], let address = env["GROOVE_SIGNIN_ADDRESS"], !password.isEmpty {
            try? await signIn(address: address, user: user, password: password)
        }
        #endif
        if let text = Self.saved.read(), let list = try? JSONDecoder().decode([Server].self, from: Data(text.utf8)) {
            servers = list
        } else {
            let (list, old) = migrated()
            servers = list
            if let first = servers.first { defaults.set(first.key, forKey: Keys.library) }
            if save() { old?.delete(); [Keys.oldUser, Keys.oldKind].forEach(defaults.removeObject) }
        }
        #if DEBUG
        // GROOVE_TEST_PLEX=<server address>/<music section>: a Plex server that lets this network
        // in without a token, joined to the saved servers for this run.
        if let typed = env["GROOVE_TEST_PLEX"], let url = URL(string: typed) {
            let library = PlexLibrary(serverName: "Plex", machineId: "test", url: url.deletingLastPathComponent(),
                                      token: "", section: url.lastPathComponent, title: "Music")
            testServer = Server(kind: .plex, tag: servers.isEmpty ? "" : "test", plex: library)
        }
        #endif
        await checkServers()
        save()
    }

    /// Asks every server again, one that refused the sign-in too, and has every list read afresh
    /// (Settings → Library → Refresh Library).
    func refresh() async {
        await checkServers()
        save()
    }

    /// Reads each server's profile; notes the ones that refuse the sign-in, and where a Plex
    /// library has moved to.
    private func checkServers() async {
        let checked = await withTaskGroup(of: (String, Result<ServerProfile, Error>, Server?).self) { group in
            for server in allServers {
                group.addTask { await Self.check(server) }
            }
            var all: [(String, Result<ServerProfile, Error>, Server?)] = []
            for await answer in group { all.append(answer) }
            return all
        }
        for (key, result, moved) in checked {
            switch result {
            case .success(let profile):
                profiles[key] = profile
                refused.remove(key)
            case .failure(let error) where (error as? SubsonicError) == .wrongPassword: refused.insert(key)
            case .failure: break
            }
            if let moved, let at = servers.firstIndex(where: { $0.key == key }) { servers[at] = moved }
        }
    }

    /// The server's profile; for a Plex library that moved, where it is now.
    private nonisolated static func check(_ server: Server) async -> (String, Result<ServerProfile, Error>, Server?) {
        guard let client = server.client else { return (server.key, .failure(SignInError.badAddress), nil) }
        let result = await Result { try await client.profile() }
        guard case .failure(let error) = result, (error as? SubsonicError) != .wrongPassword,
              let token = server.plexAccountToken, let plex = server.plex,
              let found = try? await PlexTV.libraries(token: token).first(where: { $0.id == plex.id }) else {
            return (server.key, result, nil)
        }
        var moved = server
        moved.plex = found
        guard let profile = try? await PlexClient(library: found).profile() else { return (server.key, result, nil) }
        return (server.key, .success(profile), moved)
    }

    /// The single server saved before Groove joined several, and its old Keychain item (deleted
    /// once the list is saved).
    private func migrated() -> ([Server], KeychainItem?) {
        if defaults.string(forKey: Keys.oldKind) == "plex" {
            struct Old: Decodable { var library: PlexLibrary; var accountToken: String }
            let item = KeychainItem(account: "plex.library")
            guard let text = item.read(), let old = try? JSONDecoder().decode(Old.self, from: Data(text.utf8)) else { return ([], nil) }
            return ([Server(kind: .plex, tag: "", user: defaults.string(forKey: Keys.oldUser) ?? "", plex: old.library, plexAccountToken: old.accountToken)], item)
        }
        guard let address = defaults.string(forKey: Keys.oldAddress), let user = defaults.string(forKey: Keys.oldUser) else { return ([], nil) }
        let item = KeychainItem(account: user)
        guard let password = item.read() else { return ([], nil) }
        return ([Server(kind: .subsonic, tag: "", address: address, user: user, password: password)], item)
    }

    /// "192.168.1.10:4533" or a full address; http:// when no scheme is typed.
    nonisolated static func parse(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = text.contains("://") ? text : "http://" + text
        guard let url = URL(string: full), url.host() != nil else { return nil }
        return url
    }
}

enum SignInError: LocalizedError {
    case badAddress
    var errorDescription: String? { "That doesn't look like a server address." }
}
