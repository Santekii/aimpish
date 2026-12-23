import Foundation
import AVFoundation

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    var time: TimeInterval?
    var text: String
}

struct LyricsDoc: Hashable {
    var raw: String
    var synced: Bool
    var source: String
    var lines: [LyricLine]
}

struct LyricsCandidate: Identifiable {
    let id = UUID()
    var source: String
    var title: String
    var artist: String
    var duration: TimeInterval?
    var note: String
    var lrc: String?
    var plain: String?
    var remoteURL: URL?
}

enum LyricsParser {
    private static let tagRegex = try! NSRegularExpression(
        pattern: "\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]"
    )

    static func parse(_ text: String, source: String) -> LyricsDoc {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var timed: [(TimeInterval, String)] = []
        var plain: [String] = []
        var hasTime = false

        for line in lines {
            let ns = line as NSString
            let matches = tagRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            if matches.isEmpty {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { plain.append(trimmed) }
                continue
            }
            hasTime = true
            let content = tagRegex.stringByReplacingMatches(
                in: line,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespaces)
            if content.isEmpty { continue }

            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2))) ?? 0
                var fraction = 0.0
                if match.range(at: 3).location != NSNotFound {
                    let raw = ns.substring(with: match.range(at: 3))
                    fraction = (Double(raw) ?? 0) / pow(10, Double(raw.count))
                }
                timed.append((minutes * 60 + seconds + fraction, content))
            }
        }

        if hasTime, !timed.isEmpty {
            timed.sort { $0.0 < $1.0 }
            let result = timed.map { LyricLine(time: $0.0, text: $0.1) }
            return LyricsDoc(raw: normalized, synced: true, source: source, lines: result)
        }

        let result = plain.map { LyricLine(time: nil, text: $0) }
        return LyricsDoc(raw: normalized, synced: false, source: source, lines: result)
    }

    static func lineIndex(in doc: LyricsDoc, at position: TimeInterval) -> Int {
        guard !doc.lines.isEmpty else { return -1 }
        guard doc.synced else { return 0 }

        var result = -1
        for (index, line) in doc.lines.enumerated() {
            if let time = line.time, time <= position + 0.15 {
                result = index
            } else {
                break
            }
        }
        return result
    }
}

struct CachedLyrics: Codable {
    var raw: String
    var synced: Bool
    var source: String
}

@MainActor
final class LyricsStore: ObservableObject {
    @Published private(set) var cache: [String: CachedLyrics] = [:]
    @Published private(set) var busy = false
    @Published var statusText = ""

    private let cacheURL: URL
    private let session: URLSession
    private let saveQueue = DispatchQueue(label: "com.aimpish.lyrics.save", qos: .utility)
    private var parsed: [String: LyricsDoc] = [:]

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        cacheURL = docs.appendingPathComponent("lyrics.json")
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = [
            "User-Agent": "Obelisk/1.0 (iOS local player)"
        ]
        session = URLSession(configuration: config)
        if let data = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode([String: CachedLyrics].self, from: data) {
            cache = decoded
        }
    }

    // MARK: - Cache

    func doc(for track: Track) -> LyricsDoc? {
        let key = track.identity
        if let cached = parsed[key] { return cached }
        guard let entry = cache[key] else { return nil }
        let doc = LyricsParser.parse(entry.raw, source: entry.source)
        parsed[key] = doc
        return doc
    }

    func attach(_ doc: LyricsDoc, to track: Track) {
        let key = track.identity
        let raw = doc.raw
        cache[key] = CachedLyrics(raw: raw, synced: doc.synced, source: doc.source)
        parsed[key] = doc
        save()
        objectWillChange.send()
    }

    func attach(raw: String, source: String, synced: Bool? = nil, to track: Track) {
        let key = track.identity
        let doc = LyricsParser.parse(raw, source: source)
        let value = synced ?? doc.synced
        cache[key] = CachedLyrics(raw: raw, synced: value, source: source)
        parsed[key] = nil
        save()
        objectWillChange.send()
    }

    func remove(for track: Track) {
        let key = track.identity
        cache[key] = nil
        parsed[key] = nil
        save()
        objectWillChange.send()
    }

    private func save() {
        let snapshot = cache
        let url = cacheURL
        saveQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Local sources

    nonisolated private static func sidecarText(for url: URL) -> String? {
        let lrc = url.deletingPathExtension().appendingPathExtension("lrc")
        if let text = try? String(contentsOf: lrc, encoding: .utf8), !text.isEmpty {
            return text
        }
        return nil
    }

    nonisolated private static func embeddedText(for url: URL) -> String? {
        let asset = AVURLAsset(url: url)
        for item in asset.metadata {
            guard let id = item.identifier?.rawValue else { continue }
            let lower = id.lowercased()
            guard lower.contains("uslt") || lower.contains("©lyr") || lower.contains("lyrics") else {
                continue
            }
            if let value = item.stringValue, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Returns the lyrics attached to the track, or tries local sources and then auto-search.
    func resolve(for track: Track, allowNetwork: Bool = true) async -> LyricsDoc? {
        if let cached = doc(for: track) { return cached }

        if let url = track.url {
            let embedded = await Task.detached(priority: .utility) {
                Self.embeddedText(for: url)
            }.value
            if let embedded {
                let doc = LyricsParser.parse(embedded, source: "ТЕГ")
                attach(doc, to: track)
                return doc
            }

            let sidecar = await Task.detached(priority: .utility) {
                Self.sidecarText(for: url)
            }.value
            if let sidecar {
                let doc = LyricsParser.parse(sidecar, source: "LRC")
                attach(doc, to: track)
                return doc
            }
        }

        guard allowNetwork else { return nil }
        let candidates = await search(query: "", for: track)
        guard let best = bestCandidate(from: candidates) else { return nil }
        guard let doc = await resolve(candidate: best) else { return nil }
        attach(doc, to: track)
        return doc
    }

    // MARK: - Romaji (fetched, not transliterated)

    private var romajiParsed: [String: LyricsDoc] = [:]
    private var romajiInFlight: Set<String> = []

    /// Looks for an already romanised lyrics text (Genius "romanized" /
    /// "romaji" pages) instead of transliterating kana ourselves.
    func resolveRomaji(for track: Track) async -> LyricsDoc? {
        let key = track.identity
        if let cached = romajiParsed[key] { return cached }
        guard romajiInFlight.insert(key).inserted else { return nil }
        defer { romajiInFlight.remove(key) }

        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        // Genius indexes romanised pages under the English word "romanized"
        // (e.g. "椎名もた (siinamota) - 少女A (Young Girl A) (Romanized)");
        // "romaji" itself usually returns nothing or unrelated hits.
        var queries: [String] = []
        if !artist.isEmpty { queries.append("\(artist) \(title) romanized") }
        queries.append("\(title) romanized")
        if !artist.isEmpty { queries.append("\(artist) \(title) romaji") }
        queries.append("\(title) romaji")

        var found: [LyricsCandidate] = []
        var seen = Set<String>()
        for query in queries {
            let hits = await searchGenius(query: query, track: track)
            for hit in hits {
                let id = hit.remoteURL?.absoluteString ?? hit.title
                if seen.insert(id).inserted { found.append(hit) }
            }
            if found.contains(where: Self.isRomajiCandidate) { break }
        }
        guard !found.isEmpty else { return nil }

        let titleKey = Self.fold(title)
        let artistKey = Self.fold(artist)
        let words = titleKey
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
            .map(String.init)
            .filter { $0.count >= 3 }

        func score(_ candidate: LyricsCandidate) -> Int {
            let cTitle = Self.fold(candidate.title)
            let cArtist = Self.fold(candidate.artist)
            var value = 0
            if Self.isRomajiCandidate(candidate) { value += 100 }
            if cTitle.contains(titleKey) { value += 60 }
            if !artistKey.isEmpty, cTitle.contains(artistKey) || cArtist.contains(artistKey) {
                value += 40
            }
            if !words.isEmpty {
                let hits = words.filter { cTitle.contains($0) }.count
                value += Int((Double(hits) / Double(words.count) * 36).rounded())
            }
            return value
        }

        let ranked = found.enumerated()
            .map { (candidate: $0.element, score: score($0.element), order: $0.offset) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .map { $0.candidate }

        for candidate in ranked.prefix(8) {
            let flagged = Self.isRomajiCandidate(candidate)
            let titleMatch = Self.fold(candidate.title).contains(titleKey)
            guard flagged || titleMatch else { continue }
            let raw: String?
            if let plain = candidate.plain, !plain.isEmpty {
                raw = plain
            } else if let lrc = candidate.lrc, !lrc.isEmpty {
                raw = lrc
            } else if let url = candidate.remoteURL, let html = await fetchString(url) {
                raw = await Task.detached(priority: .userInitiated) {
                    LyricsStore.extractGeniusLyrics(from: html)
                }.value
            } else {
                raw = nil
            }
            guard let raw, !raw.isEmpty else { continue }
            let doc = LyricsParser.parse(raw, source: candidate.source.uppercased() + " ROMAJI")
            // Only accept text that really is Latin-script lyrics; kana/kanji
            // originals or wrong songs are rejected.
            guard Self.looksRomanised(doc) else { continue }
            romajiParsed[key] = doc
            return doc
        }
        return nil
    }

    private static func isRomajiCandidate(_ candidate: LyricsCandidate) -> Bool {
        let title = candidate.title.lowercased()
        return title.contains("romaji")
            || title.contains("romanized")
            || title.contains("romanised")
            || title.contains("romanization")
            || title.contains("ромадзи")
            || title.contains("ромаджи")
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the text is mostly Latin letters (already romanised rather
    /// than kana/kanji/cyrillic).
    private static func looksRomanised(_ doc: LyricsDoc) -> Bool {
        var latin = 0
        var other = 0
        for line in doc.lines {
            for scalar in line.text.unicodeScalars {
                guard CharacterSet.letters.contains(scalar) else { continue }
                if scalar.value < 128 { latin += 1 } else { other += 1 }
            }
        }
        return latin >= 40 && Double(latin) / Double(max(latin + other, 1)) > 0.85
    }

    // MARK: - Search

    func search(query: String, for track: Track, sourceFilter: String? = nil) async -> [LyricsCandidate] {
        busy = true
        statusText = "Поиск…"
        defer { busy = false }

        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        let artist: String
        if cleaned.isEmpty {
            title = track.title
            artist = track.artist
        } else {
            let parts = cleaned.components(separatedBy: " - ")
            if parts.count >= 2 {
                artist = parts[0].trimmingCharacters(in: .whitespaces)
                title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            } else {
                title = cleaned
                artist = ""
            }
        }

        var results: [LyricsCandidate] = []
        let provider = sourceFilter?.lowercased()

        if provider == nil || provider == "lrclib" {
            results.append(contentsOf: await searchLrclib(title: title, artist: artist, query: cleaned, track: track))
        }
        if provider == nil || provider == "musixmatch" {
            results.append(contentsOf: await searchMusixmatch(title: title, artist: artist, track: track))
        }
        if provider == nil || provider == "genius" {
            results.append(contentsOf: await searchGenius(query: cleaned, track: track))
        }

        statusText = results.isEmpty ? "Ничего не найдено" : "Найдено: \(results.count)"
        return results
    }

    private func bestCandidate(from candidates: [LyricsCandidate]) -> LyricsCandidate? {
        guard !candidates.isEmpty else { return nil }
        let target = candidates.first
        return candidates.sorted { lhs, rhs in
            let lSynced = lhs.lrc != nil && lhs.plain == nil
            let rSynced = rhs.lrc != nil && rhs.plain == nil
            if lSynced != rSynced { return lSynced }
            let lSameSource = lhs.source == target?.source
            let rSameSource = rhs.source == target?.source
            if lSameSource != rSameSource { return lSameSource }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }.first
    }

    func resolve(candidate: LyricsCandidate) async -> LyricsDoc? {
        if let lrc = candidate.lrc, !lrc.isEmpty {
            return LyricsParser.parse(lrc, source: candidate.source.uppercased())
        }
        if let plain = candidate.plain, !plain.isEmpty {
            return LyricsParser.parse(plain, source: candidate.source.uppercased())
        }
        if let url = candidate.remoteURL {
            guard let html = await fetchString(url) else { return nil }
            // HTML parsing is regex-heavy: keep it off the main thread.
            let text = await Task.detached(priority: .userInitiated) {
                LyricsStore.extractGeniusLyrics(from: html)
            }.value
            guard let text, !text.isEmpty else { return nil }
            return LyricsParser.parse(text, source: candidate.source.uppercased())
        }
        return nil
    }

    // MARK: - lrclib

    private struct LrclibItem: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private func searchLrclib(title: String, artist: String, query: String, track: Track) async -> [LyricsCandidate] {
        var found: [LrclibItem] = []

        if !title.isEmpty {
            var components = URLComponents(string: "https://lrclib.net/api/search")!
            var items = [URLQueryItem(name: "track_name", value: title)]
            if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
            components.queryItems = items
            found.append(contentsOf: await fetchLrclib(components.url))
        }

        if found.isEmpty {
            var components = URLComponents(string: "https://lrclib.net/api/search")!
            components.queryItems = [URLQueryItem(name: "q", value: query.isEmpty ? "\(artist) \(title)" : query)]
            found.append(contentsOf: await fetchLrclib(components.url))
        }

        if found.isEmpty, !Self.stripTitle(title).isEmpty, Self.stripTitle(title) != title {
            let stripped = Self.stripTitle(title)
            var components = URLComponents(string: "https://lrclib.net/api/search")!
            components.queryItems = [URLQueryItem(name: "q", value: stripped)]
            found.append(contentsOf: await fetchLrclib(components.url))
        }

        return found.compactMap { item in
            guard let lrc = item.syncedLyrics, !lrc.isEmpty else {
                guard let plain = item.plainLyrics, !plain.isEmpty else { return nil }
                return LyricsCandidate(
                    source: "lrclib",
                    title: item.trackName ?? title,
                    artist: item.artistName ?? artist,
                    duration: item.duration,
                    note: "обычный текст",
                    lrc: nil,
                    plain: plain,
                    remoteURL: nil
                )
            }
            return LyricsCandidate(
                source: "lrclib",
                title: item.trackName ?? title,
                artist: item.artistName ?? artist,
                duration: item.duration,
                note: "синхронный LRC",
                lrc: lrc,
                plain: nil,
                remoteURL: nil
            )
        }
    }

    private func fetchLrclib(_ url: URL?) async -> [LrclibItem] {
        guard let url else { return [] }
        do {
            let (data, _) = try await session.data(from: url)
            return (try? JSONDecoder().decode([LrclibItem].self, from: data)) ?? []
        } catch {
            return []
        }
    }

    // MARK: - Musixmatch (optional key)

    private var musixmatchKey: String {
        ProcessInfo.processInfo.environment["MUSIXMATCH_KEY"]
            ?? UserDefaults.standard.string(forKey: "musixmatch.key")
            ?? ""
    }

    private func searchMusixmatch(title: String, artist: String, track: Track) async -> [LyricsCandidate] {
        let key = musixmatchKey
        guard !key.isEmpty, !title.isEmpty else { return [] }

        var components = URLComponents(string: "https://api.musixmatch.com/ws/1.1/track.search")!
        components.queryItems = [
            URLQueryItem(name: "q_track", value: title),
            URLQueryItem(name: "q_artist", value: artist),
            URLQueryItem(name: "page_size", value: "5"),
            URLQueryItem(name: "apikey", value: key)
        ]
        guard let url = components.url,
              let json = await fetchJSON(url) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let body = message["body"] as? [String: Any],
              let list = body["track_list"] as? [[String: Any]] else {
            return []
        }

        var candidates: [LyricsCandidate] = []
        for entry in list {
            guard let info = entry["track"] as? [String: Any],
                  let id = info["track_id"] as? Int,
                  let name = info["track_name"] as? String,
                  let singer = info["artist_name"] as? String else { continue }

            var subComponents = URLComponents(string: "https://api.musixmatch.com/ws/1.1/track.subtitle.get")!
            subComponents.queryItems = [
                URLQueryItem(name: "track_id", value: String(id)),
                URLQueryItem(name: "subtitle_format", value: "lrc"),
                URLQueryItem(name: "apikey", value: key)
            ]
            guard let subURL = subComponents.url,
                  let subJSON = await fetchJSON(subURL) as? [String: Any],
                  let subMessage = subJSON["message"] as? [String: Any],
                  let subBody = subMessage["body"] as? [String: Any],
                  let subtitle = subBody["subtitle"] as? [String: Any],
                  let text = subtitle["subtitle_body"] as? String,
                  !text.isEmpty else { continue }

            let synced = text.contains("[") && text.contains(":")
            candidates.append(
                LyricsCandidate(
                    source: "Musixmatch",
                    title: name,
                    artist: singer,
                    duration: (info["track_length"] as? Double),
                    note: synced ? "синхронный LRC" : "обычный текст",
                    lrc: synced ? text : nil,
                    plain: synced ? nil : text,
                    remoteURL: nil
                )
            )
        }
        return candidates
    }

    // MARK: - Genius

    private func searchGenius(query: String, track: Track) async -> [LyricsCandidate] {
        let text = query.isEmpty ? "\(track.artist) \(track.title)" : query
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://genius.com/api/search/multi?q=\(encoded)"),
              let json = await fetchJSON(url) as? [String: Any],
              let response = json["response"] as? [String: Any],
              let sections = response["sections"] as? [[String: Any]] else {
            return []
        }

        var candidates: [LyricsCandidate] = []
        var seen = Set<String>()
        for section in sections {
            // Genius puts the best match in a `top_hit` section and repeats it
            // in `song`; both contain the romanised/lyrics pages. Other
            // sections (lyric snippets, videos, artists) are not full songs.
            let type = section["type"] as? String
            guard type == "song" || type == "top_hit" else { continue }
            let hits = section["hits"] as? [[String: Any]] ?? []
            for hit in hits {
                guard let result = hit["result"] as? [String: Any],
                      (result["_type"] as? String) == "song",
                      let title = result["title"] as? String,
                      title.lowercased() != "deleted",
                      let pageURL = result["url"] as? String,
                      pageURL.contains("genius.com"),
                      let url = URL(string: pageURL),
                      seen.insert(pageURL).inserted else { continue }
                let artist = (result["primary_artist"] as? [String: Any])?["name"] as? String ?? ""
                candidates.append(
                    LyricsCandidate(
                        source: "Genius",
                        title: title,
                        artist: artist,
                        duration: nil,
                        note: "текст со страницы Genius",
                        lrc: nil,
                        plain: nil,
                        remoteURL: url
                    )
                )
                if candidates.count >= 8 { return candidates }
            }
        }
        return candidates
    }

    nonisolated static func extractGeniusLyrics(from html: String) -> String? {
        let ns = html as NSString
        guard let openRegex = try? NSRegularExpression(
            pattern: "<div[^>]*data-lyrics-container=\"true\"[^>]*>",
            options: []
        ), let tagRegex = try? NSRegularExpression(pattern: "<div\\b|</div>", options: []) else {
            return nil
        }

        var containers: [String] = []
        var searchStart = 0
        while searchStart < ns.length {
            let range = NSRange(location: searchStart, length: ns.length - searchStart)
            guard let open = openRegex.firstMatch(in: html, options: [], range: range) else { break }
            var depth = 1
            var cursor = open.range.upperBound
            var closeEnd = -1
            while cursor < ns.length {
                let tagRange = NSRange(location: cursor, length: ns.length - cursor)
                guard let tag = tagRegex.firstMatch(in: html, options: [], range: tagRange) else { break }
                let token = ns.substring(with: tag.range)
                if token == "<div" { depth += 1 } else { depth -= 1 }
                cursor = tag.range.upperBound
                if depth == 0 {
                    closeEnd = tag.range.location
                    break
                }
            }
            guard closeEnd > open.range.upperBound else { break }
            let body = ns.substring(with: NSRange(
                location: open.range.upperBound,
                length: closeEnd - open.range.upperBound
            ))
            containers.append(body)
            searchStart = closeEnd
        }

        guard !containers.isEmpty else { return nil }
        let cleaned = containers.map { cleanHTML(stripExcluded($0)) }.joined(separator: "\n\n")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Genius prepends contributor headers / "Translations" menus inside the
    /// lyrics container marked as excluded from selection. Drop those blocks
    /// so the first lyric line is real text.
    nonisolated private static func stripExcluded(_ body: String) -> String {
        let ns = body as NSString
        guard let openRegex = try? NSRegularExpression(
            pattern: "<div[^>]*data-exclude-from-selection=\"true\"[^>]*>",
            options: []
        ), let tagRegex = try? NSRegularExpression(pattern: "<div\\b|</div>", options: []) else {
            return body
        }
        var result = ""
        var searchStart = 0
        while searchStart < ns.length {
            let range = NSRange(location: searchStart, length: ns.length - searchStart)
            guard let open = openRegex.firstMatch(in: body, options: [], range: range) else { break }
            if open.range.location > searchStart {
                result += ns.substring(with: NSRange(
                    location: searchStart,
                    length: open.range.location - searchStart
                ))
            }
            var depth = 1
            var cursor = open.range.upperBound
            var closeEnd = ns.length
            while cursor < ns.length {
                let tagRange = NSRange(location: cursor, length: ns.length - cursor)
                guard let tag = tagRegex.firstMatch(in: body, options: [], range: tagRange) else { break }
                let token = ns.substring(with: tag.range)
                if token == "<div" { depth += 1 } else { depth -= 1 }
                cursor = tag.range.upperBound
                if depth == 0 {
                    closeEnd = cursor
                    break
                }
            }
            searchStart = closeEnd
        }
        if searchStart < ns.length {
            result += ns.substring(with: NSRange(location: searchStart, length: ns.length - searchStart))
        }
        return result
    }

    nonisolated private static func cleanHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</p>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text
    }

    nonisolated private static func decodeEntities(_ value: String) -> String {
        var text = value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        let numeric = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]+);", options: [])
        guard let numeric else { return text }
        let matches = numeric.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        for match in matches.reversed() {
            let ns = text as NSString
            let hex = ns.substring(with: match.range(at: 1)) == "x"
            let digits = ns.substring(with: match.range(at: 2))
            guard let code = UInt32(digits, radix: hex ? 16 : 10),
                  let scalar = Unicode.Scalar(code) else { continue }
            text = ns.replacingCharacters(in: match.range, with: String(Character(scalar)))
        }
        return text
    }

    // MARK: - Networking helpers

    private func fetchString(_ url: URL) async -> String? {
        do {
            let (data, _) = try await session.data(from: url)
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private func fetchJSON(_ url: URL) async -> Any? {
        do {
            let (data, _) = try await session.data(from: url)
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            return nil
        }
    }

    static func stripTitle(_ title: String) -> String {
        var value = title
        let patterns = [
            "(?i)\\s*[\\(\\[].*?(cover|feat\\.?|ft\\.?|prod\\.?|official|lyrics?|nightcore|sped up|slowed|reverb|remix|version|ver\\.?|tv size|full).*?[\\)\\]]",
            "(?i)\\s*[-–—]\\s*(cover|feat\\.?.*|prod\\.?.*|official.*|lyrics?.*|nightcore.*|sped up.*|slowed.*)$",
            "(?i)\\s*\\([^)]*\\)"
        ]
        for pattern in patterns {
            value = value.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
