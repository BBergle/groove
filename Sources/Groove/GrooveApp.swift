import SwiftUI

@main
struct GrooveApp: App {
    @State private var account = Account()
    @State private var playback = Playback()
    @State private var actions = LibraryActions()
    @State private var library = MyLibrary()

    var body: some Scene {
        WindowGroup {
            Group {
                if account.client != nil {
                    RootView()
                } else if account.restoring {
                    ProgressView()
                } else {
                    SignInView()
                }
            }
            .environment(account)
            .environment(playback)
            .environment(actions)
            .environment(library)
            .task { await account.restore() }
            .onChange(of: account.client == nil, initial: true) { _, signedOut in
                playback.client = account.client
                actions.client = account.client
                library.server = account.client?.baseURL.absoluteString
                if signedOut { playback.stop() }
            }
        }
    }
}
