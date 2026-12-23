import Foundation
import Combine

/// Cached album grid. Grouping thousands of Apple Music tracks is real work,
/// so it always runs on a background task; the store publishes the finished
/// result on the main actor and coalesces bursts of library updates.
@MainActor
final class AlbumStore: ObservableObject {
    @Published private(set) var all: [Album] = []

    private var local: [Track] = []
    private var apple: [Track] = []
    private var generation = 0
    private var running = false
    private var queued = false

    func rebuild(local: [Track], apple: [Track]) {
        self.local = local
        self.apple = apple
        generation += 1
        if running {
            queued = true
            return
        }
        start()
    }

    private func start() {
        running = true
        queued = false
        let gen = generation
        let local = self.local
        let apple = self.apple
        Task.detached(priority: .utility) {
            let built = Self.build(local: local, apple: apple)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.running = false
                if gen == self.generation {
                    self.all = built
                }
                if self.queued || gen != self.generation {
                    self.queued = false
                    self.start()
                }
            }
        }
    }

    private nonisolated static func build(local: [Track], apple: [Track]) -> [Album] {
        var tracks = local
        let localIdentities = Set(tracks.map { $0.identity })
        for track in apple where !localIdentities.contains(track.identity) {
            tracks.append(track)
        }
        // An "album" needs an actual album tag. The Default playlist and
        // untagged files must never show up here.
        let grouped = Album.group(tracks.filter {
            !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
        return grouped.filter { album in
            let title = album.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return !title.isEmpty
                && title.localizedCaseInsensitiveCompare("Default") != .orderedSame
                && title.localizedCaseInsensitiveCompare("Без альбома") != .orderedSame
        }
    }
}
