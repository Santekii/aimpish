import Foundation

/// Minimal ID3v2.4 writer for MP3 files. Other containers keep their tags
/// untouched; Aimpish still shows the edited values from its own index.
enum TagWriter {
    static func write(_ track: Track, to url: URL) {
        guard url.pathExtension.lowercased() == "mp3" else { return }
        guard var data = try? Data(contentsOf: url) else { return }

        stripID3v2(&data)
        stripID3v1(&data)

        var frames = Data()

        func textFrame(_ id: String, _ value: String) {
            guard !value.isEmpty else { return }
            var body = Data([0x03])
            body.append(value.data(using: .utf8) ?? Data())
            frames.append(frame(id, body))
        }

        textFrame("TIT2", track.title)
        textFrame("TPE1", track.artist)
        textFrame("TALB", track.album)
        textFrame("TPE2", track.albumArtist)
        textFrame("TCON", track.genre)
        textFrame("TCOM", track.composer)

        if let year = track.year {
            textFrame("TDRC", String(year))
        }
        if let number = track.trackNumber {
            textFrame("TRCK", String(number))
        }
        if let disc = track.discNumber {
            textFrame("TPOS", String(disc))
        }

        if !track.comment.isEmpty {
            var body = Data([0x03])
            body.append(contentsOf: Array("eng".utf8))
            body.append(0)
            body.append(track.comment.data(using: .utf8) ?? Data())
            frames.append(frame("COMM", body))
        }

        if let artwork = track.artworkData {
            var body = Data([0x03])
            let mime = artwork.starts(with: [0xFF, 0xD8]) ? "image/jpeg" : "image/png"
            body.append(mime.data(using: .ascii) ?? Data())
            body.append(0)
            body.append(0x03)
            body.append(0)
            body.append(artwork)
            frames.append(frame("APIC", body))
        }

        guard !frames.isEmpty else { return }

        var tag = Data()
        tag.append(contentsOf: Array("ID3".utf8))
        tag.append(contentsOf: [0x04, 0x00, 0x00])
        tag.append(syncSafe(frames.count))
        tag.append(frames)

        var output = Data(capacity: tag.count + data.count)
        output.append(tag)
        output.append(data)

        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".aimpish-tmp")
        do {
            try output.write(to: temp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            print("tag write failed: \(error)")
        }
    }

    private static func frame(_ id: String, _ body: Data) -> Data {
        var frame = Data()
        frame.append(id.data(using: .ascii) ?? Data())
        frame.append(syncSafe(body.count))
        frame.append(contentsOf: [0x00, 0x00])
        frame.append(body)
        return frame
    }

    private static func syncSafe(_ value: Int) -> Data {
        let v = max(0, min(value, 0x0FFF_FFFF))
        return Data([
            UInt8((v >> 21) & 0x7F),
            UInt8((v >> 14) & 0x7F),
            UInt8((v >> 7) & 0x7F),
            UInt8(v & 0x7F)
        ])
    }

    private static func stripID3v2(_ data: inout Data) {
        guard data.count >= 10 else { return }
        guard data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else { return }
        let size = (Int(data[6] & 0x7F) << 21)
            | (Int(data[7] & 0x7F) << 14)
            | (Int(data[8] & 0x7F) << 7)
            | Int(data[9] & 0x7F)
        let footer = (data[5] & 0x10) != 0 ? 10 : 0
        let total = 10 + size + footer
        guard total <= data.count else { return }
        data.removeSubrange(0..<total)
    }

    private static func stripID3v1(_ data: inout Data) {
        guard data.count > 128 else { return }
        let start = data.count - 128
        guard data[start] == 0x54, data[start + 1] == 0x41, data[start + 2] == 0x47 else { return }
        data.removeSubrange(start..<data.count)
    }
}
