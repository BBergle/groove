import SwiftUI

struct SignInView: View {
    @Environment(Account.self) private var account
    @State private var kind = Kind.navidrome
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false
    /// Starts on the kind of server, so Plex is one click away.
    @FocusState private var focus: Kind?

    enum Kind: String, CaseIterable { case navidrome = "Navidrome", plex = "Plex" }

    var body: some View {
        VStack(spacing: 32) {
            Text("Groove").font(.system(size: 96, weight: .bold))
            HStack(spacing: 16) {
                ForEach(Kind.allCases, id: \.self) { choice in
                    Button(choice.rawValue) { kind = choice }
                        .buttonStyle(ChipStyle(selected: choice == kind))
                        .focused($focus, equals: choice)
                }
            }
            .focusSection()
            .defaultFocus($focus, kind, priority: .userInitiated)
            switch kind {
            case .navidrome: navidrome
            case .plex: PlexSignIn()
            }
        }
    }

    private var navidrome: some View {
        VStack(spacing: 32) {
            Text("Sign in to your Navidrome or Octo server").foregroundStyle(.secondary)
            VStack(spacing: 16) {
                TextField("Server address", text: $address)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                TextField("Username", text: $user)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            }
            .frame(width: 900)
            Button(working ? "Signing in…" : "Sign In") { Task { await submit() } }
                .disabled(working || address.isEmpty || user.isEmpty || password.isEmpty)
            if let error { Text(error).foregroundStyle(.red).multilineTextAlignment(.center).frame(width: 900) }
        }
    }

    private func submit() async {
        working = true
        error = nil
        defer { working = false }
        do {
            try await account.signIn(address: address, user: user, password: password)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Plex's own way in for a TV: a short code typed at plex.tv/link on a phone or computer, so no
/// password is ever typed here. Then the account's music libraries that answer from here; one
/// is used at once, several are offered.
private struct PlexSignIn: View {
    @Environment(Account.self) private var account
    @State private var pin: PlexTV.Pin?
    @State private var linked: (user: String, token: String)?
    @State private var choices: [PlexLibrary] = []
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 24) {
            if let error {
                Text(error).foregroundStyle(.red).multilineTextAlignment(.center).frame(width: 900)
                Button("Try Again") { self.error = nil; pin = nil; attempt += 1 }
            } else if !choices.isEmpty {
                Text("Choose a music library").foregroundStyle(.secondary)
                VStack(spacing: 10) {
                    ForEach(choices) { library in
                        Button { Task { await use(library) } } label: {
                            HStack {
                                Text(library.title)
                                Spacer()
                                Text(library.serverName).opacity(0.6)
                            }
                        }
                        .buttonStyle(RowButtonStyle(selected: true))
                    }
                }
                .frame(width: 900)
            } else if let pin, linked == nil {
                Text("On your phone or computer, go to").foregroundStyle(.secondary)
                Text("plex.tv/link").font(.title2.bold())
                Text("and enter this code").foregroundStyle(.secondary)
                Text(pin.code).font(.system(size: 120, weight: .bold, design: .monospaced)).tracking(20)
            } else {
                ProgressView()
            }
        }
        .task(id: attempt) { await link() }
    }

    private func link() async {
        do {
            // A code lasts a while; a fresh one replaces it every 10 minutes until it's used.
            var token: String?
            while token == nil {
                let fresh = try await PlexTV.newPin()
                pin = fresh
                for _ in 0..<300 where token == nil {
                    try await Task.sleep(for: .seconds(2))
                    token = try await PlexTV.token(for: fresh)
                }
            }
            guard let token else { return }
            let user = try await PlexTV.username(token: token)
            linked = (user, token)
            let found = try await PlexTV.libraries(token: token)
            if found.count == 1 { return await use(found[0]) }
            if found.isEmpty { error = "None of your Plex servers has a music library that answers from this Apple TV." }
            choices = found
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func use(_ library: PlexLibrary) async {
        guard let linked else { return }
        do {
            try await account.signIn(plex: library, user: linked.user, accountToken: linked.token)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
