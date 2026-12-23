import Foundation
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class PlayerEngine: ObservableObject {
    /// 31 physical bands, 1/3 octave, 20 Hz - 20 kHz. Each band is directly
    /// editable on the EQ screen.
    static let bandFrequencies: [Float] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160,
        200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600,
        2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000
    ]

    static let controlFrequencies: [Float] = bandFrequencies

    static let controlLabels: [String] = [
        "20", "25", "31", "40", "50", "63", "80", "100", "125", "160",
        "200", "250", "315", "400", "500", "630", "800", "1k", "1.25k", "1.6k",
        "2k", "2.5k", "3.15k", "4k", "5k", "6.3k", "8k", "10k", "12.5k", "16k", "20k"
    ]

    /// Frequencies of the EQ screen used before the 31-band update; persisted
    /// 20-point curves are resampled onto the 31 bands once.
    private static let legacyFrequencies: [Float] = [
        31, 43, 63, 87, 125, 175, 250, 350, 500, 700,
        1000, 1400, 2000, 2800, 4000, 5600, 8000, 11200, 16000, 20000
    ]

    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0
    private(set) var position: TimeInterval = 0

    /// Called on every playback-head change; AppState forwards it to PlaybackClock.
    var onPosition: ((TimeInterval) -> Void)?

    @Published var eqGains: [Float] = Array(repeating: 0, count: PlayerEngine.controlFrequencies.count)
    @Published var eqEnabled = true
    @Published var preamp: Float = 0
    @Published var balance: Float = 0

    @Published var rate: Float = 1
    @Published var pitchSemitones: Float = 0

    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off

    private let engine = AVAudioEngine()
    private let eq: AVAudioUnitEQ
    private let balanceMixer = AVAudioMixerNode()
    private var sourceNode: AVAudioSourceNode?
    private var dsp: PitchTempoDSP?

    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var queue: [Track] = []
    private var queueIndex = -1
    private var ticker: Timer?
    private var isGraphReady = false
    private var endHandled = false
    private var loadToken = 0
    private var artworkCache: [UUID: MPMediaItemArtwork] = [:]

    private enum DefaultsKey {
        static let eqGains = "player.eqGains"
        static let eqEnabled = "player.eqEnabled"
        static let preamp = "player.preamp"
        static let balance = "player.balance"
        static let rate = "player.rate"
        static let pitch = "player.pitch"
    }

    init() {
        eq = AVAudioUnitEQ(numberOfBands: Self.bandFrequencies.count)
        engine.attach(eq)
        engine.attach(balanceMixer)

        // Remembered between launches (plain state, not an EQ preset).
        loadPersistedState()
        configureBands()
        configureSession()
        configureRemoteCommands()
        applyEQ()
    }

    // MARK: - Persistence

    private func loadPersistedState() {
        let defaults = UserDefaults.standard
        if let stored = defaults.array(forKey: DefaultsKey.eqGains) as? [Double] {
            if stored.count == Self.controlFrequencies.count {
                eqGains = stored.map { Float($0) }
            } else if stored.count == Self.legacyFrequencies.count {
                eqGains = Self.resample(stored.map { Float($0) }, from: Self.legacyFrequencies)
            }
        }
        if defaults.object(forKey: DefaultsKey.eqEnabled) != nil {
            eqEnabled = defaults.bool(forKey: DefaultsKey.eqEnabled)
        }
        if defaults.object(forKey: DefaultsKey.preamp) != nil {
            preamp = min(max(Float(defaults.double(forKey: DefaultsKey.preamp)), -15), 15)
        }
        if defaults.object(forKey: DefaultsKey.balance) != nil {
            balance = min(max(Float(defaults.double(forKey: DefaultsKey.balance)), -1), 1)
        }
        if defaults.object(forKey: DefaultsKey.rate) != nil {
            rate = min(max(Float(defaults.double(forKey: DefaultsKey.rate)), 0.5), 2.0)
        }
        if defaults.object(forKey: DefaultsKey.pitch) != nil {
            pitchSemitones = min(max(Float(defaults.double(forKey: DefaultsKey.pitch)), -15), 15)
        }
    }

    private func persistState() {
        let defaults = UserDefaults.standard
        defaults.set(eqGains.map { Double($0) }, forKey: DefaultsKey.eqGains)
        defaults.set(eqEnabled, forKey: DefaultsKey.eqEnabled)
        defaults.set(Double(preamp), forKey: DefaultsKey.preamp)
        defaults.set(Double(balance), forKey: DefaultsKey.balance)
        defaults.set(Double(rate), forKey: DefaultsKey.rate)
        defaults.set(Double(pitchSemitones), forKey: DefaultsKey.pitch)
    }

    private static func resample(
        _ gains: [Float],
        from source: [Float],
        to target: [Float] = PlayerEngine.bandFrequencies
    ) -> [Float] {
        guard !gains.isEmpty, !source.isEmpty, !target.isEmpty else { return [] }
        return target.map { frequency in
            if frequency <= source[0] { return gains[0] }
            if frequency >= (source.last ?? frequency) { return gains[gains.count - 1] }
            for index in 0..<(source.count - 1) where frequency >= source[index] && frequency <= source[index + 1] {
                let low = source[index]
                let high = source[index + 1]
                let t = log(frequency / low) / log(high / low)
                let a = gains[min(index, gains.count - 1)]
                let b = gains[min(index + 1, gains.count - 1)]
                return a + (b - a) * t
            }
            return 0
        }
    }

    // MARK: - Playback API

    func play(_ track: Track, queue newQueue: [Track]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            queue = newQueue
            queueIndex = newQueue.firstIndex(where: { $0.id == track.id }) ?? 0
        } else if queue.isEmpty {
            queue = [track]
            queueIndex = 0
        } else if let index = queue.firstIndex(where: { $0.id == track.id }) {
            queueIndex = index
        } else {
            queue.append(track)
            queueIndex = queue.count - 1
        }
        load(track)
    }

    func togglePlayPause() {
        guard let dsp else { return }
        if isPlaying {
            engine.pause()
            isPlaying = false
            let snap = dsp.snapshot()
            let value = max(0, min(snap.frame / sampleRate, duration))
            position = value
            onPosition?(value)
            stopTicker()
        } else {
            let snap = dsp.snapshot()
            if snap.finished || endHandled {
                dsp.seek(toFrame: 0)
                position = 0
                onPosition?(0)
                endHandled = false
            }
            startPlayback()
        }
        updateNowPlaying()
    }

    func pause() {
        if isPlaying { togglePlayPause() }
    }

    func resume() {
        if !isPlaying { togglePlayPause() }
    }

    func next() {
        guard !queue.isEmpty else { return }
        if shuffle {
            playRandom()
            return
        }
        let candidate = queueIndex + 1
        if candidate < queue.count {
            queueIndex = candidate
            load(queue[candidate])
        } else if repeatMode == .all {
            queueIndex = 0
            load(queue[0])
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if position > 3 {
            seek(to: 0)
            return
        }
        if shuffle {
            playRandom()
            return
        }
        let candidate = queueIndex - 1
        if candidate >= 0 {
            queueIndex = candidate
            load(queue[candidate])
        } else if repeatMode == .all {
            queueIndex = queue.count - 1
            load(queue[queueIndex])
        }
    }

    private func playRandom() {
        guard queue.count > 1 else { return }
        var candidate = Int.random(in: 0..<queue.count)
        if candidate == queueIndex {
            candidate = (candidate + 1) % queue.count
        }
        queueIndex = candidate
        load(queue[candidate])
    }

    func seek(to time: TimeInterval) {
        guard let dsp else { return }
        let clamped = max(0, min(time, duration))
        let frame = AVAudioFramePosition(clamped * sampleRate)
        position = clamped
        endHandled = false
        onPosition?(clamped)
        dsp.seek(toFrame: frame)
        updateNowPlaying()
    }

    // MARK: - Tempo / pitch

    func setRate(_ value: Float) {
        rate = min(max(value, 0.5), 2.0)
        dsp?.setParameters(rate: rate, pitch: pitchSemitones)
        persistState()
    }

    func setPitch(_ semitones: Float) {
        // Round to 0.01 st so slider float noise never reaches the DSP.
        pitchSemitones = (min(max(semitones, -15), 15) * 100).rounded() / 100
        dsp?.setParameters(rate: rate, pitch: pitchSemitones)
        persistState()
    }

    func resetTempoAndPitch() {
        setRate(1)
        setPitch(0)
    }

    // MARK: - EQ

    func setGain(_ gain: Float, at index: Int) {
        guard eqGains.indices.contains(index) else { return }
        eqGains[index] = min(max(gain, -15), 15)
        applyEQ()
        persistState()
    }

    func setGains(_ gains: [Float]) {
        guard gains.count == eqGains.count else { return }
        eqGains = gains.map { min(max($0, -15), 15) }
        applyEQ()
        persistState()
    }

    func setEQEnabled(_ enabled: Bool) {
        eqEnabled = enabled
        applyEQ()
        persistState()
    }

    func setPreamp(_ value: Float) {
        preamp = min(max(value, -15), 15)
        applyEQ()
        persistState()
    }

    func setBalance(_ value: Float) {
        balance = min(max(value, -1), 1)
        balanceMixer.pan = balance
        persistState()
    }

    func updateMetadata(_ track: Track) {
        if let index = queue.firstIndex(where: { $0.id == track.id }) {
            queue[index] = track
        }
        guard current?.id == track.id else { return }
        current = track
        if track.duration > 0 { duration = track.duration }
        updateNowPlaying()
    }

    /// Drops the current queue entry and reloads the track from its (possibly
    /// repaired) file. Used after "Восстановить песню" re-encodes the audio.
    func reload(_ track: Track) {
        if let index = queue.firstIndex(where: { $0.id == track.id }) {
            queue[index] = track
        }
        guard current?.id == track.id, track.url != nil else { return }
        let wasPlaying = isPlaying
        load(track, resumeAfterLoad: wasPlaying)
    }

    /// Refreshes queue entries from the library (e.g. after a playlist was
    /// deleted and its files moved, or the music folder changed). Entries that
    /// are not part of the library anymore are kept as-is when their file
    /// still exists, so nothing vanishes from the queue unexpectedly.
    func syncWithLibrary(_ tracks: [Track]) {
        guard !queue.isEmpty else { return }
        var byID: [UUID: Track] = [:]
        byID.reserveCapacity(tracks.count)
        for track in tracks { byID[track.id] = track }
        let loadedID = current?.id
        let oldIndex = queue.indices.contains(queueIndex) ? queueIndex : -1
        let wasCurrent = oldIndex >= 0 && loadedID == queue[oldIndex].id
        var updated: [Track] = []
        updated.reserveCapacity(queue.count)
        var newCurrentIndex = -1
        var removedBefore = 0
        for (index, entry) in queue.enumerated() {
            if let fresh = byID[entry.id] {
                if index == oldIndex { newCurrentIndex = updated.count }
                if entry.id == loadedID, let cur = current, cur.source == .local,
                   let curURL = cur.url, FileManager.default.fileExists(atPath: curURL.path) {
                    // Keep the loaded instance (and its live URL) only while
                    // the file is still where the engine opened it. If the file
                    // was moved (playlist deleted / folder changed), use the
                    // refreshed entry with its new URL instead.
                    updated.append(cur)
                } else {
                    updated.append(fresh)
                }
            } else if let url = entry.url, FileManager.default.fileExists(atPath: url.path) {
                if index == oldIndex { newCurrentIndex = updated.count }
                updated.append(entry)
            } else if index < oldIndex {
                removedBefore += 1
            }
        }
        if updated.isEmpty {
            // Queue referenced only deleted files; leave the current entry so
            // a playing song is never cut off.
            if let current, let url = current.url, FileManager.default.fileExists(atPath: url.path) {
                queue = [current]
                queueIndex = 0
            }
            return
        }
        queue = updated
        if wasCurrent, newCurrentIndex >= 0 {
            queueIndex = newCurrentIndex
        } else if oldIndex >= 0 {
            queueIndex = max(0, min(updated.count - 1, oldIndex - removedBefore))
        } else {
            queueIndex = updated.isEmpty ? -1 : min(queueIndex, updated.count - 1)
        }
    }

    /// Removes deleted tracks from the queue. If the song that is playing was
    /// deleted, playback moves on to the next remaining song (or stops cleanly
    /// when the queue is empty) instead of pointing at a missing file.
    func dropTracks(_ ids: Set<UUID>) {
        guard !ids.isEmpty, !queue.isEmpty else { return }
        let currentIndex = queue.indices.contains(queueIndex) ? queueIndex : -1
        let wasCurrent = currentIndex >= 0 && ids.contains(queue[currentIndex].id)
        let wasPlayingNow = isPlaying
        var removedBefore = 0
        var remaining: [Track] = []
        remaining.reserveCapacity(queue.count)
        for (index, item) in queue.enumerated() {
            if ids.contains(item.id) {
                if index < currentIndex { removedBefore += 1 }
                continue
            }
            remaining.append(item)
        }
        guard wasCurrent else {
            if remaining.isEmpty {
                queue = []
                queueIndex = -1
                return
            }
            let newIndex = max(0, min(remaining.count - 1, queueIndex - removedBefore))
            queue = remaining
            queueIndex = newIndex
            return
        }
        if remaining.isEmpty {
            queue = []
            queueIndex = -1
            stopAndClear()
            return
        }
        let newIndex = max(0, min(remaining.count - 1, currentIndex - removedBefore))
        queue = remaining
        queueIndex = newIndex
        load(remaining[newIndex], resumeAfterLoad: wasPlayingNow)
    }

    private func stopAndClear() {
        loadToken += 1
        stopTicker()
        dsp = nil
        isPlaying = false
        endHandled = false
        if isGraphReady { engine.pause() }
        current = nil
        duration = 0
        position = 0
        onPosition?(0)
        updateNowPlaying()
    }

    func resetEQ() {
        eqGains = Array(repeating: 0, count: Self.controlFrequencies.count)
        preamp = 0
        applyEQ()
        persistState()
    }

    func applyPreset(gains: [Float], preamp: Float) {
        let converted: [Float]
        if gains.count == eqGains.count {
            converted = gains
        } else if gains.count == Self.legacyFrequencies.count {
            converted = Self.resample(gains, from: Self.legacyFrequencies)
        } else {
            return
        }
        eqGains = converted
        self.preamp = min(max(preamp, -15), 15)
        applyEQ()
        persistState()
    }

    private func configureBands() {
        for (index, frequency) in Self.bandFrequencies.enumerated() {
            let band = eq.bands[index]
            band.filterType = .parametric
            band.frequency = frequency
            band.bandwidth = 0.5
            band.gain = 0
            band.bypass = false
        }
        eq.globalGain = 0
    }

    private func applyEQ() {
        let flat = abs(preamp) < 0.05 && eqGains.allSatisfy { abs($0) < 0.05 }
        if !flat {
            for (index, frequency) in Self.bandFrequencies.enumerated() {
                eq.bands[index].gain = interpolatedGain(at: frequency)
            }
        }
        eq.globalGain = preamp
        // Bypass the 31-band unit entirely when the curve is flat: it saves a
        // lot of CPU (and heat) for the common neutral case.
        eq.bypass = !eqEnabled || flat
    }

    private func interpolatedGain(at frequency: Float) -> Float {
        let points = Self.controlFrequencies
        guard let first = points.first, let last = points.last else { return 0 }
        if frequency <= first { return eqGains.first ?? 0 }
        if frequency >= last { return eqGains.last ?? 0 }

        for index in 0..<(points.count - 1) {
            let low = points[index]
            let high = points[index + 1]
            guard frequency >= low, frequency <= high else { continue }
            let t = log(frequency / low) / log(high / low)
            return eqGains[index] + (eqGains[index + 1] - eqGains[index]) * t
        }
        return 0
    }

    // MARK: - Graph

    private func configureSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            print("audio session error: \(error)")
        }
    }

    /// Rebuilds `source -> EQ -> balance -> main mixer` for the file's format
    /// and starts the engine. The source node pulls audio from `PitchTempoDSP`.
    private func configureGraph(format: AVAudioFormat, dsp: PitchTempoDSP) {
        if isGraphReady {
            engine.stop()
            if let old = sourceNode {
                engine.disconnectNodeOutput(old)
                engine.detach(old)
                sourceNode = nil
            }
            engine.disconnectNodeOutput(eq)
            engine.disconnectNodeOutput(balanceMixer)
        }

        let source = AVAudioSourceNode(format: format) { [dsp] isSilence, _, frames, ablPtr in
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            return dsp.render(isSilence: isSilence, abl: abl, frames: Int(frames))
        }
        sourceNode = source
        engine.attach(source)
        engine.connect(source, to: eq, format: format)
        engine.connect(eq, to: balanceMixer, format: format)
        engine.connect(balanceMixer, to: engine.mainMixerNode, format: format)
        // Output level is the real device volume (SystemVolumeController); the
        // engine mixer stays at unity.
        engine.mainMixerNode.outputVolume = 1
        balanceMixer.pan = balance
        engine.prepare()
        do {
            try engine.start()
        } catch {
            print("engine start error: \(error)")
        }
        isGraphReady = true
    }

    // MARK: - Loading

    /// Decodes / opens the file and builds the DSP on a background thread, so
    /// tapping a song never blocks the main thread or the audio callback.
    private func load(_ track: Track, resumeAfterLoad: Bool = true) {
        guard let url = track.url else { return }
        loadToken += 1
        let token = loadToken
        stopTicker()
        isPlaying = false
        endHandled = false
        dsp = nil
        if isGraphReady { engine.pause() }

        let wantedRate = rate
        let wantedPitch = pitchSemitones
        Task.detached(priority: .userInitiated) { [weak self] in
            let prepared = PitchTempoDSP.prepare(url: url, rate: wantedRate, pitch: wantedPitch)
            await MainActor.run { [weak self] in
                self?.finishLoad(
                    prepared,
                    track: track,
                    token: token,
                    resumeAfterLoad: resumeAfterLoad
                )
            }
        }
    }

    private func finishLoad(
        _ prepared: PitchTempoDSP.Prepared?,
        track: Track,
        token: Int,
        resumeAfterLoad: Bool
    ) {
        guard token == loadToken else { return }
        guard let prepared else {
            print("unsupported audio format for \(track.title)")
            isPlaying = false
            return
        }
        let newDSP = prepared.dsp
        newDSP.setParameters(rate: rate, pitch: pitchSemitones)
        dsp = newDSP
        sampleRate = prepared.sampleRate
        totalFrames = AVAudioFramePosition(newDSP.totalFrames)
        current = track
        duration = prepared.duration
        position = 0
        onPosition?(0)

        configureGraph(format: prepared.format, dsp: newDSP)
        if resumeAfterLoad {
            startPlayback()
        } else {
            isPlaying = false
            stopTicker()
            if engine.isRunning { engine.pause() }
        }
        updateNowPlaying()
    }

    private func startPlayback() {
        guard let dsp else { return }
        _ = dsp
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                print("engine start error: \(error)")
            }
        }
        isPlaying = true
        startTicker()
    }

    private func handleTrackEnd() {
        endHandled = true
        switch repeatMode {
        case .one:
            endHandled = false
            position = 0
            onPosition?(0)
            dsp?.seek(toFrame: 0)
            startPlayback()
        case .all:
            if queueIndex + 1 < queue.count {
                queueIndex += 1
                load(queue[queueIndex])
            } else {
                queueIndex = 0
                load(queue[0])
            }
        case .off:
            if queueIndex + 1 < queue.count {
                queueIndex += 1
                load(queue[queueIndex])
            } else {
                isPlaying = false
                engine.pause()
                position = duration
                onPosition?(duration)
                stopTicker()
                updateNowPlaying()
            }
        }
    }

    // MARK: - Ticker

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 0.06
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard isPlaying, let dsp else { return }
        let snap = dsp.snapshot()
        let value = max(0, min(snap.frame / sampleRate, duration))
        position = value
        onPosition?(value)
        if snap.finished && !endHandled {
            handleTrackEnd()
        }
    }

    // MARK: - Lock screen

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist.isEmpty ? "Obelisk" : track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]

        // Use the cached 720px thumbnail: decoding the original full-size
        // artwork here blocked the main thread on every play / pause / seek.
        if let data = track.artworkData, let image = ArtworkCache.shared.image(for: data) {
            let artwork: MPMediaItemArtwork
            if let cached = artworkCache[track.id] {
                artwork = cached
            } else {
                artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                if artworkCache.count >= 24 { artworkCache.removeAll() }
                artworkCache[track.id] = artwork
            }
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
