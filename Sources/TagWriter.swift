import Foundation
import AVFoundation

/// Errors surfaced to the tag editor when a tag rewrite cannot be completed
/// or verified. Nothing in the library is updated when one of these is thrown,
/// so the app never shows saved tags that are not really in the file.
enum TagWriteError: LocalizedError {
    case unsupportedFormat(String)
    case fileUnavailable
    case readFailed(String)
    case writeFailed(String)
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Формат \(ext) не поддерживает запись тегов. Поддерживаются MP3, M4A/M4B и FLAC."
        case .fileUnavailable:
            return "Файл не найден: возможно, он перемещён или удалён в приложении «Файлы»."
        case .readFailed(let name):
            return "Не удалось прочитать «\(name)»: файл повреждён или недоступен."
        case .writeFailed(let reason):
            return "Не удалось записать теги: \(reason)"
        case .verificationFailed:
            return "После записи теги в файле не совпали с введёнными. Изменения не сохранены."
        }
    }

    var message: String {
        errorDescription ?? "Не удалось сохранить теги."
    }
}

/// In-place tag writer. The original file keeps its name and location:
/// - MP3: ID3v2.4 tag is rebuilt at the start of the file;
/// - FLAC: Vorbis comment + PICTURE metadata blocks are rebuilt;
/// - M4A/M4B/MP4: re-exported to a temporary file and atomically swapped in.
/// Every successful write is read back and verified before returning.
enum TagWriter {
    /// Rewrites the tags inside the original file. Throws when the format is
    /// not writable or when the result cannot be verified.
    static func write(_ track: Track, to url: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TagWriteError.fileUnavailable
        }
        switch url.pathExtension.lowercased() {
        case "mp3":
            try writeMP3(track, to: url)
        case "flac":
            try writeFLAC(track, to: url)
        case "m4a", "m4b", "mp4":
            try await exportMP4(track, from: url)
        case "wav", "aif", "aiff", "aifc", "caf", "aac", "ogg", "opus", "ape", "alac":
            throw TagWriteError.unsupportedFormat(url.pathExtension.uppercased())
        default:
            let ext = url.pathExtension
            throw TagWriteError.unsupportedFormat(ext.isEmpty ? "AUDIO" : ext.uppercased())
        }
    }

    // MARK: - Shared file replacement

    /// Writes `header` and then the byte range `[audioFrom, audioTo)` of the
    /// original file into a hidden temp file in the same folder and swaps it
    /// over the original, so the path never changes and no duplicate appears.
    private static func replace(
        _ url: URL,
        withHeader header: Data,
        audioFrom: Int,
        audioTo: Int
    ) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".obelisk-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: nil) else {
            throw TagWriteError.writeFailed("нет доступа к папке файла")
        }
        do {
            let output = try FileHandle(forWritingTo: temp)
            defer { try? output.close() }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }

            try output.write(contentsOf: header)
            var cursor = audioFrom
            let limit = max(audioFrom, audioTo)
            try input.seek(toOffset: UInt64(cursor))
            while cursor < limit {
                let want = min(1 << 20, limit - cursor)
                guard let chunk = try input.read(upToCount: want), !chunk.isEmpty else { break }
                try output.write(contentsOf: chunk)
                cursor += chunk.count
            }
            try output.synchronize()
            try output.close()
            try input.close()
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } catch let error as TagWriteError {
            try? fm.removeItem(at: temp)
            throw error
        } catch {
            try? fm.removeItem(at: temp)
            throw TagWriteError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - MP3 (ID3v2.4)

    private static func writeMP3(_ track: Track, to url: URL) throws {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let sizeNumber = attrs[.size] as? NSNumber else {
            throw TagWriteError.readFailed(url.lastPathComponent)
        }
        let fileSize = sizeNumber.intValue
        var audioStart = 0
        var audioEnd = fileSize
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            // Skip every leading ID3v2 tag (some files carry an old + new one).
            var offset = 0
            while offset + 10 <= fileSize {
                try handle.seek(toOffset: UInt64(offset))
                let header = try handle.read(upToCount: 10) ?? Data()
                guard header.count == 10,
                      header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { break }
                guard header[6] & 0x80 == 0, header[7] & 0x80 == 0,
                      header[8] & 0x80 == 0, header[9] & 0x80 == 0 else { break }
                let size = (Int(header[6]) << 21) | (Int(header[7]) << 14)
                    | (Int(header[8]) << 7) | Int(header[9])
                let footer = (header[5] & 0x10) != 0 ? 10 : 0
                let total = 10 + size + footer
                guard total > 10, offset + total <= fileSize else { break }
                offset += total
            }
            audioStart = offset

            // Drop a trailing ID3v1 tag.
            if fileSize - audioStart >= 128 {
                try handle.seek(toOffset: UInt64(fileSize - 128))
                let tail = try handle.read(upToCount: 3) ?? Data()
                if tail.count == 3, tail[0] == 0x54, tail[1] == 0x41, tail[2] == 0x47 {
                    audioEnd = fileSize - 128
                }
            }
        } catch {
            throw TagWriteError.readFailed(url.lastPathComponent)
        }
        guard audioEnd > audioStart else {
            throw TagWriteError.readFailed(url.lastPathComponent)
        }

        let tag = buildID3(track)
        try replace(url, withHeader: tag, audioFrom: audioStart, audioTo: audioEnd)
        guard verifyID3(url, track) else {
            throw TagWriteError.verificationFailed
        }
    }

    private static func buildID3(_ track: Track) -> Data {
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
        if let number = track.trackNumber, number > 0 {
            textFrame("TRCK", String(number))
        }
        if let disc = track.discNumber, disc > 0 {
            textFrame("TPOS", String(disc))
        }
        if !track.comment.isEmpty {
            var body = Data([0x03])
            body.append(contentsOf: Array("eng".utf8))
            body.append(0)
            body.append(track.comment.data(using: .utf8) ?? Data())
            frames.append(frame("COMM", body))
        }
        if let artwork = track.artworkData, !artwork.isEmpty {
            var body = Data([0x03])
            let mime = artwork.starts(with: [0xFF, 0xD8]) ? "image/jpeg" : "image/png"
            body.append(mime.data(using: .ascii) ?? Data())
            body.append(0)
            body.append(0x03)
            body.append(0)
            body.append(artwork)
            frames.append(frame("APIC", body))
        }
        guard !frames.isEmpty else { return Data() }

        var tag = Data()
        tag.append(contentsOf: Array("ID3".utf8))
        tag.append(contentsOf: [0x04, 0x00, 0x00])
        tag.append(syncSafe(frames.count))
        tag.append(frames)
        return tag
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

    private static func verifyID3(_ url: URL, _ track: Track) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 10 else { return false }
        guard data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else { return false }
        let size = (Int(data[6]) << 21) | (Int(data[7]) << 14)
            | (Int(data[8]) << 7) | Int(data[9])
        let end = min(data.count, 10 + size)
        var cursor = 10
        var frames: [String: Data] = [:]
        while cursor + 10 <= end {
            guard let id = String(data: data[cursor..<(cursor + 4)], encoding: .ascii),
                  !id.hasPrefix("\0"),
                  id.allSatisfy({ $0.isLetter || $0.isNumber }) else { break }
            let frameSize = (Int(data[cursor + 4]) << 21) | (Int(data[cursor + 5]) << 14)
                | (Int(data[cursor + 6]) << 7) | Int(data[cursor + 7])
            guard frameSize > 0, cursor + 10 + frameSize <= end else { break }
            frames[id] = Data(data[(cursor + 10)..<(cursor + 10 + frameSize)])
            cursor += 10 + frameSize
        }
        func text(_ id: String) -> String? {
            guard let body = frames[id], body.count > 1 else { return nil }
            return String(data: body.dropFirst(), encoding: .utf8)
        }
        if !track.title.isEmpty, text("TIT2") != track.title { return false }
        if !track.artist.isEmpty, text("TPE1") != track.artist { return false }
        if !track.album.isEmpty, text("TALB") != track.album { return false }
        if let year = track.year, text("TDRC") != String(year) { return false }
        if track.artworkData != nil, frames["APIC"] == nil { return false }
        return true
    }

    // MARK: - FLAC (Vorbis comment + PICTURE)

    private static func writeFLAC(_ track: Track, to url: URL) throws {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let sizeNumber = attrs[.size] as? NSNumber else {
            throw TagWriteError.readFailed(url.lastPathComponent)
        }
        let fileSize = sizeNumber.intValue
        var streamInfo: Data?
        var kept: [(type: UInt8, payload: Data)] = []
        var audioStart = 0

        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: 0)
            guard let magic = try handle.read(upToCount: 4), magic == Data("fLaC".utf8) else {
                throw TagWriteError.readFailed(url.lastPathComponent)
            }
            var offset = 4
            var isFirst = true
            while true {
                guard offset + 4 <= fileSize else { throw TagWriteError.readFailed(url.lastPathComponent) }
                try handle.seek(toOffset: UInt64(offset))
                guard let header = try handle.read(upToCount: 4), header.count == 4 else {
                    throw TagWriteError.readFailed(url.lastPathComponent)
                }
                let last = (header[0] & 0x80) != 0
                let type = header[0] & 0x7F
                let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
                offset += 4
                guard offset + length <= fileSize else {
                    throw TagWriteError.readFailed(url.lastPathComponent)
                }
                if isFirst {
                    guard type == 0, length == 34,
                          let data = try handle.read(upToCount: length), data.count == length else {
                        throw TagWriteError.readFailed(url.lastPathComponent)
                    }
                    streamInfo = data
                } else if type == 2 || type == 3 || type == 5 {
                    // APPLICATION, SEEKTABLE, CUESHEET are preserved.
                    guard let data = try handle.read(upToCount: length), data.count == length else {
                        throw TagWriteError.readFailed(url.lastPathComponent)
                    }
                    kept.append((type, data))
                }
                offset += length
                isFirst = false
                if last { break }
            }
            audioStart = offset
        } catch let error as TagWriteError {
            throw error
        } catch {
            throw TagWriteError.readFailed(url.lastPathComponent)
        }

        guard let streamInfo, audioStart < fileSize else {
            throw TagWriteError.readFailed(url.lastPathComponent)
        }

        var blocks: [(type: UInt8, payload: Data)] = [(0, streamInfo)]
        blocks.append(contentsOf: kept)
        blocks.append((4, vorbisComment(track)))
        if let art = track.artworkData, !art.isEmpty {
            blocks.append((6, flacPicture(art)))
        }
        // Padding lets later tag edits grow without rewriting the audio part.
        blocks.append((1, Data(count: 8192)))

        var header = Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            let last: UInt8 = index == blocks.count - 1 ? 0x80 : 0x00
            header.append(last | (block.type & 0x7F))
            let length = block.payload.count
            header.append(UInt8((length >> 16) & 0xFF))
            header.append(UInt8((length >> 8) & 0xFF))
            header.append(UInt8(length & 0xFF))
            header.append(block.payload)
        }

        try replace(url, withHeader: header, audioFrom: audioStart, audioTo: fileSize)
        guard verifyFLAC(url, track) else {
            throw TagWriteError.verificationFailed
        }
    }

    private static func vorbisComment(_ track: Track) -> Data {
        var comments: [(String, String)] = []
        func add(_ key: String, _ value: String) {
            guard !value.isEmpty else { return }
            comments.append((key, value))
        }
        add("TITLE", track.title)
        add("ARTIST", track.artist)
        add("ALBUM", track.album)
        add("ALBUMARTIST", track.albumArtist)
        add("GENRE", track.genre)
        add("COMPOSER", track.composer)
        add("COMMENT", track.comment)
        if let year = track.year {
            add("DATE", String(year))
        }
        if let number = track.trackNumber, number > 0 {
            add("TRACKNUMBER", String(number))
        }
        if let disc = track.discNumber, disc > 0 {
            add("DISCNUMBER", String(disc))
        }

        var body = Data()
        let vendor = Data("Obelisk 1.0".utf8)
        body.append(le32(vendor.count))
        body.append(vendor)
        body.append(le32(comments.count))
        for (key, value) in comments {
            let entry = Data("\(key)=\(value)".utf8)
            body.append(le32(entry.count))
            body.append(entry)
        }
        return body
    }

    private static func flacPicture(_ artwork: Data) -> Data {
        let isJPEG = artwork.starts(with: [0xFF, 0xD8])
        let mime = Data((isJPEG ? "image/jpeg" : "image/png").utf8)
        var body = Data()
        body.append(be32(3)) // front cover
        body.append(be32(mime.count))
        body.append(mime)
        body.append(be32(0)) // description
        body.append(be32(0)) // width
        body.append(be32(0)) // height
        body.append(be32(0)) // color depth
        body.append(be32(0)) // colors used
        body.append(be32(artwork.count))
        body.append(artwork)
        return body
    }

    private static func verifyFLAC(_ url: URL, _ track: Track) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var position: UInt64 = 0
        do {
            try handle.seek(toOffset: 0)
            guard let magic = try handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return false }
            position = 4
            var comments: [String: String]?
            var hasPicture = false
            var sawStreamInfo = false
            while true {
                try handle.seek(toOffset: position)
                guard let header = try handle.read(upToCount: 4), header.count == 4 else { return false }
                let last = (header[0] & 0x80) != 0
                let type = header[0] & 0x7F
                let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
                position += 4
                if type == 0 { sawStreamInfo = true }
                if type == 4 {
                    guard let payload = try handle.read(upToCount: length), payload.count == length else {
                        return false
                    }
                    comments = parseVorbisComment(payload)
                } else if type == 6 {
                    hasPicture = true
                }
                position += UInt64(length)
                if last { break }
            }
            guard sawStreamInfo, let comments else { return false }
            if !track.title.isEmpty, comments["TITLE"] != track.title { return false }
            if !track.artist.isEmpty, comments["ARTIST"] != track.artist { return false }
            if !track.album.isEmpty, comments["ALBUM"] != track.album { return false }
            if let year = track.year, comments["DATE"] != String(year) { return false }
            if let number = track.trackNumber, number > 0,
               comments["TRACKNUMBER"] != String(number) { return false }
            if track.artworkData != nil, !hasPicture { return false }
            return true
        } catch {
            return false
        }
    }

    private static func parseVorbisComment(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        let bytes = [UInt8](data)
        func readLE32(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            return Int(bytes[at]) | (Int(bytes[at + 1]) << 8)
                | (Int(bytes[at + 2]) << 16) | (Int(bytes[at + 3]) << 24)
        }
        var cursor = 0
        guard let vendorLength = readLE32(cursor), vendorLength >= 0 else { return result }
        cursor += 4 + vendorLength
        guard let count = readLE32(cursor), count >= 0 else { return result }
        cursor += 4
        for _ in 0..<min(count, 8192) {
            guard let length = readLE32(cursor), length >= 0, cursor + 4 + length <= bytes.count else {
                break
            }
            cursor += 4
            let slice = bytes[cursor..<(cursor + length)]
            cursor += length
            if let entry = String(bytes: slice, encoding: .utf8),
               let separator = entry.firstIndex(of: "=") {
                let key = entry[..<separator].uppercased()
                let value = String(entry[entry.index(after: separator)...])
                if result[key] == nil { result[key] = value }
            }
        }
        return result
    }

    private static func be32(_ value: Int) -> Data {
        let v = UInt32(max(0, min(value, Int(UInt32.max))))
        return Data([
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ])
    }

    private static func le32(_ value: Int) -> Data {
        let v = UInt32(max(0, min(value, Int(UInt32.max))))
        return Data([
            UInt8(v & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 24) & 0xFF)
        ])
    }

    // MARK: - MP4 / M4A / M4B

    /// Metadata items shared by the MP4 exporter.
    private static func metadata(for track: Track) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        func add(_ identifier: AVMetadataIdentifier, _ value: String) {
            guard !value.isEmpty else { return }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            items.append(item)
        }

        func addNumber(_ identifier: AVMetadataIdentifier, _ value: Int?) {
            guard let value, value > 0 else { return }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = NSNumber(value: value)
            items.append(item)
        }

        add(.commonIdentifierTitle, track.title)
        add(.commonIdentifierArtist, track.artist)
        add(.commonIdentifierAlbumName, track.album)
        add(.iTunesMetadataAlbumArtist, track.albumArtist)
        add(.iTunesMetadataUserGenre, track.genre)
        add(.iTunesMetadataComposer, track.composer)
        add(.iTunesMetadataUserComment, track.comment)
        if let year = track.year {
            add(.iTunesMetadataReleaseDate, String(year))
        }
        addNumber(.iTunesMetadataTrackNumber, track.trackNumber)
        addNumber(.iTunesMetadataDiscNumber, track.discNumber)
        if let artwork = track.artworkData, !artwork.isEmpty {
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierArtwork
            item.value = artwork as NSData
            items.append(item)
        }
        return items
    }

    private static func exportMP4(_ track: Track, from url: URL) async throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".obelisk-\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: url)
        let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
            ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
        guard let session else {
            throw TagWriteError.unsupportedFormat(url.pathExtension.uppercased())
        }
        session.outputURL = temp
        session.outputFileType = .m4a
        session.metadata = metadata(for: track)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                continuation.resume()
            }
        }

        guard session.status == .completed, fm.fileExists(atPath: temp.path) else {
            let reason = session.error?.localizedDescription ?? "экспорт не завершён"
            try? fm.removeItem(at: temp)
            throw TagWriteError.writeFailed(reason)
        }
        do {
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? fm.removeItem(at: temp)
            throw TagWriteError.writeFailed(error.localizedDescription)
        }

        // Read the container back through AVFoundation: the tags must really
        // be in the rewritten file, not just in the app's database.
        let check = AVURLAsset(url: url)
        let common = check.commonMetadata
        func value(_ key: AVMetadataKey) -> String {
            common.first(where: { $0.commonKey == key })?.stringValue ?? ""
        }
        if !track.title.isEmpty, value(.commonKeyTitle) != track.title {
            throw TagWriteError.verificationFailed
        }
        if !track.artist.isEmpty, value(.commonKeyArtist) != track.artist {
            throw TagWriteError.verificationFailed
        }
        if !track.album.isEmpty, value(.commonKeyAlbumName) != track.album {
            throw TagWriteError.verificationFailed
        }
        if track.artworkData != nil,
           common.first(where: { $0.commonKey == .commonKeyArtwork })?.dataValue == nil {
            throw TagWriteError.verificationFailed
        }
    }
}
