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
            .onChange(of: account.revision, initial: true) {
                playback.client = account.client
                actions.client = account.client
                library.server = account.libraryKey
                if account.client == nil { playback.stop() }
            }
        }
    }
}
