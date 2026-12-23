import Foundation
import MediaPlayer
import UIKit

@MainActor
final class AppleMusicService: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var nowPlaying: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var authorized = false
    @Published private(set) var loading = false
    /// True from the moment a track is tapped until mediaserverd has accepted
    /// the new queue and started playing. The transport button shows a spinner
    /// instead of the pause icon during this window, and the UI stays live
    /// because all `MPMusicPlayerController` calls run on `pollQueue`.
    @Published private(set) var starting = false

    /// Repeat/shuffle are owned by the shared transport UI (`AppState`) and
    /// mirrored onto the system player so Apple Music tracks repeat one song
    /// or the whole album queue the same way local tracks do.
    private var repeatMode: RepeatMode = .off
    private var shuffleEnabled = false

    private(set) var position: TimeInterval = 0
    /// Called on playback-head changes; AppState forwards it to PlaybackClock.
    var onPosition: ((TimeInterval) -> Void)?

    nonisolated(unsafe) private let player = MPMusicPlayerController.applicationQueuePlayer
    private var itemsByID: [UUID: MPMediaItem] = [:]
    private var timer: Timer?
    private var pendingPlay: (track: Track, queue: [Track])?
    private var pollInFlight = false
    /// Serial queue for every MPMusicPlayerController round-trip: reads
    /// (`nowPlayingItem`, `currentPlaybackTime`, `playbackState`) and writes
    /// (`setQueue`, `play`, `pause`, `skip`, seek). A slow mediaserverd reply
    /// used to block the main thread on every tap; now it only delays the
    /// spinner that the UI shows meanwhile.
    private let pollQueue = DispatchQueue(label: "com.aimpish.apple.poll", qos: .userInteractive)
    /// Incremented on every user command so a late reply from an older queue
    /// setup can never overwrite the newer state.
    private var commandToken = 0

    init() {
        authorized = MPMediaLibrary.authorizationStatus() == .authorized
        addObservers()
        startTimer()
        if authorized {
            loadLibrary()
        }
    }

    // MARK: - Authorization

    func requestAccess() {
        let status = MPMediaLibrary.authorizationStatus()
        if status == .authorized {
            authorized = true
            loadLibrary()
            return
        }
        MPMediaLibrary.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.authorized = status == .authorized
                if self.authorized {
                    MPMediaLibrary.default().beginGeneratingLibraryChangeNotifications()
                    self.loadLibrary()
                } else {
                    self.pendingPlay = nil
                    self.starting = false
                    self.isPlaying = false
                }
            }
        }
    }

    func loadLibrary() {
        guard authorized, !loading else { return }
        loading = true

        Task.detached(priority: .userInitiated) {
            let items = MPMediaQuery.songs().items ?? []

            // Artwork is fetched and JPEG-encoded once per album. Doing it per
            // track (thousands of 360px encodes) stalled the main thread for
            // seconds right after launch.
            var artByAlbum: [String: Data] = [:]
            var seenAlbums = Set<String>()
            for item in items {
                let key = Self.albumKey(for: item)
                guard seenAlbums.insert(key).inserted else { continue }
                if let image = item.artwork?.image(at: CGSize(width: 320, height: 320)) {
                    artByAlbum[key] = image.jpegData(compressionQuality: 0.72)
                }
            }

            var result: [Track] = []
            result.reserveCapacity(items.count)
            var map: [UUID: MPMediaItem] = [:]
            map.reserveCapacity(items.count)

            for item in items {
                let track = Self.makeTrack(from: item, artwork: artByAlbum[Self.albumKey(for: item)])
                map[track.id] = item
                result.append(track)
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.itemsByID = map
                self.tracks = result
                self.loading = false
                if let pending = self.pendingPlay {
                    self.pendingPlay = nil
                    // Only replay if the track really appeared, otherwise a
                    // missing item would re-trigger loadLibrary in an endless loop.
                    if map[pending.track.id] != nil {
                        self.play(pending.track, queue: pending.queue)
                    } else {
                        self.starting = false
                        self.isPlaying = false
                    }
                } else {
                    self.syncNowPlaying()
                }
            }
        }
    }

    // MARK: - Playback

    func play(_ track: Track, queue: [Track]) {
        commandToken += 1
        let token = commandToken
        guard let item = itemsByID[track.id] else {
            pendingPlay = (track, queue)
            starting = true
            isPlaying = false
            if authorized {
                loadLibrary()
            } else {
                requestAccess()
            }
            return
        }
        play(item: item, track: track, queue: queue, token: token)
    }

    private func play(item: MPMediaItem, track: Track, queue: [Track], token: Int) {
        // Never hand the whole queue (potentially thousands of MPMediaItems)
        // to `MPMediaItemCollection(items:)`: archiving it to mediaserverd
        // inside `setQueue` froze the main thread for seconds on every tap.
        // Queue a bounded window in the playlist's own order around the tapped
        // song instead (≈70 songs ahead, ≈24 behind), and do the whole
        // hand-off on the background queue so the UI never waits on it.
        var ordered: [MPMediaItem] = []
        if let tapped = queue.firstIndex(where: { $0.id == track.id }) {
            let lower = max(0, tapped - 24)
            let upper = min(queue.count, max(tapped + 72, lower + 1))
            ordered.reserveCapacity(upper - lower)
            for entry in queue[lower..<upper] {
                if let queued = itemsByID[entry.id] {
                    ordered.append(queued)
                }
            }
        }
        if !ordered.contains(where: { $0.persistentID == item.persistentID }) {
            ordered = [item]
        }

        // Show the tapped track and the loading spinner immediately. The real
        // player state is reconciled once the queue hand-off finishes.
        starting = true
        nowPlaying = track
        duration = item.playbackDuration
        position = 0
        onPosition?(0)
        isPlaying = true

        let player = self.player
        let repeatMode = Self.systemRepeatMode(self.repeatMode)
        let shuffleMode: MPMusicShuffleMode = shuffleEnabled ? .songs : .off
        pollQueue.async { [weak self] in
            let collection = MPMediaItemCollection(items: ordered)
            let descriptor = MPMusicPlayerMediaItemQueueDescriptor(itemCollection: collection)
            descriptor.startItem = item
            // Apply the transport modes both before and after `setQueue`: a
            // fresh queue can reset them, while some system versions ignore
            // modes assigned before the queue exists.
            player.repeatMode = repeatMode
            player.shuffleMode = shuffleMode
            player.setQueue(with: descriptor)
            player.repeatMode = repeatMode
            player.shuffleMode = shuffleMode
            player.play()
            Task { @MainActor [weak self] in
                guard let self, self.commandToken == token else { return }
                self.starting = false
                self.syncNowPlaying()
            }
        }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        let player = self.player
        let system = Self.systemRepeatMode(mode)
        pollQueue.async { player.repeatMode = system }
    }

    func setShuffle(_ enabled: Bool) {
        shuffleEnabled = enabled
        let player = self.player
        let system: MPMusicShuffleMode = enabled ? .songs : .off
        pollQueue.async { player.shuffleMode = system }
    }

    private nonisolated static func systemRepeatMode(_ mode: RepeatMode) -> MPMusicRepeatMode {
        switch mode {
        case .off: return .none
        case .one: return .one
        case .all: return .all
        }
    }

    func togglePlayPause() {
        guard !starting else { return }
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        commandToken += 1
        starting = false
        isPlaying = false
        let player = self.player
        pollQueue.async { player.pause() }
    }

    func resume() {
        commandToken += 1
        starting = false
        isPlaying = true
        let player = self.player
        pollQueue.async { player.play() }
    }

    func next() {
        commandToken += 1
        starting = false
        let player = self.player
        pollQueue.async { player.skipToNextItem() }
        syncNowPlaying()
    }

    func previous() {
        commandToken += 1
        starting = false
        let player = self.player
        pollQueue.async { player.skipToPreviousItem() }
        syncNowPlaying()
    }

    func seek(to time: TimeInterval) {
        let value = max(0, min(time, duration))
        position = value
        onPosition?(value)
        let player = self.player
        pollQueue.async { player.currentPlaybackTime = value }
    }

    // MARK: - Sync

    /// Snapshot read on the background poll queue: every MPMusicPlayerController
    /// getter is a synchronous XPC round-trip, and doing them on the main thread
    /// during `nowPlayingItemDidChange` blocked the UI while mediaserverd was
    /// busy switching queues.
    private struct SyncSnapshot: @unchecked Sendable {
        var persistentID: MPMediaEntityPersistentID?
        var item: MPMediaItem?
        var duration: TimeInterval
        var time: TimeInterval
        var playing: Bool
    }

    private var syncInFlight = false
    private var syncAgain = false

    private func syncNowPlaying() {
        guard !starting else { return }
        if syncInFlight {
            syncAgain = true
            return
        }
        syncInFlight = true
        let player = self.player
        let epoch = commandToken
        pollQueue.async {
            let item = player.nowPlayingItem
            let snapshot = SyncSnapshot(
                persistentID: item?.persistentID,
                item: item,
                duration: item?.playbackDuration ?? 0,
                time: item == nil ? 0 : player.currentPlaybackTime,
                playing: item != nil && player.playbackState == .playing
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncInFlight = false
                // Drop replies that were read before a newer tap/pause or
                // while a queue hand-off is still in progress.
                if !self.starting, self.commandToken == epoch {
                    self.applySync(snapshot)
                }
                if self.syncAgain {
                    self.syncAgain = false
                    self.syncNowPlaying()
                }
            }
        }
    }

    private func applySync(_ snapshot: SyncSnapshot) {
        guard !starting else { return }
        guard let pid = snapshot.persistentID else {
            if nowPlaying != nil { nowPlaying = nil }
            if isPlaying { isPlaying = false }
            position = 0
            if duration != 0 { duration = 0 }
            onPosition?(0)
            return
        }
        let id = Self.trackID(for: pid)
        // Only touch @Published properties when the value really changed:
        // every redundant publish re-rendered the complete UI.
        if nowPlaying?.id != id {
            if let known = tracks.first(where: { $0.id == id }) {
                nowPlaying = known
            } else if let item = snapshot.item {
                nowPlaying = Self.makeTrack(from: item, artwork: nil)
            }
        }
        let newDuration = snapshot.duration
        if abs(duration - newDuration) > 0.05 { duration = newDuration }
        let time = snapshot.time
        position = time
        onPosition?(time)
        if isPlaying != snapshot.playing { isPlaying = snapshot.playing }
    }

    private func startTimer() {
        timer?.invalidate()
        let newTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        newTimer.tolerance = 0.2
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func poll() {
        // MPMusicPlayerController calls are synchronous XPC round-trips that
        // can block for tens of milliseconds. Poll only while playing and do
        // the two reads on a background queue, then publish on the main actor.
        guard isPlaying, nowPlaying != nil, !pollInFlight, !starting else { return }
        pollInFlight = true
        let player = self.player
        pollQueue.async {
            let time = player.currentPlaybackTime
            let playing = player.playbackState == .playing
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pollInFlight = false
                self.applyPoll(time: time, playing: playing)
            }
        }
    }

    private func applyPoll(time: TimeInterval, playing: Bool) {
        guard isPlaying, nowPlaying != nil, !starting else { return }
        if abs(position - time) > 0.001 {
            position = time
            onPosition?(time)
        }
        if isPlaying != playing {
            isPlaying = playing
        }
    }

    // MARK: - Mapping

    private nonisolated static func albumKey(for item: MPMediaItem) -> String {
        let artist = item.albumArtist ?? item.artist ?? ""
        let album = item.albumTitle ?? ""
        return "\(artist.lowercased())|\(album.lowercased())"
    }

    private nonisolated static func makeTrack(from item: MPMediaItem, artwork: Data?) -> Track {
        let isDRM = item.assetURL == nil
        return Track(
            id: trackID(for: item.persistentID),
            source: .appleMusic,
            persistentID: item.persistentID,
            title: item.title ?? "Без названия",
            artist: item.artist ?? "",
            album: item.albumTitle ?? "",
            albumArtist: item.albumArtist ?? item.artist ?? "",
            genre: item.genre ?? "",
            composer: item.composer ?? "",
            comment: item.comments ?? "",
            year: releaseYear(of: item),
            trackNumber: item.albumTrackNumber > 0 ? item.albumTrackNumber : nil,
            discNumber: item.discNumber > 0 ? item.discNumber : nil,
            duration: item.playbackDuration,
            format: "Apple Music",
            sampleRate: 44100,
            bitrate: 0,
            channels: 2,
            fileSize: 0,
            isDRM: isDRM,
            artworkData: artwork
        )
    }

    private nonisolated static func releaseYear(of item: MPMediaItem) -> Int? {
        if let date = item.value(forProperty: MPMediaItemPropertyReleaseDate) as? Date {
            let year = Calendar.current.component(.year, from: date)
            return year > 0 ? year : nil
        }
        return nil
    }

    private nonisolated static func trackID(for persistentID: MPMediaEntityPersistentID) -> UUID {
        let hex = String(format: "%012llX", persistentID & 0xFFFF_FFFF_FFFF)
        return UUID(uuidString: "00000000-0000-4000-8000-\(hex)") ?? UUID()
    }

    // MARK: - Observers

    private func addObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nowPlayingChanged),
            name: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: player
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playbackStateChanged),
            name: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: player
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(libraryChanged),
            name: .MPMediaLibraryDidChange,
            object: nil
        )
        MPMediaLibrary.default().beginGeneratingLibraryChangeNotifications()
        player.beginGeneratingPlaybackNotifications()
    }

    @objc private func nowPlayingChanged() {
        Task { @MainActor in
            self.syncNowPlaying()
        }
    }

    @objc private func playbackStateChanged() {
        Task { @MainActor in
            self.syncNowPlaying()
        }
    }

    @objc private func libraryChanged() {
        Task { @MainActor in self.loadLibrary() }
    }

}
