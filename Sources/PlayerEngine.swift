import Foundation
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class PlayerEngine: ObservableObject {
    /// 31 physical bands, 1/3 octave, 20 Hz - 20 kHz.
    static let bandFrequencies: [Float] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160,
        200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600,
        2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000
    ]

    /// 20 control points shown on the vertical EQ curve.
    static let controlFrequencies: [Float] = [
        31, 43, 63, 87, 125, 175, 250, 350, 500, 700,
        1000, 1400, 2000, 2800, 4000, 5600, 8000, 11200, 16000, 20000
    ]

    static let controlLabels: [String] = [
        "31", "43", "63", "87", "125", "175", "250", "350", "500", "700",
        "1k", "1.4k", "2k", "2.8k", "4k", "5.6k", "8k", "11.2k", "16k", "20k"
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
    @Published var volume: Float = 1

    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let eq: AVAudioUnitEQ
    private let timePitch = AVAudioUnitTimePitch()
    private let balanceMixer = AVAudioMixerNode()

    private var file: AVAudioFile?
    private var sampleRate: Double = 44100
    private var startFrame: AVAudioFramePosition = 0
    private var totalFrames: AVAudioFramePosition = 0
    private var queue: [Track] = []
    private var queueIndex = -1
    private var ticker: Timer?
    private var generation = 0
    private var isGraphReady = false
    private var connectedFormat: AVAudioFormat?
    private var artworkCache: [UUID: MPMediaItemArtwork] = [:]

    private enum DefaultsKey {
        static let eqGains = "player.eqGains"
        static let eqEnabled = "player.eqEnabled"
        static let preamp = "player.preamp"
        static let balance = "player.balance"
        static let rate = "player.rate"
        static let pitch = "player.pitch"
        static let volume = "player.volume"
    }

    init() {
        eq = AVAudioUnitEQ(numberOfBands: Self.bandFrequencies.count)
        engine.attach(player)
        engine.attach(eq)
        engine.attach(timePitch)
        engine.attach(balanceMixer)

        // Remembered between launches (plain state, not an EQ preset).
        loadPersistedState()
        configureBands()
        configureSession()
        configureRemoteCommands()
        // 32 is the maximum overlap of the time/pitch unit and gives the
        // fewest artefacts whenever pitch or rate is actually shifted.
        timePitch.overlap = 32
        updateTimePitch()
        applyEQ()
    }

    // MARK: - Persistence

    private func loadPersistedState() {
        let defaults = UserDefaults.standard
        if let stored = defaults.array(forKey: DefaultsKey.eqGains) as? [Double],
           stored.count == Self.controlFrequencies.count {
            eqGains = stored.map { Float($0) }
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
            rate = min(max(Float(defaults.double(forKey: DefaultsKey.rate)), 0.25), 4)
        }
        if defaults.object(forKey: DefaultsKey.pitch) != nil {
            pitchSemitones = min(max(Float(defaults.double(forKey: DefaultsKey.pitch)), -24), 24)
        }
        if defaults.object(forKey: DefaultsKey.volume) != nil {
            volume = min(max(Float(defaults.double(forKey: DefaultsKey.volume)), 0), 1)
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
        defaults.set(Double(volume), forKey: DefaultsKey.volume)
    }

    // MARK: - Playback API

    func play(_ track: Track, queue newQueue: [Track]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            queue = newQueue
            queueIndex = newQueue.firstIndex(where: { $0.id == track.id }) ?? 0
        } else if queue.isEmpty {
            queue = [track]
            queueIndex = 0
        }
        load(track)
    }

    func togglePlayPause() {
        guard file != nil else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            stopTicker()
        } else {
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
        guard file != nil else { return }
        let wasPlaying = isPlaying
        let clamped = max(0, min(time, duration))
        startFrame = AVAudioFramePosition(clamped * sampleRate)
        position = clamped
        onPosition?(clamped)
        generation += 1
        player.stop()
        if wasPlaying {
            startPlayback()
        }
        updateNowPlaying()
    }

    // MARK: - Tempo / pitch

    func setRate(_ value: Float) {
        rate = min(max(value, 0.25), 4.0)
        updateTimePitch()
        persistState()
    }

    func setPitch(_ semitones: Float) {
        // Round to 0.01 st so slider float noise never reaches the audio unit.
        pitchSemitones = (min(max(semitones, -24), 24) * 100).rounded() / 100
        updateTimePitch()
        persistState()
    }

    /// The time/pitch unit is a phase vocoder: even at neutral settings it
    /// colours the sound ("canned" audio). Bypass it unless it is needed.
    private func updateTimePitch() {
        timePitch.rate = rate
        timePitch.pitch = pitchSemitones * 100
        let neutral = abs(rate - 1) < 0.001 && abs(pitchSemitones) < 0.001
        timePitch.bypass = neutral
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

    func setEQEnabled(_ enabled: Bool) {
        eqEnabled = enabled
        eq.bypass = !enabled
        persistState()
    }

    func setPreamp(_ value: Float) {
        preamp = min(max(value, -15), 15)
        eq.globalGain = preamp
        persistState()
    }

    func setBalance(_ value: Float) {
        balance = min(max(value, -1), 1)
        balanceMixer.pan = balance
        persistState()
    }

    func setVolume(_ value: Float) {
        volume = min(max(value, 0), 1)
        engine.mainMixerNode.outputVolume = volume
        persistState()
    }

    func updateMetadata(_ track: Track) {
        if let index = queue.firstIndex(where: { $0.id == track.id }) {
            queue[index] = track
        }
        guard current?.id == track.id else { return }
        current = track
        updateNowPlaying()
    }

    func resetEQ() {
        eqGains = Array(repeating: 0, count: Self.controlFrequencies.count)
        preamp = 0
        eq.globalGain = 0
        applyEQ()
        persistState()
    }

    func applyPreset(gains: [Float], preamp: Float) {
        guard gains.count == Self.controlFrequencies.count else { return }
        eqGains = gains
        self.preamp = preamp
        eq.globalGain = preamp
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
        for (index, frequency) in Self.bandFrequencies.enumerated() {
            eq.bands[index].gain = interpolatedGain(at: frequency)
        }
        eq.globalGain = preamp
        eq.bypass = !eqEnabled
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

    private func configureGraph(format: AVAudioFormat) {
        if isGraphReady, let connectedFormat, Self.sameFormat(connectedFormat, format) {
            engine.mainMixerNode.outputVolume = volume
            balanceMixer.pan = balance
            if !engine.isRunning {
                try? engine.start()
            }
            return
        }

        if isGraphReady {
            engine.stop()
            engine.disconnectNodeOutput(player)
            engine.disconnectNodeOutput(eq)
            engine.disconnectNodeOutput(timePitch)
            engine.disconnectNodeOutput(balanceMixer)
        }

        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: timePitch, format: format)
        engine.connect(timePitch, to: balanceMixer, format: format)
        engine.connect(balanceMixer, to: engine.mainMixerNode, format: format)

        do {
            try engine.start()
        } catch {
            print("engine start error: \(error)")
        }
        isGraphReady = true
        connectedFormat = format
        engine.mainMixerNode.outputVolume = volume
        balanceMixer.pan = balance
    }

    private static func sameFormat(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    // MARK: - Loading

    private func load(_ track: Track) {
        guard let url = track.url else { return }
        player.stop()
        stopTicker()

        do {
            let audioFile = try AVAudioFile(forReading: url)
            file = audioFile
            sampleRate = audioFile.processingFormat.sampleRate
            totalFrames = audioFile.length
            startFrame = 0
            current = track
            duration = Double(totalFrames) / sampleRate
            position = 0
            onPosition?(0)

            configureGraph(format: audioFile.processingFormat)
            startPlayback()
            updateNowPlaying()
        } catch {
            print("load error for \(track.title): \(error)")
        }
    }

    private func startPlayback() {
        guard let file else { return }
        let remaining = totalFrames - startFrame
        guard remaining > 0 else { return }

        generation += 1
        let token = generation

        player.stop()
        player.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(remaining),
            at: nil
        ) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.handleTrackEnd()
            }
        }

        updateTimePitch()
        player.play()

        isPlaying = true
        startTicker()
    }

    private func handleTrackEnd() {
        switch repeatMode {
        case .one:
            startFrame = 0
            position = 0
            onPosition?(0)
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
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard isPlaying,
              let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else { return }

        let offset = Double(startFrame) / sampleRate
        let seconds = offset + Double(playerTime.sampleTime) / playerTime.sampleRate
        let value = max(0, min(seconds, duration))
        position = value
        onPosition?(value)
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
            MPMediaItemPropertyArtist: track.artist.isEmpty ? "Aimpish" : track.artist,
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
