import Foundation
import SwiftUI
import Combine

enum PlaylistSelection: Hashable {
    case apple
    case local(UUID)
}

/// Publishes only the playback head (a few times per second).
/// Views that show progress/lyrics observe this directly, so ticks never
/// re-render the rest of the app.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var position: TimeInterval = 0
}

@MainActor
final class AppState: ObservableObject {
    let library = Library()
    let clock = PlaybackClock()
    let player: PlayerEngine
    let apple: AppleMusicService
    let lyrics = LyricsStore()
    let presets = EQPresetStore()

    @Published var page = 0
    @Published var drawerOpen = false
    @Published var selection: PlaylistSelection = .local(Library.defaultPlaylistID)
    @Published var selectedAlbum: Album?

    @Published var showEQ = false
    @Published var showTags = false
    @Published var showSettings = false
    @Published var showLyrics = false
    @Published var showTempoPitch = false
    @Published var showPlayerMenu = false

    @Published var tagTrack: Track?
    @Published var lyricsTrack: Track?

    @Published var source: TrackSource = .local
    @Published var activeLyrics: LyricsDoc?
    @Published var lyricsOffset: Double = 0

    /// Pause when the device volume drops to zero and resume when it is raised.
    @Published var pauseOnZeroVolume: Bool = {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "pauseOnZeroVolume") == nil { return true }
        return defaults.bool(forKey: "pauseOnZeroVolume")
    }() {
        didSet { UserDefaults.standard.set(pauseOnZeroVolume, forKey: "pauseOnZeroVolume") }
    }

    @Published var promax: Bool = UserDefaults.standard.object(forKey: "promax") as? Bool ?? true {
        didSet { UserDefaults.standard.set(promax, forKey: "promax") }
    }

    @Published var columns: Int = {
        let stored = UserDefaults.standard.integer(forKey: "columns")
        return stored == 0 ? 2 : max(1, min(4, stored))
    }() {
        didSet { UserDefaults.standard.set(columns, forKey: "columns") }
    }

    private var bag = Set<AnyCancellable>()
    private var albumsCache: [Album] = []
    private var pausedByZero = false

    init() {
        player = PlayerEngine()
        apple = AppleMusicService()

        // Forward only the state the visible UI really renders, and only when
        // it actually changed. Forwarding `apple.objectWillChange` made every
        // Apple Music poll tick invalidate the complete page tree.
        let forwarded: [AnyPublisher<Void, Never>] = [
            player.$current.map { $0?.id }.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$isPlaying.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$duration.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$shuffle.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$repeatMode.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$nowPlaying.map { $0?.id }.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$isPlaying.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$duration.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$authorized.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$loading.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$tracks.map { $0.map(\.id) }.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            presets.$presets.map { $0.map(\.id) }.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(forwarded)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)

        library.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rebuildAlbums()
                self.objectWillChange.send()
            }
            .store(in: &bag)

        apple.$tracks
            .map { $0.map(\.id) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rebuildAlbums()
                self.objectWillChange.send()
            }
            .store(in: &bag)

        player.$current
            .compactMap { $0 }
            .sink { [weak self] track in
                guard let self, self.source == .local else { return }
                self.handleCurrentChange(track)
            }
            .store(in: &bag)

        apple.$nowPlaying
            .compactMap { $0 }
            .sink { [weak self] track in
                guard let self, self.source == .appleMusic else { return }
                self.handleCurrentChange(track)
            }
            .store(in: &bag)

        // Lyrics auto-search calls `objectWillChange` on LyricsStore a lot;
        // never forward that. The resolved document is stored in activeLyrics.

        player.onPosition = { [weak self] time in
            guard let self, self.source == .local else { return }
            if abs(self.clock.position - time) > 0.001 { self.clock.position = time }
        }
        apple.onPosition = { [weak self] time in
            guard let self, self.source == .appleMusic else { return }
            if abs(self.clock.position - time) > 0.001 { self.clock.position = time }
        }

        SystemVolumeController.shared.onChange = { [weak self] volume in
            self?.handleSystemVolume(volume)
        }

        rebuildAlbums()
    }

    // MARK: - System volume

    private func handleSystemVolume(_ volume: Float) {
        if volume <= 0.001 {
            guard pauseOnZeroVolume, isPlaying else { return }
            pausedByZero = true
            rawTogglePlayPause()
        } else if pausedByZero {
            pausedByZero = false
            if pauseOnZeroVolume, !isPlaying {
                rawTogglePlayPause()
            }
        }
    }

    // MARK: - Unified player

    var current: Track? {
        source == .local ? player.current : apple.nowPlaying
    }

    var isPlaying: Bool {
        source == .local ? player.isPlaying : apple.isPlaying
    }

    var position: TimeInterval {
        clock.position
    }

    var duration: TimeInterval {
        source == .local ? player.duration : apple.duration
    }

    var isDRM: Bool {
        source == .appleMusic
    }

    func play(_ track: Track, queue: [Track]) {
        pausedByZero = false
        if track.source == .appleMusic {
            if player.isPlaying { player.pause() }
            source = .appleMusic
            clock.position = 0
            if !apple.authorized { apple.requestAccess() }
            let filtered = queue.filter { $0.source == .appleMusic }
            apple.play(track, queue: filtered.isEmpty ? [track] : filtered)
        } else {
            if apple.isPlaying { apple.pause() }
            source = .local
            clock.position = 0
            let filtered = queue.filter { $0.source == .local }
            player.play(track, queue: filtered.isEmpty ? [track] : filtered)
        }
    }

    private func rawTogglePlayPause() {
        if source == .local {
            player.togglePlayPause()
        } else {
            apple.togglePlayPause()
        }
    }

    func togglePlayPause() {
        pausedByZero = false
        rawTogglePlayPause()
    }

    func next() {
        pausedByZero = false
        if source == .local {
            player.next()
        } else {
            apple.next()
        }
    }

    func previous() {
        pausedByZero = false
        if source == .local {
            player.previous()
        } else {
            apple.previous()
        }
    }

    func seek(to time: TimeInterval) {
        if source == .local {
            player.seek(to: time)
        } else {
            apple.seek(to: time)
        }
    }

    // MARK: - Playlists

    var playlistTracks: [Track] {
        if let selectedAlbum {
            return selectedAlbum.tracks
        }
        switch selection {
        case .apple:
            return apple.tracks
        case .local(let id):
            return library.tracks(for: id)
        }
    }

    var playlistTitle: String {
        if let selectedAlbum {
            return selectedAlbum.title
        }
        switch selection {
        case .apple:
            return "Apple Music"
        case .local(let id):
            return library.playlist(id)?.name ?? "Default"
        }
    }

    var playlistStats: String {
        let tracks = playlistTracks
        let duration = tracks.reduce(0) { $0 + $1.duration }
        let size = tracks.reduce(Int64(0)) { $0 + $1.fileSize }
        if size > 0 {
            return "\(tracks.count) / \(duration.longClock) / \(byteString(size))"
        }
        return "\(tracks.count) / \(duration.longClock)"
    }

    var isApplePlaylist: Bool {
        if selectedAlbum != nil { return false }
        if case .apple = selection { return true }
        return false
    }

    /// Central page switch so programmatic jumps (drawer, back arrows, mini
    /// player) slide through the pager instead of snapping.
    func setPage(_ value: Int) {
        let target: Int
        if value == 2 {
            target = isApplePlaylist ? 2 : 1
        } else {
            target = max(0, min(1, value))
        }
        guard page != target else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            page = target
        }
    }

    func openPlaylist(_ selection: PlaylistSelection) {
        self.selection = selection
        selectedAlbum = nil
        drawerOpen = false
        setPage(1)
    }

    func exitAlbum() {
        selectedAlbum = nil
    }

    // MARK: - Albums (cached; rebuilt only when the libraries change)

    var allAlbums: [Album] {
        albumsCache
    }

    private func rebuildAlbums() {
        var tracks = library.allLocalTracks
        let localIdentities = Set(tracks.map { $0.identity })
        for track in apple.tracks where !localIdentities.contains(track.identity) {
            tracks.append(track)
        }
        // An "album" needs an actual album tag. The Default playlist and
        // untagged files must never show up here.
        let grouped = Album.group(tracks.filter {
            !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
        albumsCache = grouped.filter { album in
            let title = album.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return !title.isEmpty
                && title.localizedCaseInsensitiveCompare("Default") != .orderedSame
                && title.localizedCaseInsensitiveCompare("Без альбома") != .orderedSame
        }
    }

    // MARK: - Lyrics

    private func handleCurrentChange(_ track: Track) {
        lyricsOffset = 0
        activeLyrics = lyrics.doc(for: track)
        // Warm the thumbnail, the high-res blurred backdrop and the average
        // colour off the main thread before SwiftUI asks for them, so tapping
        // a new song never does image decoding / Gaussian blur on the UI thread.
        if let data = track.artworkData {
            Task.detached(priority: .utility) {
                _ = ArtworkCache.shared.image(for: data)
                _ = ArtworkCache.shared.backdrop(for: data)
                _ = ArtworkCache.shared.averageColor(for: data)
            }
        }
        let identity = track.identity
        Task { [weak self] in
            guard let self else { return }
            let doc = await self.lyrics.resolve(for: track)
            guard self.current?.identity == identity else { return }
            self.activeLyrics = doc
        }
    }

    func refreshActiveLyrics() {
        guard let current else {
            activeLyrics = nil
            return
        }
        activeLyrics = lyrics.doc(for: current)
    }

    func lyricLineIndex(for doc: LyricsDoc) -> Int {
        guard !doc.lines.isEmpty else { return -1 }
        let time = position + lyricsOffset
        if doc.synced {
            return LyricsParser.lineIndex(in: doc, at: time)
        }
        let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
        return min(doc.lines.count - 1, Int(fraction * Double(doc.lines.count)))
    }

    /// Three lines (previous, current, next) for the player strip.
    func stripLines() -> (top: String, current: String, bottom: String, hasCurrent: Bool) {
        guard let doc = activeLyrics, !doc.lines.isEmpty else {
            return ("", "", "", false)
        }
        let index = max(0, lyricLineIndex(for: doc))
        let top = index - 1 >= 0 ? doc.lines[index - 1].text : ""
        let current = doc.lines[index].text
        let bottom = index + 1 < doc.lines.count ? doc.lines[index + 1].text : ""
        return (top, current, bottom, true)
    }

    // MARK: - Presentation helpers

    func openTags(for track: Track) {
        showPlayerMenu = false
        tagTrack = track
        showTags = true
    }

    func openLyrics(for track: Track) {
        showPlayerMenu = false
        lyricsTrack = current ?? track
        showLyrics = true
    }
}
