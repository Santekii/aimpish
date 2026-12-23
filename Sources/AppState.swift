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
    /// Album grids observe this small store instead of AppState, so a large
    /// Apple Music library finishing its load never invalidates the whole UI.
    let albums = AlbumStore()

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
    @Published var forceLyricsSearch = false
    /// Genuine romaji lyrics fetched from providers, when available; shown
    /// instead of our own transliteration.
    @Published var romajiDoc: LyricsDoc?
    private var romajiFor: String?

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
    private var pausedByZero = false

    init() {
        player = PlayerEngine()
        apple = AppleMusicService()

        // Forward only the state the visible UI really renders, and only when
        // it actually changed. Forwarding `apple.objectWillChange` made every
        // Apple Music poll tick invalidate the complete page tree.
        let forwarded: [AnyPublisher<Void, Never>] = [
            // Compare the whole track, not only its id: after a tag edit the
            // current song keeps its id while title/artist/cover change, and
            // the player screens must re-render with the new metadata.
            player.$current.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$isPlaying.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$duration.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$shuffle.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            player.$repeatMode.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$nowPlaying.map { $0?.id }.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$isPlaying.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$duration.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
            apple.$authorized.removeDuplicates().map { _ in Void() }.eraseToAnyPublisher(),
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

        // Apple Music tracks are deliberately not forwarded to AppState: the
        // Music page list and the Albums store observe the service themselves.
        apple.$tracks
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildAlbums()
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
        // Also re-check on the controller's light poll. This catches the case
        // where playback starts while the device volume is already 0 (no
        // change event fires then) and any hardware-button change that KVO
        // missed while another app owned the audio session.
        SystemVolumeController.shared.onTick = { [weak self] volume in
            self?.handleSystemVolume(volume)
        }

        rebuildAlbums()
    }

    // MARK: - System volume

    private func handleSystemVolume(_ volume: Float) {
        guard pauseOnZeroVolume else {
            pausedByZero = false
            return
        }
        if volume <= 0.001 {
            // Output volume is zero: stop playback, once.
            guard isPlaying, !pausedByZero else { return }
            pausedByZero = true
            pausePlayback()
        } else if pausedByZero {
            // Volume came back above zero: resume exactly what was stopped.
            pausedByZero = false
            resumePlayback()
        }
    }

    private func pausePlayback() {
        if source == .local {
            if player.isPlaying { player.pause() }
        } else if apple.isPlaying {
            apple.pause()
        }
    }

    private func resumePlayback() {
        if source == .local {
            if !player.isPlaying { player.resume() }
        } else if !apple.isPlaying {
            apple.resume()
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
            let filtered = queue.contains(where: { $0.source != .appleMusic })
                ? queue.filter { $0.source == .appleMusic }
                : queue
            apple.play(track, queue: filtered.isEmpty ? [track] : filtered)
        } else {
            if apple.isPlaying { apple.pause() }
            source = .local
            clock.position = 0
            let filtered = queue.contains(where: { $0.source != .local })
                ? queue.filter { $0.source == .local }
                : queue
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

    /// Cycles Normal → Repeat all → Repeat one for both engines. The repeat
    /// button lives in the shared transport bar, so Apple Music playback has
    /// to mirror the choice onto `MPMusicPlayerController` too.
    func cycleRepeatMode() {
        let next = player.repeatMode.next
        player.repeatMode = next
        apple.setRepeatMode(next)
    }

    func toggleShuffle() {
        player.shuffle.toggle()
        apple.setShuffle(player.shuffle)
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
        if case .apple = selection { return true }
        return false
    }

    /// Whether the third (Albums) page applies right now: only in the Apple
    /// Music playlist, never for local playlists.
    var albumsAvailable: Bool {
        if case .apple = selection { return true }
        return false
    }

    /// Central page switch so programmatic jumps (drawer, back arrows, mini
    /// player) slide through the pager instead of snapping.
    func setPage(_ value: Int) {
        let target: Int
        if value == 2 {
            // Albums live only in Apple Music mode; local playlists never see
            // a second swipe page.
            target = albumsAvailable ? 2 : 1
        } else {
            target = max(0, min(1, value))
        }
        guard page != target else { return }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.90)) {
            page = target
        }
    }

    func deletePlaylist(_ playlist: Playlist) {
        library.deletePlaylist(playlist)
        if case .local(let id) = selection, library.playlist(id) == nil {
            selection = .local(Library.defaultPlaylistID)
        }
        // Moved files keep their song entries but get new URLs in Default;
        // point the live queue at them so next/previous never hits a stale URL.
        let all = library.allLocalTracks
        player.syncWithLibrary(all)
        if let current = player.current, let updated = all.first(where: { $0.id == current.id }) {
            player.updateMetadata(updated)
        }
        rebuildAlbums()
    }

    /// Deletes local tracks from the library and removes their audio files
    /// from disk (no trash folder is kept: deleted songs must not linger as
    /// duplicates inside the player's folder). Keeps the player's queue
    /// consistent and never touches files of any other track.
    func deleteTracks(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removed = library.remove(ids: ids)
        guard !removed.isEmpty else { return }
        let removedIDs = Set(removed.map { $0.id })
        player.dropTracks(removedIDs)
        if let tag = tagTrack, removedIDs.contains(tag.id) {
            tagTrack = nil
            showTags = false
        }
        rebuildAlbums()
    }

    /// Rewrites the tags in the original file and only then updates the
    /// library entry. Returns an error message, or nil on success.
    func saveTags(_ draft: Track) async -> String? {
        switch await library.saveTags(draft) {
        case .success(let saved):
            if let current = player.current, current.id == saved.id {
                player.updateMetadata(saved)
            }
            rebuildAlbums()
            return nil
        case .failure(let error):
            return error.message
        }
    }

    /// Points the default playlist at a folder chosen in the Files app. The
    /// originals stay in place; tracks are scanned from there and no copies
    /// are written into the player's own folder.
    func chooseMusicFolder(_ url: URL) async -> String? {
        let error = await library.chooseMusicFolder(url)
        if error == nil {
            let all = library.allLocalTracks
            player.syncWithLibrary(all)
            if let current = player.current, let updated = all.first(where: { $0.id == current.id }) {
                player.updateMetadata(updated)
            }
            rebuildAlbums()
        }
        return error
    }

    func resetMusicFolder() async {
        await library.resetMusicFolder()
        let all = library.allLocalTracks
        player.syncWithLibrary(all)
        if let current = player.current, let updated = all.first(where: { $0.id == current.id }) {
            player.updateMetadata(updated)
        }
        rebuildAlbums()
    }

    /// Selecting a playlist changes the page behind the drawer but leaves the
    /// drawer open: it closes only on swipe left or a tap outside.
    func openPlaylist(_ selection: PlaylistSelection) {
        self.selection = selection
        selectedAlbum = nil
        setPage(1)
    }

    func exitAlbum() {
        selectedAlbum = nil
    }

    /// Opens an album's track list inside the normal music tab instead of a
    /// separate page: the album replaces the Apple Music song list on page 1
    /// while the Albums grid stays the third swipe page.
    func openAlbum(_ album: Album) {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.90)) {
            selectedAlbum = album
            if albumsAvailable, page != 1 {
                page = 1
            }
        }
    }

    // MARK: - Albums (cached; rebuilt only when the libraries change)

    var allAlbums: [Album] {
        albums.all
    }

    private func rebuildAlbums() {
        albums.rebuild(local: library.allLocalTracks, apple: apple.tracks)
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
        romajiFor = nil
        romajiDoc = nil
        // Start looking for ready-made romaji on Genius right away when that
        // script is selected, without waiting for the original lyrics.
        if preferredScript == .romaji {
            loadRomajiIfNeeded()
        }
        let identity = track.identity
        Task { [weak self] in
            guard let self else { return }
            let doc = await self.lyrics.resolve(for: track)
            guard self.current?.identity == identity else { return }
            self.activeLyrics = doc
            if self.preferredScript == .romaji {
                self.loadRomajiIfNeeded()
            }
        }
    }

    var preferredScript: LyricsScript {
        let raw = UserDefaults.standard.string(forKey: "lyricsScript") ?? ""
        return LyricsScript(rawValue: raw) ?? .original
    }

    func refreshActiveLyrics() {
        guard let current else {
            activeLyrics = nil
            romajiFor = nil
            romajiDoc = nil
            return
        }
        activeLyrics = lyrics.doc(for: current)
        // A newly attached text has a new line layout: drop any fetched
        // romaji of the previous text and fetch it again in the background.
        romajiFor = nil
        romajiDoc = nil
        if preferredScript == .romaji {
            loadRomajiIfNeeded()
        }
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

    /// Three lines (previous, current, next) for the player strip plus the
    /// current line index (needed to pick the matching fetched romaji line).
    func stripLines() -> (top: String, current: String, bottom: String, index: Int, hasCurrent: Bool) {
        let doc: LyricsDoc?
        if preferredScript == .romaji, let fetched = romajiDoc {
            doc = fetched
        } else {
            doc = activeLyrics
        }
        guard let doc, !doc.lines.isEmpty else {
            return ("", "", "", 0, false)
        }
        let index = max(0, lyricLineIndex(for: doc))
        let top = index - 1 >= 0 ? doc.lines[index - 1].text : ""
        let current = doc.lines[index].text
        let bottom = index + 1 < doc.lines.count ? doc.lines[index + 1].text : ""
        return (top, current, bottom, index, true)
    }

    /// Text for a lyric line in the chosen script. Romaji is never
    /// transliterated by us: only a ready-made romaji document fetched from
    /// Genius is shown, and without one the original line stays as-is.
    func displayText(_ raw: String, at index: Int, script: LyricsScript) -> String {
        switch script {
        case .original:
            return raw
        case .romaji:
            if index >= 0,
               let romaji = romajiDoc,
               romaji.lines.indices.contains(index) {
                return romaji.lines[index].text
            }
            return raw
        }
    }

    /// Starts fetching romaji lyrics for the current track once.
    func loadRomajiIfNeeded() {
        guard let current else {
            romajiDoc = nil
            return
        }
        guard romajiFor != current.identity else { return }
        romajiFor = current.identity
        romajiDoc = nil
        let identity = current.identity
        Task { [weak self] in
            guard let self else { return }
            let fetched = await self.lyrics.resolveRomaji(for: current)
            guard self.current?.identity == identity, self.romajiFor == identity else { return }
            self.romajiDoc = fetched
        }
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
        forceLyricsSearch = false
        showLyrics = true
    }

    /// Explicit "Найти текст" action: opens the lyrics screen straight on the
    /// search results, even if a document is already attached.
    func openLyricsSearch(for track: Track) {
        showPlayerMenu = false
        lyricsTrack = current ?? track
        forceLyricsSearch = true
        showLyrics = true
    }
}
