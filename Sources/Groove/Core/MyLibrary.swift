import Foundation
import Observation

/// Your library: everything on the server, minus the artists you hid with Remove from Library.
/// Liking an album keeps it in your library even when its artist is hidden, and Liked Songs keeps
/// every song you like. The same rule holds on every kind of server; none of them knows which
/// artists are whose. Search always covers the whole server.
/// Pins (songs, albums, artists, playlists) head the Home page.
/// Kept per server (ids are the server's), on the device and in iCloud so other Apple devices share it.
@MainActor @Observable
final class MyLibrary {
    private(set) var hiddenArtistIds: Set<String> = []
    /// Newest first.
    private(set) var pins: [Pin] = []
    /// Which server's library: set on sign-in.
    var server: String? { didSet { load() } }

    private let cloud = NSUbiquitousKeyValueStore.default
    private var key: String? { server.map { "hiddenArtists " + $0 } }
    private var pinsKey: String? { server.map { "pins " + $0 } }

    init() {
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: cloud, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
        cloud.synchronize()
    }

    /// Whether things by this artist belong in your library.
    func includes(_ artistId: String?) -> Bool { Self.includes(artistId, hidden: hiddenArtistIds) }
    func includes(_ album: Album) -> Bool { Self.includes(album, hidden: hiddenArtistIds) }

    /// An artist on several servers has an id per copy ("a|b"); hiding them hides every copy.
    nonisolated static func includes(_ artistId: String?, hidden: Set<String>) -> Bool {
        guard let artistId else { return true }
        return !artistId.split(separator: "|").contains { hidden.contains(String($0)) }
    }
    nonisolated static func includes(_ album: Album, hidden: Set<String>) -> Bool {
        album.starred != nil || includes(album.artistId, hidden: hidden)
    }

    func toggle(_ artistId: String) {
        let copies = artistId.split(separator: "|").map(String.init)
        if includes(artistId) { hiddenArtistIds.formUnion(copies) } else { hiddenArtistIds.subtract(copies) }
        save()
    }

    func isPinned(_ pin: Pin) -> Bool { pins.contains { $0.id == pin.id } }

    func togglePin(_ pin: Pin) {
        if isPinned(pin) { pins.removeAll { $0.id == pin.id } } else { pins.insert(pin, at: 0) }
        savePins()
    }

    /// Every artist you hid is back in your library.
    func showAllArtists() {
        hiddenArtistIds = []
        save()
    }

    func removeAllPins() {
        pins = []
        savePins()
    }

    private func savePins() {
        guard let pinsKey, let data = try? JSONEncoder().encode(pins) else { return }
        UserDefaults.standard.set(data, forKey: pinsKey)
        cloud.set(data, forKey: pinsKey)
    }

    // iCloud wins once it has a value, so removing something on one device sticks on the others.
    private func load() {
        guard let key, let pinsKey else { hiddenArtistIds = []; pins = []; return }
        let local = UserDefaults.standard.stringArray(forKey: key) ?? []
        hiddenArtistIds = Set(cloud.array(forKey: key) as? [String] ?? local)
        let data = cloud.data(forKey: pinsKey) ?? UserDefaults.standard.data(forKey: pinsKey)
        pins = data.flatMap { try? JSONDecoder().decode([Pin].self, from: $0) } ?? []
    }

    private func save() {
        guard let key else { return }
        let list = hiddenArtistIds.sorted()
        UserDefaults.standard.set(list, forKey: key)
        cloud.set(list, forKey: key)
    }
}
