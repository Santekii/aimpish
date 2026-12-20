import Foundation
import MediaPlayer
import UIKit

@MainActor
final class AppleMusicService: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var nowPlaying: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var authorized = false
    @Published private(set) var loading = false

    private let player = MPMusicPlayerController.applicationQueuePlayer
    private var itemsByID: [UUID: MPMediaItem] = [:]
    private var timer: Timer?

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
                }
            }
        }
    }

    func loadLibrary() {
        guard authorized else { return }
        loading = true
        defer { loading = false }

        let items = MPMediaQuery.songs().items ?? []
        var result: [Track] = []
        result.reserveCapacity(items.count)
        itemsByID.removeAll(keepingCapacity: true)

        for item in items {
            let track = makeTrack(from: item)
            itemsByID[track.id] = item
            result.append(track)
        }

        tracks = result
        syncNowPlaying()
    }

    // MARK: - Playback

    func play(_ track: Track, queue: [Track]) {
        guard let item = itemsByID[track.id] else {
            loadLibrary()
            guard let item = itemsByID[track.id] else { return }
            play(item: item, track: track, queue: queue)
            return
        }
        play(item: item, track: track, queue: queue)
    }

    private func play(item: MPMediaItem, track: Track, queue: [Track]) {
        let queueItems = queue.compactMap { itemsByID[$0.id] }
        let collection = queueItems.isEmpty ? MPMediaItemCollection(items: [item]) : MPMediaItemCollection(items: queueItems)
        player.setQueue(with: collection)
        player.nowPlayingItem = item
        player.prepareToPlay()
        player.play()

        nowPlaying = track
        duration = item.playbackDuration
        position = 0
        isPlaying = true
    }

    func togglePlayPause() {
        switch player.playbackState {
        case .playing:
            player.pause()
            isPlaying = false
        default:
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func resume() {
        player.play()
        isPlaying = true
    }

    func next() {
        player.skipToNextItem()
        syncNowPlaying()
    }

    func previous() {
        player.skipToPreviousItem()
        syncNowPlaying()
    }

    func seek(to time: TimeInterval) {
        player.currentPlaybackTime = max(0, min(time, duration))
        position = player.currentPlaybackTime
    }

    // MARK: - Sync

    private func syncNowPlaying() {
        guard let item = player.nowPlayingItem else {
            nowPlaying = nil
            isPlaying = false
            position = 0
            duration = 0
            return
        }
        let id = trackID(for: item.persistentID)
        nowPlaying = tracks.first { $0.id == id } ?? makeTrack(from: item)
        duration = item.playbackDuration
        position = player.currentPlaybackTime
        isPlaying = player.playbackState == .playing
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.nowPlaying != nil else { return }
                self.position = self.player.currentPlaybackTime
                self.isPlaying = self.player.playbackState == .playing
            }
        }
    }

    // MARK: - Mapping

    private func makeTrack(from item: MPMediaItem) -> Track {
        let artwork = item.artwork?.image(at: CGSize(width: 360, height: 360))?
            .jpegData(compressionQuality: 0.78)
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

    private func releaseYear(of item: MPMediaItem) -> Int? {
        if let date = item.value(forProperty: MPMediaItemPropertyReleaseDate) as? Date {
            let year = Calendar.current.component(.year, from: date)
            return year > 0 ? year : nil
        }
        return nil
    }

    private func trackID(for persistentID: MPMediaEntityPersistentID) -> UUID {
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
            self.isPlaying = self.player.playbackState == .playing
        }
    }

    @objc private func libraryChanged() {
        Task { @MainActor in self.loadLibrary() }
    }

}
