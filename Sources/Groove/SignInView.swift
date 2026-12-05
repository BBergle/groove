import SwiftUI

struct SignInView: View {
    @Environment(Account.self) private var account
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        VStack(spacing: 32) {
            Text("Groove").font(.system(size: 96, weight: .bold))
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
        .onAppear {
            if address.isEmpty { address = account.serverAddress }
            if user.isEmpty { user = account.username }
        }
    }

    private func submit() async {
        working = true
        defer { working = false }
        do {
            try await account.signIn(address: address, user: user, password: password)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
