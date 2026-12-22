import Foundation
import AVFoundation
import UIKit

@MainActor
final class Library: ObservableObject {
    static let defaultPlaylistID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    nonisolated static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "alac", "flac", "wav", "aif", "aiff", "aifc", "caf", "m4b", "ogg", "opus", "ape"
    ]

    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var defaultTracks: [Track] = []
    @Published private(set) var customTracks: [UUID: [Track]] = [:]

    private let documents: URL
    private let musicDir: URL
    private let playlistsDir: URL
    private let indexURL: URL
    private let saveQueue = DispatchQueue(label: "com.aimpish.library.save", qos: .utility)

    private struct Index: Codable {
        var defaultTracks: [Track]
        var customTracks: [String: [Track]]
        var playlists: [Playlist]
    }

    init() {
        documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        musicDir = documents.appendingPathComponent("Music", isDirectory: true)
        playlistsDir = documents.appendingPathComponent("Playlists", isDirectory: true)
        indexURL = documents.appendingPathComponent("library.json")

        try? FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: playlistsDir, withIntermediateDirectories: true)

        load()
        if playlists.isEmpty {
            playlists = [Playlist(id: Self.defaultPlaylistID, name: "Default", isDefault: true)]
        }
        // Persist the slim (no artwork) index right away so a legacy bloated
        // library.json is replaced on first launch after the update.
        save()
        rescan()
    }

    // MARK: - Access

    func tracks(for playlistID: UUID) -> [Track] {
        playlistID == Self.defaultPlaylistID ? defaultTracks : (customTracks[playlistID] ?? [])
    }

    var allLocalTracks: [Track] {
        var result = defaultTracks
        for playlist in playlists where !playlist.isDefault {
            result.append(contentsOf: customTracks[playlist.id] ?? [])
        }
        return result
    }

    func playlist(_ id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    func folder(for playlistID: UUID) -> URL {
        playlistID == Self.defaultPlaylistID
            ? musicDir
            : playlistsDir.appendingPathComponent(playlistID.uuidString, isDirectory: true)
    }

    // MARK: - Import

    func importFiles(_ urls: [URL], into playlistID: UUID) {
        let folder = folder(for: playlistID)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = playlistID
        let scoped = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }

        Task.detached(priority: .userInitiated) {
            var made: [Track] = []
            for (url, _) in scoped {
                guard Self.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
                // Re-importing a file with the same name replaces it in place
                // instead of creating "song 1.mp3" duplicates in the library.
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    let temp = folder.appendingPathComponent(".import-\(UUID().uuidString).tmp")
                    try FileManager.default.copyItem(at: url, to: temp)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
                    } else {
                        try FileManager.default.moveItem(at: temp, to: destination)
                    }
                    made.append(Self.makeTrack(for: destination))
                } catch {
                    print("import failed for \(url.lastPathComponent): \(error)")
                }
            }
            await MainActor.run {
                for (url, flag) in scoped where flag {
                    url.stopAccessingSecurityScopedResource()
                }
                guard !made.isEmpty else { return }
                for fresh in made {
                    if let path = fresh.url?.path,
                       let existing = self.tracks(for: target).first(where: { $0.url?.path == path }) {
                        // Same file as before: keep its stable id and replace
                        // metadata, so no duplicate row appears.
                        var merged = fresh
                        merged.id = existing.id
                        Self.storeCover(fresh.artworkData, for: existing.id)
                        self.replaceTrack(merged, in: target)
                    } else {
                        self.append(fresh, to: target)
                    }
                }
                self.save()
            }
        }
    }

    private func append(_ track: Track, to playlistID: UUID) {
        if playlistID == Self.defaultPlaylistID {
            defaultTracks.append(track)
        } else {
            customTracks[playlistID, default: []].append(track)
        }
    }

    private func replaceTrack(_ track: Track, in playlistID: UUID) {
        if playlistID == Self.defaultPlaylistID {
            if let index = defaultTracks.firstIndex(where: { $0.id == track.id }) {
                defaultTracks[index] = track
            } else {
                defaultTracks.append(track)
            }
        } else {
            var list = customTracks[playlistID] ?? []
            if let index = list.firstIndex(where: { $0.id == track.id }) {
                list[index] = track
            } else {
                list.append(track)
            }
            customTracks[playlistID] = list
        }
    }

    // MARK: - Mutations

    func remove(_ track: Track, from playlistID: UUID) {
        if let url = track.url {
            try? FileManager.default.removeItem(at: url)
        }
        if playlistID == Self.defaultPlaylistID {
            defaultTracks.removeAll { $0.id == track.id }
        } else {
            customTracks[playlistID]?.removeAll { $0.id == track.id }
        }
        save()
    }

    func remove(_ track: Track) {
        if let url = track.url {
            try? FileManager.default.removeItem(at: url)
        }
        if defaultTracks.contains(where: { $0.id == track.id }) {
            defaultTracks.removeAll { $0.id == track.id }
        }
        for key in Array(customTracks.keys) {
            customTracks[key]?.removeAll { $0.id == track.id }
        }
        save()
    }

    func clear(_ playlistID: UUID) {
        for track in tracks(for: playlistID) {
            if let url = track.url {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if playlistID == Self.defaultPlaylistID {
            defaultTracks = []
        } else {
            customTracks[playlistID] = []
        }
        save()
    }

    func updateTrack(_ updated: Track) {
        Self.storeCover(updated.artworkData, for: updated.id)
        for index in defaultTracks.indices where defaultTracks[index].id == updated.id {
            defaultTracks[index] = updated
        }
        for key in Array(customTracks.keys) {
            guard var list = customTracks[key] else { continue }
            for index in list.indices where list[index].id == updated.id {
                list[index] = updated
            }
            customTracks[key] = list
        }
        deduplicateTracks()
        save()

        guard updated.source == .local, let url = updated.url else { return }
        let ext = url.pathExtension.lowercased()
        if ext == "mp3" {
            Task.detached(priority: .utility) {
                TagWriter.write(updated, to: url)
            }
        } else if ext == "m4a" || ext == "m4b" {
            // Rewrite the container in place through a temp file and replace
            // the original. No new library entry is ever created by tag edits.
            Task.detached(priority: .utility) {
                await TagWriter.exportMP4(updated, from: url)
            }
        }
    }

    /// Drops duplicate entries that point at the same file inside one list.
    private func deduplicateTracks() {
        func clean(_ list: [Track]) -> [Track] {
            var seen = Set<String>()
            var result: [Track] = []
            result.reserveCapacity(list.count)
            for track in list {
                let key = track.url?.standardizedFileURL.path ?? track.id.uuidString
                if seen.insert(key).inserted { result.append(track) }
            }
            return result
        }
        defaultTracks = clean(defaultTracks)
        for key in Array(customTracks.keys) {
            customTracks[key] = clean(customTracks[key] ?? [])
        }
    }

    @discardableResult
    func createPlaylist() -> Playlist {
        let number = playlists.filter { !$0.isDefault }.count + 1
        var name = "Плейлист \(number)"
        while playlists.contains(where: { $0.name == name }) {
            name += " "
        }
        let playlist = Playlist(id: UUID(), name: name, isDefault: false)
        playlists.append(playlist)
        customTracks[playlist.id] = []
        try? FileManager.default.createDirectory(
            at: folder(for: playlist.id),
            withIntermediateDirectories: true
        )
        save()
        return playlist
    }

    /// Renames a local playlist (Default included); the Apple Music library is
    /// not part of `playlists` and cannot be renamed.
    func renamePlaylist(_ id: UUID, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = name
        save()
    }

    /// Deleting a playlist removes only the playlist itself. Its songs (and
    /// files) are kept: each file is moved into Default and the track entries
    /// are re-used, so nothing is deleted from the device.
    func deletePlaylist(_ playlist: Playlist) {
        guard !playlist.isDefault else { return }
        let defaultFolder = folder(for: Self.defaultPlaylistID)
        try? FileManager.default.createDirectory(at: defaultFolder, withIntermediateDirectories: true)

        for var track in customTracks[playlist.id] ?? [] {
            if let source = track.url, FileManager.default.fileExists(atPath: source.path) {
                let destination = Self.uniqueDestination(for: source.lastPathComponent, in: defaultFolder)
                do {
                    try FileManager.default.moveItem(at: source, to: destination)
                    track.url = destination
                } catch {
                    // Keep the file where it is; never delete anything.
                }
            }
            if let path = track.url?.standardizedFileURL.path {
                if defaultTracks.contains(where: { $0.url?.standardizedFileURL.path == path }) {
                    // Already present in Default: keep the existing entry.
                } else {
                    defaultTracks.append(track)
                }
            }
        }

        // Remove the playlist's folder only if every file was moved out; if a
        // move ever failed, leave the files untouched rather than deleting them.
        let folderURL = folder(for: playlist.id)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: folderURL.path)) ?? []
        if leftovers.isEmpty {
            try? FileManager.default.removeItem(at: folderURL)
        }
        customTracks[playlist.id] = nil
        playlists.removeAll { $0.id == playlist.id }
        deduplicateTracks()
        save()
    }

    // MARK: - Scan

    func rescan() {
        var jobs: [(url: URL, playlist: UUID)] = []

        for playlist in playlists {
            let folderURL = folder(for: playlist.id)
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.fileSizeKey]
            )) ?? []

            let audio = files.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
            let existing = Set(audio.map { $0.path })

            // Drop entries whose files disappeared.
            if playlist.id == Self.defaultPlaylistID {
                defaultTracks.removeAll { track in
                    guard let path = track.url?.path else { return false }
                    return !existing.contains(path)
                }
            } else if var list = customTracks[playlist.id] {
                list.removeAll { track in
                    guard let path = track.url?.path else { return false }
                    return !existing.contains(path)
                }
                customTracks[playlist.id] = list
            }

            let known = Set(tracks(for: playlist.id).compactMap { $0.url?.path })
            for file in audio where !known.contains(file.path) {
                jobs.append((file, playlist.id))
            }
        }

        guard !jobs.isEmpty else {
            deduplicateTracks()
            save()
            return
        }

        let pending = jobs
        Task.detached(priority: .utility) {
            var made: [(track: Track, playlist: UUID)] = []
            made.reserveCapacity(pending.count)
            for job in pending {
                made.append((Self.makeTrack(for: job.url), job.playlist))
            }
            await MainActor.run {
                for entry in made {
                    if let path = entry.track.url?.path,
                       self.tracks(for: entry.playlist).contains(where: { $0.url?.path == path }) {
                        continue
                    }
                    self.append(entry.track, to: entry.playlist)
                }
                self.deduplicateTracks()
                self.save()
            }
        }
    }

    // MARK: - Restore broken songs

    /// Re-encodes a broken local file into a clean, seekable M4A and replaces
    /// the library entry (keeping its id, position and metadata). The damaged
    /// original is removed only after the new file has been verified.
    func restore(_ track: Track) async -> Track? {
        guard track.source == .local, let url = track.url else { return nil }
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let destination = Self.uniqueDestination(for: "\(base) (восстановлено).m4a", in: folder)

        let ok = await MediaRecovery.recover(from: url, to: destination)
        guard ok else {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }

        let fresh = await Task.detached(priority: .userInitiated) {
            Self.makeTrack(for: destination)
        }.value
        guard fresh.duration > 0 else {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }

        var updated = track
        updated.url = destination
        updated.format = fresh.format
        updated.sampleRate = fresh.sampleRate
        updated.bitrate = fresh.bitrate
        updated.channels = fresh.channels
        updated.fileSize = fresh.fileSize
        updated.duration = fresh.duration
        updateTrack(updated)

        if url.path != destination.path {
            try? FileManager.default.removeItem(at: url)
        }
        rescan()
        return updated
    }

    // MARK: - Files

    // MARK: - Cover files (kept out of library.json)

    nonisolated static func coverURL(for id: UUID) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Covers", isDirectory: true)
            .appendingPathComponent("\(id.uuidString).jpg")
    }

    nonisolated static func storeCover(_ data: Data?, for id: UUID) {
        let url = coverURL(for: id)
        if let data {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Loads covers from disk (or from the audio file once, for libraries
    /// saved before covers were split out) off the main thread.
    private func rehydrateCovers() {
        let pending: [(id: UUID, url: URL?)] = allLocalTracks.compactMap { track in
            track.artworkData == nil ? (track.id, track.url) : nil
        }
        guard !pending.isEmpty else { return }
        Task.detached(priority: .utility) {
            var map: [UUID: Data] = [:]
            for entry in pending {
                if let data = try? Data(contentsOf: Self.coverURL(for: entry.id)) {
                    map[entry.id] = data
                    continue
                }
                guard let url = entry.url else { continue }
                let asset = AVURLAsset(url: url)
                if let art = asset.commonMetadata.first(where: { $0.commonKey == .commonKeyArtwork })?.dataValue {
                    map[entry.id] = art
                    Self.storeCover(art, for: entry.id)
                }
            }
            guard !map.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                var defaults = self.defaultTracks
                var defaultsChanged = false
                for index in defaults.indices where defaults[index].artworkData == nil {
                    if let art = map[defaults[index].id] {
                        defaults[index].artworkData = art
                        defaultsChanged = true
                    }
                }
                if defaultsChanged { self.defaultTracks = defaults }

                var custom = self.customTracks
                var customChanged = false
                for key in Array(custom.keys) {
                    guard var list = custom[key] else { continue }
                    for index in list.indices where list[index].artworkData == nil {
                        if let art = map[list[index].id] {
                            list[index].artworkData = art
                            customChanged = true
                        }
                    }
                    custom[key] = list
                }
                if customChanged { self.customTracks = custom }
            }
        }
    }

    nonisolated static func uniqueDestination(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let newName = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = folder.appendingPathComponent(newName)
            counter += 1
        }
        return candidate
    }

    // MARK: - Metadata (runs off the main thread)

    nonisolated static func makeTrack(for url: URL) -> Track {
        let asset = AVURLAsset(url: url)
        let metadata = asset.commonMetadata
        let allMetadata = asset.metadata

        var title = metadata.first { $0.commonKey == .commonKeyTitle }?.stringValue ?? ""
        var artist = metadata.first { $0.commonKey == .commonKeyArtist }?.stringValue ?? ""
        var album = metadata.first { $0.commonKey == .commonKeyAlbumName }?.stringValue ?? ""
        if title.isEmpty { title = url.deletingPathExtension().lastPathComponent }
        if artist.isEmpty { artist = guessArtist(from: title) }
        if artist.isEmpty { artist = guessArtist(from: url.lastPathComponent) }

        let format = url.pathExtension.uppercased()
        let artwork = metadata.first { $0.commonKey == .commonKeyArtwork }?.dataValue

        var sampleRate = 0
        var channels = 2
        var duration = 0.0
        var bitrate = 0

        if let file = try? AVAudioFile(forReading: url) {
            sampleRate = Int(file.processingFormat.sampleRate)
            channels = Int(file.processingFormat.channelCount)
            duration = Double(file.length) / max(file.processingFormat.sampleRate, 1)
        } else {
            let seconds = CMTimeGetSeconds(asset.duration)
            if seconds.isFinite { duration = seconds }
        }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if duration > 0, size > 0 {
            bitrate = Int((Double(size) * 8 / duration / 1000).rounded())
        }

        let id = UUID()
        if let artwork { Self.storeCover(artwork, for: id) }

        return Track(
            id: id,
            source: .local,
            url: url,
            title: title,
            artist: artist,
            album: album,
            albumArtist: text(in: allMetadata, ids: ["TPE2", "aART"]) ?? artist,
            genre: text(in: allMetadata, ids: ["TCON", "©gen"]) ?? "",
            composer: text(in: allMetadata, ids: ["TCOM", "©wrt"]) ?? "",
            comment: text(in: allMetadata, ids: ["COMM", "©cmt"]) ?? "",
            year: year(in: allMetadata),
            trackNumber: number(in: allMetadata, ids: ["TRCK", "trkn"]),
            discNumber: number(in: allMetadata, ids: ["TPOS", "disk"]),
            duration: duration,
            format: format,
            sampleRate: sampleRate,
            bitrate: bitrate,
            channels: channels,
            fileSize: size,
            isDRM: false,
            artworkData: artwork
        )
    }

    nonisolated private static func text(in items: [AVMetadataItem], ids: [String]) -> String? {
        for item in items {
            guard let identifier = item.identifier?.rawValue else { continue }
            guard ids.contains(where: { identifier.hasSuffix($0) }) else { continue }
            if let value = item.stringValue, !value.isEmpty { return value }
            if let value = item.numberValue { return value.stringValue }
        }
        return nil
    }

    nonisolated private static func number(in items: [AVMetadataItem], ids: [String]) -> Int? {
        if let raw = text(in: items, ids: ids) {
            let head = raw.split(separator: "/").first.map(String.init) ?? raw
            return Int(head.trimmingCharacters(in: .whitespaces))
        }
        for item in items {
            guard let identifier = item.identifier?.rawValue,
                  ids.contains(where: { identifier.hasSuffix($0) }) else { continue }
            if let value = item.numberValue { return value.intValue }
        }
        return nil
    }

    nonisolated private static func year(in items: [AVMetadataItem]) -> Int? {
        guard let raw = text(in: items, ids: ["TDRC", "TYER", "©day"]) else { return nil }
        let digits = raw.prefix(4)
        return Int(digits)
    }

    nonisolated private static func guessArtist(from value: String) -> String {
        let cleaned = value
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: ".mp3", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".flac", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".m4a", with: "", options: .caseInsensitive)
        let separators = [" - ", " – ", " — "]
        for separator in separators {
            if let range = cleaned.range(of: separator) {
                let candidate = cleaned[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { return String(candidate) }
            }
        }
        return ""
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder().decode(Index.self, from: data) else {
            return
        }
        playlists = index.playlists
        defaultTracks = index.defaultTracks.filter { track in
            guard let url = track.url else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
        customTracks = Dictionary(
            uniqueKeysWithValues: index.customTracks.compactMap { key, list in
                guard let id = UUID(uuidString: key) else { return nil }
                let alive = list.filter { track in
                    guard let url = track.url else { return false }
                    return FileManager.default.fileExists(atPath: url.path)
                }
                return (id, alive)
            }
        )
        rehydrateCovers()
    }

    private func save() {
        let index = Index(
            defaultTracks: defaultTracks,
            customTracks: Dictionary(uniqueKeysWithValues: customTracks.map { ($0.key.uuidString, $0.value) }),
            playlists: playlists
        )
        let url = indexURL
        saveQueue.async {
            guard let data = try? JSONEncoder().encode(index) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
