import Foundation
import AVFoundation
import os

/// Small unfair-lock wrapper used to hand parameter changes between the main
/// thread and the real-time render thread.
final class UnfairLock {
    private let ptr: UnsafeMutablePointer<os_unfair_lock>

    init() {
        ptr = .allocate(capacity: 1)
        ptr.initialize(to: os_unfair_lock())
    }

    deinit {
        ptr.deinitialize(count: 1)
        ptr.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(ptr) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(ptr) }
}

/// Real-time pitch / tempo processor for local files.
///
/// Apple's `AVAudioUnitTimePitch` (`kAudioUnitSubType_NewTimePitch`) smears
/// transients and colours the sound, and its quality regressed on modern iOS.
/// The player therefore runs its own time-domain DSP, modelled on the classic
/// WSOLA pipeline:
///
///     file -> WSOLA stretch (factor p / rate) -> resample (ratio p) -> out
///
/// where `p = 2^(semitones / 12)`. Pitch is exact in equal-tempered semitones
/// and tempo is independent of pitch. At neutral settings (rate 1, pitch 0)
/// the DSP is bypassed completely and raw file frames are passed through.
///
/// Threading: `setParameters` / `seek` / `snapshot` may be called from any
/// thread (they only touch lock-protected mailbox fields). Everything else is
/// owned by the render thread. File I/O happens on the render thread from a
/// preallocated read-ahead cache.
final class PitchTempoDSP {
    // MARK: - Immutable configuration

    let sampleRate: Double
    let totalFrames: Int64
    let channels: Int

    private let file: AVAudioFile?
    private let pcmData: UnsafeMutablePointer<Float>?
    private let pcmFrames: Int64
    private let pcmStride: Int
    private let scratch: AVAudioPCMBuffer
    private let ioChunk = 8192

    private let cacheCap: Int
    private let cacheData: UnsafeMutablePointer<Float>   // (channels + 1) rows of cacheCap
    private let cacheMono: Int                            // row index of the mono downmix

    private let overlap: Int                              // crossfade length (12 ms)
    private let seqMax: Int                               // upper bound of the WSOLA sequence length
    private let filtData: UnsafeMutablePointer<Float>     // channels rows of seqMax

    private let ringCap: Int
    private let ringMask: Int
    private let ringData: UnsafeMutablePointer<Float>     // channels rows of ringCap
    private let midData: UnsafeMutablePointer<Float>      // channels rows of overlap
    private let midMono: UnsafeMutablePointer<Float>      // overlap

    // MARK: - Mailbox (lock protected)

    private let lock = UnfairLock()
    private var pendingSeek: Int64?
    private var reqRate: Float = 1
    private var reqPitch: Float = 0
    private var reqVersion = 1
    private var appliedVersion = 0
    private var snapshotPos: Double = 0
    private var snapshotFinished = false

    // MARK: - Render-thread state

    private var neutralMode = true

    // Playback parameters
    private var pitchRatio: Double = 1
    private var tempoST: Double = 1          // input frames consumed per stretched-stream frame
    private var seqLen = 0
    private var seekLen = 0
    private var chunkLen = 0
    private var nominalSkip: Double = 0

    // Anti-alias low-pass (two cascaded biquads, 4th-order Butterworth).
    // Only active when the stretch ratio is > 1 (pitch shifted up / sped up),
    // where resampling would otherwise fold the top of the spectrum.
    private var aaEnabled = false
    private var aa1b0: Float = 1, aa1b1: Float = 0, aa1b2: Float = 0, aa1a1: Float = 0, aa1a2: Float = 0
    private var aa2b0: Float = 1, aa2b1: Float = 0, aa2b2: Float = 0, aa2a1: Float = 0, aa2a2: Float = 0

    // WSOLA pipeline
    private var pipelineAnchor: Int64 = 0
    private var cursor: Int64 = 0
    private var skipFrac: Double = 0
    private var hopsDone = 0
    private var ended = false
    private var finished = false

    /// Stretched stream: valid indices are `0 ..< zCount`.
    private var zCount: Int64 = 0
    /// Next stretched-stream position the resampler will read.
    private var zPos: Double = 0
    /// Input position mapping: input = posBase + tempoST * (zPos - zBase).
    private var posBase: Double = 0
    private var zBase: Double = 0
    /// Raw pass-through position (neutral mode).
    private var rawPos: Int64 = 0

    // Read-ahead cache (render thread only)
    private var cacheStart: Int64 = 0
    private var cacheCount = 0
    private var fileNextFrame: Int64 = -1

    // MARK: - Lifecycle

    /// Result of preparing a file off the main thread: the DSP already owns
    /// its (preloaded) audio, so graph setup on the main actor is cheap.
    struct Prepared {
        let dsp: PitchTempoDSP
        let format: AVAudioFormat
        let sampleRate: Double
        let duration: TimeInterval
    }

    /// Keeps preloading bounded: roughly 160 MB of Float samples (about 8
    /// minutes of 44.1 kHz stereo). Longer files use the streaming fallback.
    static let preloadByteLimit = 160 * 1024 * 1024

    convenience init?(file: AVAudioFile, rate: Float, pitch: Float) {
        self.init(
            file: file,
            pcm: nil,
            pcmFrames: 0,
            pcmStride: 0,
            format: file.processingFormat,
            rate: rate,
            pitch: pitch
        )
    }

    convenience init?(
        pcm: UnsafeMutablePointer<Float>,
        pcmFrames: Int64,
        pcmStride: Int,
        format: AVAudioFormat,
        rate: Float,
        pitch: Float
    ) {
        self.init(
            file: nil,
            pcm: pcm,
            pcmFrames: pcmFrames,
            pcmStride: pcmStride,
            format: format,
            rate: rate,
            pitch: pitch
        )
    }

    /// Reads the whole file into a contiguous Float buffer off the render
    /// thread, so playback never performs file I/O inside the audio callback.
    static func preload(
        url: URL
    ) -> (pcm: UnsafeMutablePointer<Float>, frames: Int64, stride: Int, format: AVAudioFormat)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = file.processingFormat
        let sr = fmt.sampleRate
        let ch = Int(fmt.channelCount)
        guard sr >= 8000, ch >= 1, ch <= 8,
              fmt.commonFormat == .pcmFormatFloat32, !fmt.isInterleaved else { return nil }
        let capacity = Int64(file.length)
        let maxFrames = Int64(preloadByteLimit / max(1, ch * MemoryLayout<Float>.size))
        guard capacity > 0, capacity <= maxFrames else { return nil }
        guard let scratch = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(ioChunkSize)) else {
            return nil
        }
        let stride = Int(capacity)
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: stride * ch)
        var written = 0
        while true {
            scratch.frameLength = 0
            do {
                try file.read(into: scratch, frameCount: AVAudioFrameCount(ioChunkSize))
            } catch {
                break
            }
            let got = Int(scratch.frameLength)
            if got <= 0 { break }
            guard written + got <= stride, let src = scratch.floatChannelData else { break }
            let srcCh = Int(scratch.format.channelCount)
            for c in 0..<ch {
                let s = src[min(c, max(0, srcCh - 1))]
                let d = buf + c * stride + written
                d.update(from: s, count: got)
            }
            written += got
            if got < ioChunkSize { break }
        }
        guard written > 0 else {
            buf.deallocate()
            return nil
        }
        return (buf, Int64(written), stride, fmt)
    }

    private static let ioChunkSize = 32768

    /// Prepares a local file for playback on a background thread.
    static func prepare(url: URL, rate: Float, pitch: Float) -> Prepared? {
        if let pre = preload(url: url) {
            if let dsp = PitchTempoDSP(
                pcm: pre.pcm,
                pcmFrames: pre.frames,
                pcmStride: pre.stride,
                format: pre.format,
                rate: rate,
                pitch: pitch
            ) {
                return Prepared(
                    dsp: dsp,
                    format: pre.format,
                    sampleRate: pre.format.sampleRate,
                    duration: Double(pre.frames) / pre.format.sampleRate
                )
            }
            pre.pcm.deallocate()
        }
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = file.processingFormat
        guard let dsp = PitchTempoDSP(file: file, rate: rate, pitch: pitch) else { return nil }
        let sr = fmt.sampleRate
        return Prepared(
            dsp: dsp,
            format: fmt,
            sampleRate: sr,
            duration: sr > 0 ? Double(file.length) / sr : 0
        )
    }

    private init?(
        file: AVAudioFile?,
        pcm: UnsafeMutablePointer<Float>?,
        pcmFrames: Int64,
        pcmStride: Int,
        format: AVAudioFormat,
        rate: Float,
        pitch: Float
    ) {
        let sr = format.sampleRate
        let ch = Int(format.channelCount)
        let total = pcm != nil ? pcmFrames : (file?.length ?? 0)
        guard sr >= 8000, ch >= 1, ch <= 8, total > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
            return nil
        }

        self.file = file
        self.pcmData = pcm
        self.pcmFrames = pcmFrames
        self.pcmStride = pcmStride
        self.scratch = scratch
        self.sampleRate = sr
        self.channels = ch
        self.totalFrames = total
        self.overlap = max(16, Int(sr * 0.012))
        self.cacheCap = max(32768, Int(sr * 0.12) + 512)
        self.cacheMono = ch
        // Largest WSOLA sequence happens when the stretch tempo is clamped to 0.5 (90 ms).
        self.seqMax = max(2 * self.overlap + 64, Int(sr * 0.090))

        let cache = UnsafeMutablePointer<Float>.allocate(capacity: (ch + 1) * cacheCap)
        cache.initialize(repeating: 0, count: (ch + 1) * cacheCap)
        self.cacheData = cache

        let filt = UnsafeMutablePointer<Float>.allocate(capacity: ch * seqMax)
        filt.initialize(repeating: 0, count: ch * seqMax)
        self.filtData = filt

        let chunkMax = seqMax - overlap
        var cap = 64
        while cap < 2 * chunkMax + 64 { cap <<= 1 }
        self.ringCap = cap
        self.ringMask = cap - 1

        let ring = UnsafeMutablePointer<Float>.allocate(capacity: ch * cap)
        ring.initialize(repeating: 0, count: ch * cap)
        self.ringData = ring

        let mid = UnsafeMutablePointer<Float>.allocate(capacity: ch * overlap)
        mid.initialize(repeating: 0, count: ch * overlap)
        self.midData = mid

        let midMono = UnsafeMutablePointer<Float>.allocate(capacity: overlap)
        midMono.initialize(repeating: 0, count: overlap)
        self.midMono = midMono

        reqRate = rate
        reqPitch = pitch
        neutralMode = Self.isNeutral(rate: rate, pitch: pitch)
        recomputeParameters(rate: rate, pitch: pitch)
        resetPipeline(anchor: 0)
        appliedVersion = reqVersion
        snapshotPos = 0
        snapshotFinished = false
    }

    deinit {
        cacheData.deallocate()
        filtData.deallocate()
        ringData.deallocate()
        midData.deallocate()
        midMono.deallocate()
        pcmData?.deallocate()
    }

    private static func isNeutral(rate: Float, pitch: Float) -> Bool {
        abs(rate - 1) < 0.0005 && abs(pitch) < 0.0005
    }

    // MARK: - Public mailbox API

    func setParameters(rate: Float, pitch: Float) {
        lock.lock()
        reqRate = rate
        reqPitch = pitch
        reqVersion += 1
        lock.unlock()
    }

    func seek(toFrame frame: Int64) {
        let clamped = max(0, min(frame, totalFrames))
        lock.lock()
        pendingSeek = clamped
        snapshotPos = Double(clamped)
        snapshotFinished = false
        lock.unlock()
    }

    func snapshot() -> (frame: Double, finished: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (snapshotPos, snapshotFinished)
    }

    // MARK: - Render entry point

    func render(
        isSilence: UnsafeMutablePointer<ObjCBool>,
        abl: UnsafeMutableAudioBufferListPointer,
        frames: Int
    ) -> OSStatus {
        let bufferCount = abl.count
        for b in 0..<bufferCount {
            if let data = abl[b].mData {
                let dst = data.assumingMemoryBound(to: Float.self)
                let n = min(frames, Int(abl[b].mDataByteSize) / MemoryLayout<Float>.size)
                if n > 0 { dst.update(repeating: 0, count: n) }
            }
        }
        isSilence.pointee = false

        lock.lock()
        if let target = pendingSeek {
            pendingSeek = nil
            resetPipeline(anchor: target)
        }
        if appliedVersion != reqVersion {
            applyPendingConfig()
        }
        let neutral = neutralMode
        lock.unlock()

        if frames > 0, bufferCount > 0 {
            if neutral {
                renderNeutral(abl: abl, frames: frames)
            } else {
                renderStretched(abl: abl, frames: frames)
            }
        }

        lock.lock()
        snapshotPos = currentInputPos()
        snapshotFinished = finished
        lock.unlock()
        return noErr
    }

    // MARK: - Configuration (render thread)

    private func recomputeParameters(rate: Float, pitch: Float) {
        let pr = pow(2.0, Double(pitch) / 12.0)
        pitchRatio = pr
        // Input frames consumed per output frame of the stretched stream.
        tempoST = min(max(Double(rate) / pr, 0.02), 50.0)
        let clamped = min(max(tempoST, 0.5), 2.0)
        let k = (clamped - 0.5) / 1.5
        seqLen = max(2 * overlap + 64, Int(sampleRate * (90.0 - 50.0 * k) / 1000.0))
        seekLen = max(32, Int(sampleRate * (20.0 - 5.0 * k) / 1000.0))
        chunkLen = seqLen - overlap
        nominalSkip = tempoST * Double(chunkLen)

        // Anti-alias filter: cutoff 0.42 * sr / pr (always below the post-resample Nyquist).
        aaEnabled = pr > 1.03
        if aaEnabled {
            let fc = min(0.42 * sampleRate / pr, 0.45 * sampleRate)
            let w0 = 2.0 * Double.pi * fc / sampleRate
            let cw = cos(w0)
            let sw = sin(w0)
            setBiquad(q: 0.54119610, cw: cw, sw: sw, b0: &aa1b0, b1: &aa1b1, b2: &aa1b2, a1: &aa1a1, a2: &aa1a2)
            setBiquad(q: 1.30656296, cw: cw, sw: sw, b0: &aa2b0, b1: &aa2b1, b2: &aa2b2, a1: &aa2a1, a2: &aa2a2)
        }
    }

    private func setBiquad(
        q: Double, cw: Double, sw: Double,
        b0: inout Float, b1: inout Float, b2: inout Float, a1: inout Float, a2: inout Float
    ) {
        let alpha = sw / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = Float(((1.0 - cw) * 0.5) / a0)
        b1 = Float((1.0 - cw) / a0)
        b2 = b0
        a1 = Float((-2.0 * cw) / a0)
        a2 = Float((1.0 - alpha) / a0)
    }

    private func applyPendingConfig() {
        let newRate = reqRate
        let newPitch = reqPitch
        let newNeutral = Self.isNeutral(rate: newRate, pitch: newPitch)
        if newNeutral != neutralMode {
            let pos = currentInputPos()
            neutralMode = newNeutral
            recomputeParameters(rate: newRate, pitch: newPitch)
            resetPipeline(anchor: Int64(pos.rounded()))
        } else {
            // Same mode: keep the position mapping continuous across the tempo change.
            let pos = currentInputPos()
            let zp = zPos
            recomputeParameters(rate: newRate, pitch: newPitch)
            posBase = pos
            zBase = zp
        }
        appliedVersion = reqVersion
    }

    private func resetPipeline(anchor: Int64) {
        let a = max(0, min(anchor, totalFrames))
        pipelineAnchor = a
        rawPos = a
        zCount = 0
        zPos = 0
        posBase = Double(a)
        zBase = 0
        hopsDone = 0
        ended = false
        finished = false
        cursor = a
        skipFrac = 0
    }

    private func currentInputPos() -> Double {
        let total = Double(totalFrames)
        if neutralMode {
            return min(max(Double(rawPos), 0), total)
        }
        let p = posBase + tempoST * (zPos - zBase)
        return min(max(p, 0), total)
    }

    // MARK: - Neutral pass-through

    private func renderNeutral(abl: UnsafeMutableAudioBufferListPointer, frames: Int) {
        let chOut = min(channels, abl.count)
        var offset = 0
        while offset < frames {
            let pos = rawPos
            if pos >= totalFrames { finished = true; break }
            let want = min(frames - offset, cacheCap)
            let avail = cacheFill(start: pos, count: want)
            if avail <= 0 { finished = true; break }
            let base = Int(pos - cacheStart)
            for c in 0..<chOut {
                guard let raw = abl[c].mData else { continue }
                let dst = raw.assumingMemoryBound(to: Float.self) + offset
                let src = cacheData + c * cacheCap + base
                dst.update(from: UnsafePointer(src), count: avail)
            }
            rawPos += Int64(avail)
            offset += avail
            if avail < want { finished = true; break }
        }
        if rawPos >= totalFrames { finished = true }
    }

    // MARK: - Resampling of the stretched stream

    private func renderStretched(abl: UnsafeMutableAudioBufferListPointer, frames: Int) {
        let chOut = min(channels, abl.count)
        var offset = 0
        while offset < frames {
            let i = Int64(zPos.rounded(.down))
            if ended && i >= zCount {
                finished = true
                break
            }
            while zCount < i + 3 && !ended {
                produceHop()
            }
            if i >= zCount {
                finished = true
                break
            }

            // Catmull-Rom interpolation between z[i-1], z[i], z[i+1], z[i+2].
            let frac = Float(zPos - Double(i))
            let f2 = frac * frac
            let f3 = f2 * frac
            let w0 = -0.5 * frac + f2 - 0.5 * f3
            let w1 = 1.0 - 2.5 * f2 + 1.5 * f3
            let w2 = 0.5 * frac + 2.0 * f2 - 1.5 * f3
            let w3 = -0.5 * f2 + 0.5 * f3

            for c in 0..<chOut {
                guard let raw = abl[c].mData else { continue }
                let ring = ringData + c * ringCap
                let y0 = ringValue(ring, i - 1)
                let y1 = ringValue(ring, i)
                let y2 = ringValue(ring, i + 1)
                let y3 = ringValue(ring, i + 2)
                raw.assumingMemoryBound(to: Float.self)[offset] =
                    w0 * y0 + w1 * y1 + w2 * y2 + w3 * y3
            }
            zPos += pitchRatio
            offset += 1
        }
    }

    @inline(__always)
    private func ringValue(_ ring: UnsafeMutablePointer<Float>, _ index: Int64) -> Float {
        if index < 0 { return zCount > 0 ? ring[0] : 0 }
        if index >= zCount { return 0 }
        return ring[Int(index) & ringMask]
    }

    // MARK: - WSOLA

    private func produceHop() {
        if ended { return }
        if hopsDone == 0 {
            produceFirstHop()
        } else {
            produceSteadyHop()
        }
    }

    /// Reads `count` frames of channel `c` from the cache (starting at cache
    /// index `base`), zero-fills anything past the available `filled` frames
    /// and applies the anti-alias low-pass, writing into `filtData[c]`.
    private func prepareSegment(channel c: Int, base: Int, filled: Int, count: Int) {
        let out = filtData + c * seqMax
        let src = cacheData + c * cacheCap + base
        let n = min(filled, count)
        if n > 0 {
            if aaEnabled {
                var s1z1: Float = 0, s1z2: Float = 0
                var s2z1: Float = 0, s2z2: Float = 0
                let b10 = aa1b0, b11 = aa1b1, b12 = aa1b2, a11 = aa1a1, a12 = aa1a2
                let b20 = aa2b0, b21 = aa2b1, b22 = aa2b2, a21 = aa2a1, a22 = aa2a2
                for i in 0..<n {
                    let x = src[i]
                    let y1 = b10 * x + s1z1
                    s1z1 = b11 * x - a11 * y1 + s1z2
                    s1z2 = b12 * x - a12 * y1
                    let y2 = b20 * y1 + s2z1
                    s2z1 = b21 * y1 - a21 * y2 + s2z2
                    s2z2 = b22 * y1 - a22 * y2
                    out[i] = y2
                }
            } else {
                out.update(from: UnsafePointer(src), count: n)
            }
        }
        if n < count {
            (out + n).update(repeating: 0, count: count - n)
        }
    }

    private func produceFirstHop() {
        let a = pipelineAnchor
        if a >= totalFrames {
            ended = true
            return
        }
        let outFrames = chunkLen - overlap
        let filled = cacheFill(start: a, count: chunkLen)
        let base = filled > 0 ? Int(a - cacheStart) : 0
        let zBaseInt = Int(zCount)
        for c in 0..<channels {
            prepareSegment(channel: c, base: base, filled: filled, count: chunkLen)
            let seg = filtData + c * seqMax
            let ring = ringData + c * ringCap
            let mb = midData + c * overlap
            for j in 0..<outFrames {
                ring[(zBaseInt + j) & ringMask] = seg[j]
            }
            for j in 0..<overlap {
                mb[j] = seg[outFrames + j]
            }
        }
        updateMidMono()
        zCount += Int64(outFrames)
        hopsDone = 1
        // Compensate the un-emitted initial crossfade segment.
        let adv = tempoST * Double(outFrames)
        let ai = adv.rounded(.down)
        cursor = a + Int64(ai)
        skipFrac = adv - ai
    }

    private func produceSteadyHop() {
        let maxOff = Int(totalFrames - cursor - Int64(seqLen))
        if maxOff < 0 { flushHop(); return }
        let eff = max(1, min(seekLen, maxOff + 1))
        let need = seqLen + eff - 1
        let filled = cacheFill(start: cursor, count: need)
        if filled < need { flushHop(); return }

        let base = Int(cursor - cacheStart)
        let mono = cacheData + cacheMono * cacheCap + base
        let best = bestOffset(mono: UnsafePointer(mono), eff: eff)
        let tBase = base + best
        let zBaseInt = Int(zCount)
        let rawLen = seqLen - 2 * overlap
        let invOvl = 1.0 / Float(overlap)

        for c in 0..<channels {
            prepareSegment(channel: c, base: tBase, filled: seqLen, count: seqLen)
            let seg = filtData + c * seqMax
            let ring = ringData + c * ringCap
            let mb = midData + c * overlap

            // Crossfade the previous continuation with the new segment.
            for j in 0..<overlap {
                let f = Float(j) * invOvl
                let a = mb[j]
                let b = seg[j]
                ring[(zBaseInt + j) & ringMask] = a + (b - a) * f
            }

            // Raw body of the new segment, written with ring wrap-around.
            let rawDst = zBaseInt + overlap
            var j = 0
            while j < rawLen {
                let slot = (rawDst + j) & ringMask
                let run = min(rawLen - j, ringCap - slot)
                (ring + slot).update(from: UnsafePointer(seg + overlap + j), count: run)
                j += run
            }

            // Remember the natural continuation for the next hop.
            mb.update(from: UnsafePointer(seg + seqLen - overlap), count: overlap)
        }
        updateMidMono()
        zCount += Int64(chunkLen)
        hopsDone += 1
        skipFrac += nominalSkip
        let adv = skipFrac.rounded(.down)
        skipFrac -= adv
        cursor += Int64(adv)
    }

    /// Fade out the pending continuation and end the stream.
    private func flushHop() {
        let zBaseInt = Int(zCount)
        let denom = Float(max(1, overlap - 1))
        for c in 0..<channels {
            let ring = ringData + c * ringCap
            let mb = midData + c * overlap
            for j in 0..<overlap {
                let fade = Float(overlap - 1 - j) / denom
                ring[(zBaseInt + j) & ringMask] = mb[j] * fade
            }
        }
        zCount += Int64(overlap)
        ended = true
    }

    private func updateMidMono() {
        let len = overlap
        if channels == 1 {
            for j in 0..<len { midMono[j] = midData[j] }
        } else {
            let l = midData
            let r = midData + overlap
            for j in 0..<len { midMono[j] = 0.5 * (l[j] + r[j]) }
        }
    }

    /// Coarse-to-fine normalized cross-correlation search for the input
    /// segment that best continues the previously emitted audio.
    private func bestOffset(mono: UnsafePointer<Float>, eff: Int) -> Int {
        let denom = Float(eff)
        var best = 0
        var bestScore = -Float.greatestFiniteMagnitude
        var i = 0
        while i < eff {
            let s = score(mono + i, offset: i, eff: eff, denom: denom)
            if s > bestScore { bestScore = s; best = i }
            i += 8
        }
        let lo = max(0, best - 7)
        let hi = min(eff - 1, best + 7)
        if lo <= hi {
            for j in lo...hi where j != best {
                let s = score(mono + j, offset: j, eff: eff, denom: denom)
                if s > bestScore { bestScore = s; best = j }
            }
        }
        return best
    }

    @inline(__always)
    private func score(_ cand: UnsafePointer<Float>, offset i: Int, eff: Int, denom: Float) -> Float {
        let len = overlap
        let mid = UnsafePointer(midMono)
        var corr: Float = 0
        var norm: Float = 0
        var j = 0
        while j < len {
            let a = cand[j]
            corr += a * mid[j]
            norm += a * a
            j += 1
        }
        // SoundTouch heuristics: mild preference for offsets near the middle
        // of the search range and a small bias against near-silent matches.
        let tmp = (2.0 * Float(i) - Float(eff)) / denom
        return (corr / sqrt(max(norm, 1e-9)) + 0.1) * (1.0 - 0.25 * tmp * tmp)
    }

    // MARK: - File read-ahead cache

    /// Makes `count` frames starting at `start` available and returns how many
    /// of them actually are (less than `count` only at end of file).
    @discardableResult
    private func cacheFill(start: Int64, count: Int) -> Int {
        let wantCount = min(count, cacheCap)
        let need = Int64(wantCount)
        if cacheCount > 0 {
            let haveEnd = cacheStart + Int64(cacheCount)
            if start >= cacheStart && start < haveEnd {
                if start + need <= haveEnd {
                    return Int(min(need, haveEnd - start))
                }
                let keep = Int(haveEnd - start)
                let shift = Int(start - cacheStart)
                for c in 0...channels {
                    let row = cacheData + c * cacheCap
                    memmove(row, row + shift, keep * MemoryLayout<Float>.size)
                }
                cacheStart = start
                cacheCount = keep
            } else {
                cacheStart = start
                cacheCount = 0
            }
        } else {
            cacheStart = start
            cacheCount = 0
        }

        if let pcm = pcmData {
            // Render-thread reads come straight from memory: no syscalls, no
            // AVAudioFile seeks inside the real-time audio callback.
            while Int64(cacheCount) < need {
                let readPos = cacheStart + Int64(cacheCount)
                guard readPos >= 0, readPos < pcmFrames else { break }
                let want = Int(min(Int64(need) - Int64(cacheCount), pcmFrames - readPos))
                guard want > 0 else { break }
                let dstBase = cacheCount
                let srcBase = Int(readPos)
                for c in 0..<channels {
                    let dst = cacheData + c * cacheCap + dstBase
                    dst.update(from: pcm + c * pcmStride + srcBase, count: want)
                }
                let mono = cacheData + cacheMono * cacheCap + dstBase
                if channels == 1 {
                    mono.update(from: cacheData + dstBase, count: want)
                } else {
                    let l = cacheData + dstBase
                    let r = cacheData + cacheCap + dstBase
                    for i in 0..<want { mono[i] = 0.5 * (l[i] + r[i]) }
                }
                cacheCount += want
            }
            let haveEnd = cacheStart + Int64(cacheCount)
            return max(0, min(Int(haveEnd - start), wantCount))
        }

        guard let file = file else { return 0 }
        while Int64(cacheCount) < need {
            let want = Int(min(Int64(ioChunk), need - Int64(cacheCount)))
            let readPos = cacheStart + Int64(cacheCount)
            if fileNextFrame != readPos {
                file.framePosition = readPos
            }
            scratch.frameLength = 0
            do {
                try file.read(into: scratch, frameCount: AVAudioFrameCount(want))
            } catch {
                break
            }
            let got = Int(scratch.frameLength)
            if got == 0 { break }
            guard let src0 = scratch.floatChannelData else { break }
            let srcChannels = Int(scratch.format.channelCount)
            let dstBase = cacheCount
            for c in 0..<channels {
                let dst = cacheData + c * cacheCap + dstBase
                let src = src0[min(c, max(0, srcChannels - 1))]
                dst.update(from: UnsafePointer(src), count: got)
            }
            let mono = cacheData + cacheMono * cacheCap + dstBase
            if channels == 1 {
                mono.update(from: UnsafePointer(cacheData + dstBase), count: got)
            } else {
                let l = cacheData + dstBase
                let r = cacheData + cacheCap + dstBase
                for i in 0..<got { mono[i] = 0.5 * (l[i] + r[i]) }
            }
            cacheCount += got
            fileNextFrame = readPos + Int64(got)
            if got < want { break }
        }

        let haveEnd = cacheStart + Int64(cacheCount)
        return max(0, min(Int(haveEnd - start), wantCount))
    }
}
