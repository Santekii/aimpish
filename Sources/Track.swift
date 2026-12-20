import Foundation

enum TrackSource: String, Codable, Hashable {
    case local
    case appleMusic
}

enum RepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

struct Track: Identifiable, Hashable, Codable {
    let id: UUID
    var source: TrackSource
    var url: URL?
    var persistentID: UInt64?

    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var genre: String
    var composer: String
    var comment: String
    var year: Int?
    var trackNumber: Int?
    var discNumber: Int?

    var duration: TimeInterval
    var format: String
    var sampleRate: Int
    var bitrate: Int
    var channels: Int
    var fileSize: Int64
    var isDRM: Bool

    var artworkData: Data?

    init(
        id: UUID = UUID(),
        source: TrackSource,
        url: URL? = nil,
        persistentID: UInt64? = nil,
        title: String,
        artist: String = "",
        album: String = "",
        albumArtist: String = "",
        genre: String = "",
        composer: String = "",
        comment: String = "",
        year: Int? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        duration: TimeInterval = 0,
        format: String = "",
        sampleRate: Int = 0,
        bitrate: Int = 0,
        channels: Int = 2,
        fileSize: Int64 = 0,
        isDRM: Bool = false,
        artworkData: Data? = nil
    ) {
        self.id = id
        self.source = source
        self.url = url
        self.persistentID = persistentID
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.genre = genre
        self.composer = composer
        self.comment = comment
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.format = format
        self.sampleRate = sampleRate
        self.bitrate = bitrate
        self.channels = channels
        self.fileSize = fileSize
        self.isDRM = isDRM
        self.artworkData = artworkData
    }

    var identity: String {
        if let persistentID {
            return "am-\(persistentID)"
        }
        return url?.path ?? id.uuidString
    }

    var displayTitle: String {
        artist.isEmpty ? title : "\(artist) — \(title)"
    }

    var channelText: String {
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        default: return "\(channels) ch"
        }
    }

    var technicalLine: String {
        if source == .appleMusic {
            return isDRM ? "Apple Music :: DRM" : "Apple Music :: Lossless"
        }
        var parts: [String] = [format.isEmpty ? "AUDIO" : format]
        if sampleRate > 0 {
            parts.append(sampleRate % 1000 == 0
                         ? "\(sampleRate / 1000) kHz"
                         : String(format: "%.1f kHz", Double(sampleRate) / 1000))
        }
        if bitrate > 0 {
            parts.append("\(bitrate) kbps")
        }
        parts.append(channelText)
        return parts.joined(separator: " :: ")
    }

    var infoLine: String {
        var parts: [String] = []
        if sampleRate > 0 {
            parts.append(sampleRate % 1000 == 0
                         ? "\(sampleRate / 1000) kHz"
                         : String(format: "%.1f kHz", Double(sampleRate) / 1000))
        }
        if bitrate > 0 { parts.append("\(bitrate) kbps") }
        parts.append(channelText)
        return parts.joined(separator: ", ")
    }
}

// MARK: - Codable (artwork is stored in separate files, not in library.json)

extension Track {
    private enum CodingKeys: String, CodingKey {
        case id, source, url, persistentID
        case title, artist, album, albumArtist, genre, composer, comment
        case year, trackNumber, discNumber
        case duration, format, sampleRate, bitrate, channels, fileSize, isDRM
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        source = try c.decode(TrackSource.self, forKey: .source)
        url = try c.decodeIfPresent(URL.self, forKey: .url)
        persistentID = try c.decodeIfPresent(UInt64.self, forKey: .persistentID)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        albumArtist = try c.decode(String.self, forKey: .albumArtist)
        genre = try c.decode(String.self, forKey: .genre)
        composer = try c.decode(String.self, forKey: .composer)
        comment = try c.decode(String.self, forKey: .comment)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        format = try c.decode(String.self, forKey: .format)
        sampleRate = try c.decode(Int.self, forKey: .sampleRate)
        bitrate = try c.decode(Int.self, forKey: .bitrate)
        channels = try c.decode(Int.self, forKey: .channels)
        fileSize = try c.decode(Int64.self, forKey: .fileSize)
        isDRM = try c.decode(Bool.self, forKey: .isDRM)
        artworkData = nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(persistentID, forKey: .persistentID)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encode(album, forKey: .album)
        try c.encode(albumArtist, forKey: .albumArtist)
        try c.encode(genre, forKey: .genre)
        try c.encode(composer, forKey: .composer)
        try c.encode(comment, forKey: .comment)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(trackNumber, forKey: .trackNumber)
        try c.encodeIfPresent(discNumber, forKey: .discNumber)
        try c.encode(duration, forKey: .duration)
        try c.encode(format, forKey: .format)
        try c.encode(sampleRate, forKey: .sampleRate)
        try c.encode(bitrate, forKey: .bitrate)
        try c.encode(channels, forKey: .channels)
        try c.encode(fileSize, forKey: .fileSize)
        try c.encode(isDRM, forKey: .isDRM)
    }
}

struct Album: Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var year: Int?
    var tracks: [Track]
    var artworkData: Data?

    var duration: TimeInterval {
        tracks.reduce(0) { $0 + $1.duration }
    }

    var countText: String {
        "\(tracks.count) треков · \(duration.longClock)"
    }

    static func group(_ tracks: [Track]) -> [Album] {
        var order: [String] = []
        var map: [String: Album] = [:]

        for track in tracks {
            let title = track.album.isEmpty ? "Без альбома" : track.album
            let artist = track.albumArtist.isEmpty ? track.artist : track.albumArtist
            let key = "\(artist.lowercased())|\(title.lowercased())"

            if var album = map[key] {
                album.tracks.append(track)
                if album.artworkData == nil { album.artworkData = track.artworkData }
                if album.year == nil { album.year = track.year }
                map[key] = album
            } else {
                order.append(key)
                map[key] = Album(
                    id: key,
                    title: title,
                    artist: artist,
                    year: track.year,
                    tracks: [track],
                    artworkData: track.artworkData
                )
            }
        }

        return order.compactMap { key in
            guard var album = map[key] else { return nil }
            album.tracks.sort { lhs, rhs in
                let l = lhs.discNumber ?? 0
                let r = rhs.discNumber ?? 0
                if l != r { return l < r }
                let ln = lhs.trackNumber ?? 0
                let rn = rhs.trackNumber ?? 0
                if ln != rn { return ln < rn }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return album
        }
        .sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }
}

struct Playlist: Identifiable, Hashable, Codable {
    var id: UUID
    var name: String
    var isDefault: Bool

    var folderName: String {
        id.uuidString
    }
}

extension TimeInterval {
    var formattedDuration: String { clock }
}
