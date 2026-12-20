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
