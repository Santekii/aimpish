import Foundation
import AVFoundation
import CoreMedia

/// "Restore song": re-encodes a broken local file (audio plays from the start
/// but seeking does not work) through AVAssetReader -> AVAssetWriter into a
/// clean, indexed M4A. The decoder reads sequentially, which usually still
/// works on damaged MP3s, and the new container gets a valid seek table.
enum MediaRecovery {
    static func recover(from source: URL, to destination: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = recoverSync(from: source, to: destination)
                continuation.resume(returning: ok)
            }
        }
    }

    private static func recoverSync(from source: URL, to destination: URL) -> Bool {
        try? FileManager.default.removeItem(at: destination)

        let asset = AVURLAsset(url: source)
        guard let track = asset.tracks(withMediaType: .audio).first else { return false }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return false
        }

        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: pcmSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return false }
        reader.add(output)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: destination, fileType: .m4a)
        } catch {
            return false
        }
        writer.shouldOptimizeForNetworkUse = false

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 256000
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { return false }
        writer.add(input)

        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            writer.cancelWriting()
            return false
        }

        // Decode and encode sequentially on this background thread. A damaged
        // region makes the reader fail; whatever was decoded before it is
        // still written into a valid file instead of throwing everything away.
        var appendedSamples: Int64 = 0
        let deadline = Date().addingTimeInterval(240)
        while reader.status == .reading {
            if Date() >= deadline {
                reader.cancelReading()
                break
            }
            guard input.isReadyForMoreMediaData else {
                Thread.sleep(forTimeInterval: 0.004)
                continue
            }
            guard let sample = output.copyNextSampleBuffer() else { break }
            if input.append(sample) {
                let count = Int64(CMSampleBufferGetNumSamples(sample))
                if count > 0 { appendedSamples += count }
            } else {
                reader.cancelReading()
                break
            }
        }
        if reader.status == .reading { reader.cancelReading() }

        guard appendedSamples > 0 else {
            if reader.status == .reading { reader.cancelReading() }
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            return false
        }

        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 90) == .timedOut {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            return false
        }

        guard writer.status == .completed,
              FileManager.default.fileExists(atPath: destination.path),
              let check = try? AVAudioFile(forReading: destination),
              check.length > 0 else {
            try? FileManager.default.removeItem(at: destination)
            return false
        }
        return true
    }
}
