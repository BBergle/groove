import Foundation
import Observation

/// The signed-in server. Address and username live in UserDefaults, the password in the Keychain.
@MainActor @Observable
final class Account {
    private(set) var client: SubsonicClient?
    private(set) var profile: ServerProfile?
    private(set) var restoring = true

    var isOcto: Bool { profile?.isOcto ?? false }
    var serverAddress: String { defaults.string(forKey: Keys.address) ?? "http://192.168.0.103:4533" }
    var username: String { defaults.string(forKey: Keys.user) ?? "" }

    private let defaults = UserDefaults.standard
    private enum Keys { static let address = "server.address", user = "server.user" }

    /// Signs in; throws the server's error (wrong password, unreachable) for the sign-in screen.
    func signIn(address: String, user: String, password: String) async throws {
        guard let url = Self.parse(address) else { throw SignInError.badAddress }
        let candidate = makeClient(url: url, user: user, password: password)
        let profile = try await candidate.profile()
        defaults.set(address, forKey: Keys.address)
        defaults.set(user, forKey: Keys.user)
        KeychainItem(account: user).save(password)
        self.profile = profile
        self.client = candidate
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
        #endif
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

    private static func rejected(_ error: Error) -> Bool { (error as? SubsonicError) == .wrongPassword }

    /// "192.168.0.103:4533" or a full address; http:// when no scheme is typed.
    static func parse(_ typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = text.contains("://") ? text : "http://" + text
        guard let url = URL(string: full), url.host() != nil else { return nil }
        return url
    }

    func signOut() {
        if let user = defaults.string(forKey: Keys.user) { KeychainItem(account: user).delete() }
        defaults.removeObject(forKey: Keys.user)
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
