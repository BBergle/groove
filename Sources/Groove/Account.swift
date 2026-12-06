import Foundation
import Observation

/// The signed-in server: Navidrome (or any Subsonic server) or a Plex music library. What is
/// shown (address or server name, username) lives in UserDefaults; passwords and tokens in the Keychain.
@MainActor @Observable
final class Account {
    private(set) var client: (any MusicServer)?
    private(set) var profile: ServerProfile?
    private(set) var restoring = true

    var isOcto: Bool { profile?.isOcto ?? false }
    var serverAddress: String { defaults.string(forKey: Keys.address) ?? "" }
    var username: String { defaults.string(forKey: Keys.user) ?? "" }

    private let defaults = UserDefaults.standard
    private enum Keys { static let address = "server.address", user = "server.user", kind = "server.kind" }
    /// The Keychain item holding the Plex library and the account's token.
    private static let plexItem = KeychainItem(account: "plex.library")

    private struct PlexSaved: Codable {
        var library: PlexLibrary
        /// The Plex account's own token, to find the server again when its address changes.
        var accountToken: String
    }

    /// Signs in; throws the server's error (wrong password, unreachable) for the sign-in screen.
    func signIn(address: String, user: String, password: String) async throws {
        guard let url = Self.parse(address) else { throw SignInError.badAddress }
        let candidate = makeClient(url: url, user: user, password: password)
        let profile = try await candidate.profile()
        defaults.set(address, forKey: Keys.address)
        defaults.set(user, forKey: Keys.user)
        defaults.removeObject(forKey: Keys.kind)
        KeychainItem(account: user).save(password)
        self.profile = profile
        self.client = candidate
    }

    /// Signs in to a Plex music library found through plex.tv (see `PlexSignIn`).
    func signIn(plex library: PlexLibrary, user: String, accountToken: String) async throws {
        let candidate = PlexClient(library: library)
        let profile = try await candidate.profile()
        try save(PlexSaved(library: library, accountToken: accountToken), user: user)
        self.profile = profile
        self.client = candidate
    }

    private func save(_ plex: PlexSaved, user: String) throws {
        Self.plexItem.save(String(decoding: try JSONEncoder().encode(plex), as: UTF8.self))
        defaults.set(plex.library.serverName, forKey: Keys.address)
        defaults.set(user, forKey: Keys.user)
        defaults.set("plex", forKey: Keys.kind)
    }

    /// Signs back in on launch from what was saved. Offline is fine: the client is kept and the
    /// profile is read again the next time this runs.
    func restore() async {
        defer { restoring = false }
        #if DEBUG
        // scripts/sim-signin.sh hands a sign-in to a simulator build (the tvOS keyboard can't paste).
        let env = ProcessInfo.processInfo.environment
        if let user = env["GROOVE_SIGNIN_USER"], let password = env["GROOVE_SIGNIN_PASSWORD"], !password.isEmpty {
            try? await signIn(address: env["GROOVE_SIGNIN_ADDRESS"] ?? serverAddress, user: user, password: password)
            if client != nil { return }
        }
        // GROOVE_TEST_PLEX=<server address>/<music section>: a Plex server that lets this network
        // in without a token. Not saved, so the simulator's own sign-in stays.
        if let typed = env["GROOVE_TEST_PLEX"], let url = URL(string: typed) {
            let library = PlexLibrary(serverName: "Plex", machineId: "test", url: url.deletingLastPathComponent(),
                                      token: "", section: url.lastPathComponent, title: "Music")
            client = PlexClient(library: library)
            profile = try? await client?.profile()
            return
        }
        #endif
        if defaults.string(forKey: Keys.kind) == "plex" { return await restorePlex() }
        guard client == nil, let address = defaults.string(forKey: Keys.address),
              let url = Self.parse(address), let user = defaults.string(forKey: Keys.user),
              let password = KeychainItem(account: user).read() else { return }
        let saved = makeClient(url: url, user: user, password: password)
        do {
            profile = try await saved.profile()
            client = saved
        } catch where Self.rejected(error) {
            signOut()  // the server answered and refused the saved password
        } catch {
            client = saved  // unreachable for now: stay signed in
        }
    }

    private func restorePlex() async {
        guard let text = Self.plexItem.read(), var saved = try? JSONDecoder().decode(PlexSaved.self, from: Data(text.utf8)) else {
            return signOut()
        }
        let user = username
        do {
            profile = try await PlexClient(library: saved.library).profile()
        } catch where Self.rejected(error) {
            return signOut()
        } catch {
            // Unreachable at the saved address: ask plex.tv where the server is now.
            let moved = try? await PlexTV.libraries(token: saved.accountToken).first { $0.id == saved.library.id }
            if let moved, let found = try? await PlexClient(library: moved).profile() {
                saved.library = moved
                profile = found
                try? save(saved, user: user)
            }
        }
        client = PlexClient(library: saved.library)  // offline is fine, as for Navidrome
    }

    private static func rejected(_ error: Error) -> Bool { (error as? SubsonicError) == .wrongPassword }

    /// "192.168.1.10:4533" or a full address; http:// when no scheme is typed.
    static func parse(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = text.contains("://") ? text : "http://" + text
        guard let url = URL(string: full), url.host() != nil else { return nil }
        return url
    }

    func signOut() {
        if let user = defaults.string(forKey: Keys.user) { KeychainItem(account: user).delete() }
        Self.plexItem.delete()
        defaults.removeObject(forKey: Keys.user)
        if defaults.string(forKey: Keys.kind) == "plex" { defaults.removeObject(forKey: Keys.address) }
        defaults.removeObject(forKey: Keys.kind)
        client = nil
        profile = nil
    }

    private func makeClient(url: URL, user: String, password: String) -> SubsonicClient {
        SubsonicClient(baseURL: url, username: user, password: password)
    }
}

enum SignInError: LocalizedError {
    case badAddress
    var errorDescription: String? { "That doesn't look like a server address." }
}
