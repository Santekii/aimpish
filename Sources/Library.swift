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
    private let defaultMusicDir: URL
    private let playlistsDir: URL
    private let indexURL: URL
    private let saveQueue = DispatchQueue(label: "com.aimpish.library.save", qos: .utility)
    private static let bookmarkKey = "obelisk.musicFolderBookmark"

    /// Folder the Default playlist lives in. It is either the app's own
    /// `Documents/Music` (visible in Files) or a folder the user picked in the
    /// Files app, so the app edits those original files directly.
    private(set) var customMusicDir: URL?
    private var customMusicAccess = false
    /// True when a saved folder bookmark exists but the folder cannot be
    /// reached right now (e.g. an iCloud Drive folder before download). The
    /// library must then keep its saved entries instead of dropping them as
    /// "missing files" until the folder is available again.
    private var folderUnavailable = false
    var musicDir: URL { customMusicDir ?? defaultMusicDir }
    var usesCustomMusicFolder: Bool { customMusicDir != nil }
    /// The saved external folder is known but cannot be read right now (for
    /// example its security scope was lost): keep saved tracks and ask the
    /// user to pick the folder again instead of showing an empty library.
    var isMusicFolderUnavailable: Bool { customMusicDir != nil && folderUnavailable }
    var musicFolderPath: String { musicDir.path }

    private struct Index: Codable {
        var defaultTracks: [Track]
        var customTracks: [String: [Track]]
        var playlists: [Playlist]
    }

    init() {
        documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        defaultMusicDir = documents.appendingPathComponent("Music", isDirectory: true)
        playlistsDir = documents.appendingPathComponent("Playlists", isDirectory: true)
        indexURL = documents.appendingPathComponent("library.json")

        try? FileManager.default.createDirectory(at: defaultMusicDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: playlistsDir, withIntermediateDirectories: true)
        Self.removeLegacyTrash(in: defaultMusicDir)
        restoreMusicFolderBookmark()

        load()
        if playlists.isEmpty {
            playlists = [Playlist(id: Self.defaultPlaylistID, name: "Default", isDefault: true)]
        }
        // Persist the slim (no artwork) index right away so a legacy bloated
        // library.json is replaced on first launch after the update.
        save()
        if !folderUnavailable { rescan() }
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
        let folderPath = folder.standardizedFileURL.path
        // Files already inside the playlist's own folder (for example when
        // Default is set to the Yandex Browser downloads folder) need no
        // copy: copying them would create duplicates. Just rescan them in.
        var urls = urls
        let inside = urls.filter { url in
            let path = url.standardizedFileURL.path
            return path.hasPrefix(folderPath + "/")
        }
        if !inside.isEmpty {
            urls.removeAll { url in pathInFolder(url, folderPath: folderPath) }
        }
        guard !urls.isEmpty else {
            rescan()
            return
        }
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

    private func pathInFolder(_ url: URL, folderPath: String) -> Bool {
        url.standardizedFileURL.path.hasPrefix(folderPath + "/")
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

    /// Legacy removal helpers.
    func remove(_ track: Track, from playlistID: UUID) {
        _ = remove(ids: [track.id])
    }

    func remove(_ track: Track) {
        _ = remove(ids: [track.id])
    }

    func clear(_ playlistID: UUID) {
        let ids = Set(tracks(for: playlistID).map { $0.id })
        _ = remove(ids: ids)
    }

    /// Removes local tracks from the library and erases their audio files
    /// from disk. There is no trash folder: a deleted song must disappear
    /// completely and never reappear on the next scan, while files belonging
    /// to any other track are never touched. Returns the removed entries.
    @discardableResult
    func remove(ids: Set<UUID>) -> [Track] {
        guard !ids.isEmpty else { return [] }
        let fm = FileManager.default
        let all = allLocalTracks
        let keepPaths = Set(all.filter { !ids.contains($0.id) }.compactMap { $0.url?.standardizedFileURL.path })
        var removed: [Track] = []
        var seen = Set<UUID>()
        for track in all where ids.contains(track.id) {
            guard seen.insert(track.id).inserted else { continue }
            if let url = track.url, !keepPaths.contains(url.standardizedFileURL.path) {
                // Use the original URL object for file operations; standardized
                // URLs are only for comparisons.
                if fm.fileExists(atPath: url.path) {
                    try? fm.removeItem(at: url)
                }
            }
            removed.append(track)
        }
        guard !removed.isEmpty else { return [] }
        let gone = Set(removed.map { $0.id })
        defaultTracks.removeAll { gone.contains($0.id) }
        for key in Array(customTracks.keys) {
            customTracks[key]?.removeAll { gone.contains($0.id) }
        }
        save()
        return removed
    }

    // MARK: - Tag saving (verified rewrite of the original file)

    /// Rewrites the tags inside the original file, then reads the file back
    /// through AVFoundation to verify it is still valid and to refresh size,
    /// duration, bitrate and artwork. The library entry is only changed when
    /// the whole round trip succeeded, so the app never shows tags that are
    /// not really in the file.
    func saveTags(_ draft: Track) async -> Result<Track, TagWriteError> {
        guard draft.source == .local, let url = draft.url else {
            return .failure(.fileUnavailable)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(.fileUnavailable)
        }
        do {
            // Large files are rewritten off the main thread so the editor
            // stays responsive while the original is replaced.
            try await Task.detached(priority: .userInitiated) {
                () async throws -> Void in
                try await TagWriter.write(draft, to: url)
            }.value
        } catch let error as TagWriteError {
            return .failure(error)
        } catch {
            return .failure(.writeFailed(error.localizedDescription))
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(.verificationFailed)
        }
        let fresh = await Task.detached(priority: .userInitiated) {
            Self.makeTrack(for: url)
        }.value
        // A file whose audio can no longer be read after the rewrite is
        // treated as a failed save and nothing is committed.
        guard fresh.fileSize > 0, fresh.duration > 0 else {
            return .failure(.verificationFailed)
        }
        var saved = draft
        saved.url = url
        saved.duration = fresh.duration
        saved.format = fresh.format.isEmpty ? draft.format : fresh.format
        saved.sampleRate = fresh.sampleRate
        saved.bitrate = fresh.bitrate
        saved.channels = fresh.channels
        saved.fileSize = fresh.fileSize
        if let art = fresh.artworkData, !art.isEmpty {
            saved.artworkData = art
        }
        commit(saved)
        return .success(saved)
    }

    /// Updates the stored entry without touching the audio file.
    func updateTrack(_ updated: Track) {
        commit(updated)
    }

    private func commit(_ updated: Track) {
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
    }

    // MARK: - Music folder (Files app)

    /// Restores the user-picked "Music" folder bookmark (if any) before the
    /// library index is loaded, so external files resolve on launch.
    private func restoreMusicFolderBookmark() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            // Keep the bookmark: the folder may become reachable later. Until
            // then entries are preserved instead of being dropped as missing.
            folderUnavailable = true
            return
        }
        // Never standardize the URL before calling startAccessing: the security
        // scope granted by the Files picker is attached to the URL object
        // returned by the system. A rebuilt URL loses that token and leaves the
        // folder unreadable on the next launch.
        let target = resolved
        let accessed = target.startAccessingSecurityScopedResource()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir),
              isDir.boolValue else {
            if accessed { target.stopAccessingSecurityScopedResource() }
            customMusicDir = target
            folderUnavailable = true
            return
        }
        let readable = (try? FileManager.default.contentsOfDirectory(atPath: target.path)) != nil
        customMusicDir = target
        customMusicAccess = accessed
        folderUnavailable = !readable
        if stale, readable,
           let fresh = try? target.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
        }
    }

    /// Switches the Default playlist to a folder picked in the Files app
    /// (for example Yandex Browser's downloads folder). The folder is scanned
    /// recursively off the main thread; its original files become the library
    /// as-is. Nothing is copied or moved into it, and private copies from the
    /// player's own `Documents/Music` folder are removed so no duplicates stay
    /// inside the app container.
    func chooseMusicFolder(_ url: URL) async -> String? {
        let fm = FileManager.default
        // Keep the exact URL returned by the picker: its security scope is tied
        // to that URL object, so standardizing it before `startAccessing`
        // makes the folder unreadable.
        let picked = url
        let scoped = picked.startAccessingSecurityScopedResource()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: picked.path, isDirectory: &isDir), isDir.boolValue else {
            if scoped { picked.stopAccessingSecurityScopedResource() }
            return "Папка недоступна. Выберите папку в приложении «Файлы» ещё раз."
        }
        let bookmark: Data
        do {
            bookmark = try picked.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            if scoped { picked.stopAccessingSecurityScopedResource() }
            return "Не удалось сохранить доступ к папке: \(error.localizedDescription)"
        }

        let scannedResult = await Task.detached(priority: .userInitiated) {
            Self.scanTracks(in: picked)
        }.value
        guard let scanned = scannedResult else {
            if scoped { picked.stopAccessingSecurityScopedResource() }
            return "Не удалось прочитать выбранную папку. Проверьте, что она открывается в приложении «Файлы»."
        }
        // Don't replace a working library with an empty folder by accident and
        // don't silently show "folder in use" while the list is empty.
        guard !scanned.isEmpty else {
            if scoped { picked.stopAccessingSecurityScopedResource() }
            return "В выбранной папке не найдено аудиофайлов (mp3, m4a, flac, wav и т. п.). Если музыка лежит во вложенной папке, выберите её или убедитесь, что файлы видны в «Файлах»."
        }

        if customMusicAccess { customMusicDir?.stopAccessingSecurityScopedResource() }
        customMusicDir = picked
        customMusicAccess = scoped
        folderUnavailable = false
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        defaultTracks = scanned
        deduplicateTracks()

        // Once the picked folder is the active library, the private copies
        // that used to live in Obelisk/Music are redundant duplicates. Only
        // clean them out when the picked folder is completely separate from
        // `Documents/Music`, so choosing a parent or child of it never erases
        // files that the new library still references.
        let defaultPath = defaultMusicDir.standardizedFileURL.path
        let pickedPath = picked.standardizedFileURL.path
        let pickedInsideDefault = pickedPath == defaultPath || pickedPath.hasPrefix(defaultPath + "/")
        let defaultInsidePicked = defaultPath == pickedPath || defaultPath.hasPrefix(pickedPath + "/")
        if !pickedInsideDefault, !defaultInsidePicked {
            let appFolder = defaultMusicDir
            await Task.detached(priority: .utility) {
                Self.removeLegacyTrash(in: appFolder)
                Self.removeAudioFiles(in: appFolder)
            }.value
        }
        save()
        return nil
    }

    /// Stops using the external folder and points Default back at the app's
    /// own `Documents/Music` folder. Files in the external folder (the user's
    /// downloads) are left untouched in place; nothing is copied back.
    func resetMusicFolder() async {
        guard customMusicDir != nil else { return }
        if customMusicAccess { customMusicDir?.stopAccessingSecurityScopedResource() }
        customMusicDir = nil
        customMusicAccess = false
        folderUnavailable = false
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        Self.removeLegacyTrash(in: defaultMusicDir)
        let target = defaultMusicDir
        let scanned = await Task.detached(priority: .userInitiated) {
            Self.scanTracks(in: target)
        }.value
        defaultTracks = scanned ?? []
        deduplicateTracks()
        save()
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
        guard !folderUnavailable else { return }
        Self.removeLegacyTrash(in: defaultMusicDir)
        var jobs: [(url: URL, playlist: UUID)] = []

        for playlist in playlists {
            let folderURL = folder(for: playlist.id)
            // If the folder currently cannot be listed (for example an external
            // folder lost its security scope), keep the saved entries instead
            // of treating every track as missing and wiping the playlist.
            guard let audio = Self.audioURLs(in: folderURL) else { continue }
            let existing = Set(audio.map { $0.standardizedFileURL.path })

            // Drop entries whose files disappeared.
            if playlist.id == Self.defaultPlaylistID {
                defaultTracks.removeAll { track in
                    guard let path = track.url?.standardizedFileURL.path else { return false }
                    return !existing.contains(path)
                }
            } else if var list = customTracks[playlist.id] {
                list.removeAll { track in
                    guard let path = track.url?.standardizedFileURL.path else { return false }
                    return !existing.contains(path)
                }
                customTracks[playlist.id] = list
            }

            let known = Set(tracks(for: playlist.id).compactMap { $0.url?.standardizedFileURL.path })
            for file in audio where !known.contains(file.standardizedFileURL.path) {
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
                    if let path = entry.track.url?.standardizedFileURL.path,
                       self.tracks(for: entry.playlist).contains(where: { $0.url?.standardizedFileURL.path == path }) {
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

    /// Recursively lists audio files in a folder (including subfolders such as
    /// `Downloads`), sorted for stable playlist order. Hidden items, packages
    /// and the legacy "Корзина"/"Covers" folders are skipped. Returns `nil` when
    /// the folder itself cannot be listed, so callers can distinguish "no
    /// permission / unavailable" from a genuinely empty folder.
    nonisolated static func audioURLs(in folder: URL) -> [URL]? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        // Probe the root first: a permission failure must not look like an
        // empty folder.
        guard (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) != nil else {
            return nil
        }
        var result: [URL] = []
        var visited = Set<String>()

        func walk(_ dir: URL, depth: Int) {
            guard depth <= 16 else { return }
            let key = dir.standardizedFileURL.path
            guard visited.insert(key).inserted else { return }
            let items = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for item in items {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let isDirectory = values?.isDirectory ?? item.hasDirectoryPath
                if isDirectory {
                    let name = item.lastPathComponent
                    if name == "Корзина" || name == "Covers" || values?.isPackage == true {
                        continue
                    }
                    walk(item, depth: depth + 1)
                } else if Self.audioExtensions.contains(item.pathExtension.lowercased()) {
                    result.append(item)
                }
            }
        }

        walk(folder, depth: 0)
        result.sort {
            $0.standardizedFileURL.path.localizedStandardCompare($1.standardizedFileURL.path) == .orderedAscending
        }
        return result
    }

    /// Reads metadata for every audio file in a folder (off the main thread
    /// when called from choose/reset). `nil` means the folder was unreadable.
    nonisolated static func scanTracks(in folder: URL) -> [Track]? {
        guard let urls = audioURLs(in: folder) else { return nil }
        return urls.map { Self.makeTrack(for: $0) }
    }

    nonisolated static func removeAudioFiles(in folder: URL) {
        let fm = FileManager.default
        for url in audioURLs(in: folder) ?? [] {
            try? fm.removeItem(at: url)
        }
    }

    /// The previous build moved removed tracks into `Music/Корзина`. Deleting
    /// tracks is now permanent, so any old trash folder is cleared out.
    nonisolated static func removeLegacyTrash(in folder: URL) {
        let fm = FileManager.default
        let trash = folder.appendingPathComponent("Корзина", isDirectory: true)
        if fm.fileExists(atPath: trash.path) {
            try? fm.removeItem(at: trash)
        }
    }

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
        let keepMissing = folderUnavailable
        playlists = index.playlists
        defaultTracks = index.defaultTracks.filter { track in
            guard let url = track.url else { return false }
            return keepMissing || FileManager.default.fileExists(atPath: url.path)
        }
        customTracks = Dictionary(
            uniqueKeysWithValues: index.customTracks.compactMap { key, list in
                guard let id = UUID(uuidString: key) else { return nil }
                let alive = list.filter { track in
                    guard let url = track.url else { return false }
                    return keepMissing || FileManager.default.fileExists(atPath: url.path)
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
