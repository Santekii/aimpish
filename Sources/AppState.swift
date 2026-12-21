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

    @Published var promax: Bool = UserDefaults.standard.object(forKey: "promax") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(promax, forKey: "promax")
            if !promax, page == 2 { setPage(1) }
        }
    }

    @Published var columns: Int = {
        let stored = UserDefaults.standard.integer(forKey: "columns")
        return stored == 0 ? 2 : max(1, min(4, stored))
    }() {
        didSet { UserDefaults.standard.set(columns, forKey: "columns") }
    }

    private var bag = Set<AnyCancellable>()
    private var albumsCache: [Album] = []

    init() {
        player = PlayerEngine()
        apple = AppleMusicService()

        // Forward only the player state the UI actually renders.
        // EQ/preamp/balance/volume/rate/pitch are observed directly by their
        // screens (and the tiny pitch label), so dragging those sliders never
        // re-renders the three main pages.
        Publishers.MergeMany(
            player.$current.map { _ in Void() }.eraseToAnyPublisher(),
            player.$isPlaying.map { _ in Void() }.eraseToAnyPublisher(),
            player.$duration.map { _ in Void() }.eraseToAnyPublisher(),
            player.$shuffle.map { _ in Void() }.eraseToAnyPublisher(),
            player.$repeatMode.map { _ in Void() }.eraseToAnyPublisher(),
            apple.objectWillChange.eraseToAnyPublisher(),
            // LyricsStore publishes on every auto-search step ("Поиск…",
            // status text, cache writes). Forwarding that re-rendered all three
            // pages mid-search; the active lyrics themselves are published
            // through `activeLyrics` instead.
            presets.objectWillChange.eraseToAnyPublisher()
        )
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

        player.onPosition = { [weak self] time in
            guard let self, self.source == .local else { return }
            if self.clock.position != time { self.clock.position = time }
        }
        apple.onPosition = { [weak self] time in
            guard let self, self.source == .appleMusic else { return }
            if self.clock.position != time { self.clock.position = time }
        }

        rebuildAlbums()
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

    func togglePlayPause() {
        if source == .local {
            player.togglePlayPause()
        } else {
            apple.togglePlayPause()
        }
    }

    func next() {
        if source == .local {
            player.next()
        } else {
            apple.next()
        }
    }

    func previous() {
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
        guard page != value else { return }
        withAnimation(.easeInOut(duration: 0.26)) {
            page = value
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
