import SwiftUI
import PhotosUI
import UIKit

private enum TagField: String, CaseIterable, Identifiable {
    case title, artist, album, albumArtist, genre, year, trackNumber, discNumber, composer, comment

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: return "Заголовок"
        case .artist: return "Исполнитель"
        case .album: return "Альбом"
        case .albumArtist: return "Исполнитель альбома"
        case .genre: return "Жанр"
        case .year: return "Год"
        case .trackNumber: return "Номер трека"
        case .discNumber: return "Номер диска"
        case .composer: return "Композитор"
        case .comment: return "Комментарий"
        }
    }

    var symbol: String {
        switch self {
        case .title: return "textformat"
        case .artist: return "person"
        case .album: return "opticaldisc"
        case .albumArtist: return "person.2"
        case .genre: return "music.note"
        case .year: return "calendar"
        case .trackNumber: return "number"
        case .discNumber: return "opticaldiscdrive"
        case .composer: return "music.quarternote.3"
        case .comment: return "text.bubble"
        }
    }
}

struct TagEditorView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    let track: Track

    @State private var draft: Track
    @State private var editing = false
    @State private var showExitDialog = false
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var copied = false

    init(track: Track) {
        self.track = track
        _draft = State(initialValue: track)
    }

    private var canEdit: Bool { track.source == .local }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()

            VStack(spacing: 0) {
                header
                infoBlock
                fields
                bottomBar
            }

            if showExitDialog {
                exitDialog
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    let compressed = image.jpegData(compressionQuality: 0.86) ?? data
                    await MainActor.run {
                        draft.artworkData = compressed
                    }
                }
                await MainActor.run {
                    photoItem = nil
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            Text("Информация о треке")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(.white)

            HStack {
                GlassIconButton(symbol: "arrow.left", size: 38, iconSize: 18) {
                    if editing {
                        showExitDialog = true
                    } else {
                        dismiss()
                    }
                }
                Spacer()
                if canEdit {
                    GlassIconButton(
                        symbol: editing ? "internaldrive" : "pencil",
                        size: 38,
                        iconSize: 18
                    ) {
                        if editing {
                            save()
                        } else {
                            editing = true
                        }
                    }
                } else {
                    Color.clear.frame(width: 38, height: 38)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }

    // MARK: - Info

    private var infoBlock: some View {
        HStack(alignment: .top, spacing: 14) {
            Button {
                if editing, canEdit { showPhotoPicker = true }
            } label: {
                CoverArt(data: draft.artworkData, seed: draft.title, radius: 14)
                    .frame(width: 100, height: 100)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        if editing, canEdit {
                            Image(systemName: "photo")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .glassCircle(interactive: false)
                                .padding(6)
                        }
                    }
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
            }
            .buttonStyle(.plain)
            .disabled(!editing || !canEdit)

            VStack(alignment: .leading, spacing: 3) {
                Text(draft.duration.preciseClock)
                    .font(.system(size: 16).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.bottom, 1)

                if !draft.infoLine.isEmpty {
                    Text(draft.infoLine)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(hex: 0xD0D0D0))
                }
                if draft.fileSize > 0 {
                    Text(byteString(draft.fileSize))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(hex: 0xD0D0D0))
                }
                Text(draft.format.isEmpty ? "AUDIO" : draft.format)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.dim)
                if draft.isDRM {
                    Text("DRM · теги недоступны для записи")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.dim)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    // MARK: - Fields

    private var fields: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(TagField.allCases) { field in
                    tagField(field)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.80),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func tagField(_ field: TagField) -> some View {
        let text = value(of: field)
        return VStack(alignment: .leading, spacing: 6) {
            Text(field.label)
                .font(.system(size: 10))
                .tracking(0.2)
                .foregroundStyle(editing ? Color(hex: 0x9D9D9D) : Color(hex: 0x8A8A8A))
                .padding(.leading, 2)

            HStack(spacing: 10) {
                Image(systemName: field.symbol)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.white.opacity(editing ? 0.62 : 0.42))
                    .frame(width: 18)

                if editing, canEdit {
                    TextField("", text: binding(for: field))
                        .font(.system(size: 14))
                        .foregroundStyle(Color(hex: 0xF0F0F0))
                        .tint(Theme.pink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } else {
                    Text(text.isEmpty ? "—" : text)
                        .font(.system(size: 14))
                        .foregroundStyle(text.isEmpty ? Color.white.opacity(0.32) : Color(hex: 0xCFCFCF))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background {
                if editing, canEdit {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.055))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.10), .clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                        )
                        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
                }
            }
        }
    }

    private func value(of field: TagField) -> String {
        switch field {
        case .title: return draft.title
        case .artist: return draft.artist
        case .album: return draft.album
        case .albumArtist: return draft.albumArtist
        case .genre: return draft.genre
        case .year: return draft.year.map(String.init) ?? ""
        case .trackNumber: return draft.trackNumber.map(String.init) ?? ""
        case .discNumber: return draft.discNumber.map(String.init) ?? ""
        case .composer: return draft.composer
        case .comment: return draft.comment
        }
    }

    private func binding(for field: TagField) -> Binding<String> {
        Binding(
            get: { value(of: field) },
            set: { newValue in
                switch field {
                case .title: draft.title = newValue
                case .artist: draft.artist = newValue
                case .album: draft.album = newValue
                case .albumArtist: draft.albumArtist = newValue
                case .genre: draft.genre = newValue
                case .year: draft.year = Int(newValue.filter { $0.isNumber }.prefix(4))
                case .trackNumber: draft.trackNumber = Int(newValue.filter { $0.isNumber })
                case .discNumber: draft.discNumber = Int(newValue.filter { $0.isNumber })
                case .composer: draft.composer = newValue
                case .comment: draft.comment = newValue
                }
            }
        )
    }

    // MARK: - Bottom

    private var bottomBar: some View {
        HStack {
            Spacer()
            Button {
                copySummary()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 40)
                    .glass(14)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }

    private func copySummary() {
        let artist = draft.artist.trimmingCharacters(in: .whitespaces)
        let title = draft.title.trimmingCharacters(in: .whitespaces)
        let text = artist.isEmpty ? title : "\(title) — \(artist)"
        UIPasteboard.general.string = text
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await MainActor.run { copied = false }
        }
    }

    private func save() {
        app.library.updateTrack(draft)
        app.player.updateMetadata(draft)
        editing = false
        dismiss()
    }

    // MARK: - Exit dialog

    private var exitDialog: some View {
        ZStack {
            Color.clear
                .background(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.28))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {}

            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text("Выйти без сохранения?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Изменения в тегах не будут записаны")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 18)
                .padding(.top, 21)
                .padding(.bottom, 17)

                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 1)

                HStack(spacing: 0) {
                    Button {
                        showExitDialog = false
                    } label: {
                        Text("Отмена")
                            .font(.system(size: 14.5))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(maxWidth: .infinity)
                            .frame(height: 49)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Rectangle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 1, height: 49)

                    Button {
                        showExitDialog = false
                        dismiss()
                    } label: {
                        Text("Выйти")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.pink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 49)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 274)
            .glass(26)
        }
    }
}
