import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum TrackSort: String, CaseIterable {
    case index = "По порядку"
    case title = "По названию"
    case artist = "По исполнителю"
}

struct MusicPageView: View {
    @EnvironmentObject private var app: AppState

    @State private var query = ""
    @State private var searchOpen = false
    @State private var selectionMode = false
    @State private var selected = Set<UUID>()
    @State private var confirmDelete = false
    @State private var showImporter = false
    @State private var showMenu = false
    @State private var sort: TrackSort = .index
    @State private var restoreTrackID: UUID?
    @State private var restoreBanner: String?
    @State private var restoreFailed = false
    @State private var bannerToken = 0
    @State private var showRename = false
    @State private var renameText = ""
    @FocusState private var searchFocused: Bool

    private var isApple: Bool { app.isApplePlaylist }
    private var isAlbum: Bool { app.selectedAlbum != nil }
    private var showFAB: Bool { !isApple && !isAlbum }

    private var playlistID: UUID? {
        if case .local(let id) = app.selection, !isAlbum { return id }
        return nil
    }

    private var tracks: [Track] {
        processed(app.playlistTracks)
    }

    private func processed(_ input: [Track]) -> [Track] {
        var list = input
        if searchOpen, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            let q = query.trimmingCharacters(in: .whitespaces)
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(q)
                    || $0.artist.localizedCaseInsensitiveContains(q)
                    || $0.album.localizedCaseInsensitiveContains(q)
            }
        }
        switch sort {
        case .index:
            break
        case .title:
            list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist:
            list.sort { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        }
        return list
    }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.bg.ignoresSafeArea()

            // The bottom glass panel is part of the vertical layout instead of
            // floating over the list: the ScrollView ends exactly at the top of
            // the panel, so no row can be hidden under an invisible hit region.
            VStack(spacing: 0) {
                header
                if searchOpen { searchField }
                content
                bottomPanel
            }

            if showMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { showMenu = false }
                headerMenu
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 52)
                    .padding(.trailing, 12)
            }

            if let restoreTrackID,
               let track = app.playlistTracks.first(where: { $0.id == restoreTrackID }) {
                restoreNotice("Восстанавливаю «\(track.title)»…", busy: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 54)
                    .allowsHitTesting(false)
            } else if let restoreBanner {
                restoreNotice(restoreBanner, busy: false, failed: restoreFailed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 54)
                    .allowsHitTesting(false)
            }
        }
        // Page swipes are handled centrally by the pager in ContentView:
        // right returns to the player, left opens Albums in Apple Music mode.

        // The FAB floats just above the bottom panel (116pt tall), matching
        // the old bottom padding of 130pt.
        .overlay(alignment: .bottomLeading) {
            if showFAB {
                Button { showImporter = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .glassCircle()
                }
                .buttonStyle(ObeliskButtonStyle())
                .padding(.leading, 22)
                .padding(.bottom, 130)
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, let playlistID {
                app.library.importFiles(urls, into: playlistID)
            }
        }
        .alert("Удалить выбранные треки?", isPresented: $confirmDelete) {
            Button("Удалить", role: .destructive) {
                let ids = selected
                selected.removeAll()
                selectionMode = false
                app.deleteTracks(ids)
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Треки исчезнут из плеера, а их файлы будут удалены с устройства.")
        }
        .onChange(of: app.playlistTracks.map(\.id)) { ids in
            if selectionMode {
                selected = selected.intersection(Set(ids))
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            GlassIconButton(symbol: "arrow.left", size: 38, iconSize: 18) {
                app.showPlayerMenu = false
                app.setPage(0)
            }

            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                    .lineLimit(1)
                statsText
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color(hex: 0xC9C9C9))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 3)

            if isAlbum {
                GlassIconButton(symbol: "door.left.hand.open", size: 38, iconSize: 18) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        app.exitAlbum()
                    }
                }
            } else {
                // No Albums shortcut here: albums are reached only by swiping
                // left in Apple Music mode.
                GlassIconButton(symbol: "ellipsis", size: 38, iconSize: 18) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showMenu.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .alert("Переименовать плейлист", isPresented: $showRename) {
            TextField("Название", text: $renameText)
            Button("Сохранить") {
                if case .local(let id) = app.selection {
                    app.library.renamePlaylist(id, to: renameText)
                }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var title: String {
        app.playlistTitle
    }

    @ViewBuilder
    private var statsText: some View {
        if isApple, app.selectedAlbum == nil {
            AppleStatsView(apple: app.apple)
        } else {
            Text(stats)
        }
    }

    private var stats: String {
        if let album = app.selectedAlbum {
            let artist = album.artist.isEmpty ? "—" : album.artist
            return "\(artist) · \(album.countText)"
        }
        return app.playlistStats
    }

    private var headerMenu: some View {
        VStack(spacing: 0) {
            ForEach([TrackSort.index, .title, .artist], id: \.self) { option in
                Button {
                    sort = option
                    showMenu = false
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: sort == option ? "checkmark" : "arrow.up.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 20)
                        Text(option.rawValue)
                            .font(.system(size: 13))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white.opacity(0.94))
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ObeliskButtonStyle())
            }

            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 4)

            if !isApple {
                menuButton(symbol: "square.and.arrow.down", title: "Импорт файлов") {
                    showMenu = false
                    showImporter = true
                }
                menuButton(symbol: "folder", title: "Папка с музыкой…") {
                    showMenu = false
                    app.showSettings = true
                }
                menuButton(symbol: "arrow.clockwise", title: "Пересканировать") {
                    showMenu = false
                    app.library.rescan()
                }
            }
            if let current = app.current, current.source == .local {
                menuButton(symbol: "waveform.badge.plus", title: "Восстановить песню") {
                    showMenu = false
                    restore(current)
                }
            }
            if canRenamePlaylist {
                menuButton(symbol: "pencil", title: "Переименовать плейлист") {
                    showMenu = false
                    renameText = app.playlistTitle
                    showRename = true
                }
            }
        }
        .padding(6)
        .frame(width: 220)
        .glass(18)
    }

    private var canRenamePlaylist: Bool {
        guard !isAlbum, case .local = app.selection else { return false }
        return true
    }

    private func menuButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 10)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(ObeliskButtonStyle())
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            TextField("Поиск", text: $query)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(ObeliskButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .glass(13)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isApple, app.selectedAlbum == nil {
            // The Apple Music list observes the service itself. Publishing the
            // service's state/loading never invalidates AppState or the other
            // pages, so the UI stays responsive while the library loads.
            AppleTracksObserver(apple: app.apple) { loading, authorized, appleTracks in
                if !authorized {
                    permissionState
                } else if appleTracks.isEmpty, loading {
                    loadingState
                } else if appleTracks.isEmpty {
                    emptyState
                } else {
                    trackList(processed(appleTracks))
                }
            }
        } else if tracks.isEmpty {
            emptyState
        } else {
            trackList(tracks)
        }
    }

    private func trackList(_ list: [Track]) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, track in
                    trackRow(index: index, track: track, queue: list)
                }
            }
            .padding(.bottom, listBottomPadding)
        }
    }

    private func trackRow(index: Int, track: Track, queue: [Track]) -> some View {
        let playing = app.current?.id == track.id
        return HStack(spacing: 8) {
                if selectionMode {
                    Image(systemName: selected.contains(track.id) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(track.source == .local ? Theme.pink : Color.white.opacity(0.25))
                        .frame(width: 28)
                } else {
                    Text("\(index + 1).")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(playing ? Theme.pink : Color(hex: 0x8F8F8F))
                        .frame(width: 28, alignment: .trailing)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(rowTitle(track))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(hex: 0xECECEC))
                        .lineLimit(1)
                    Text(track.technicalLine)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(hex: 0x7D7D7D))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(track.duration.clock)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color(hex: 0xB0B0B0))
            }
            .padding(.horizontal, 12)
            .frame(height: 62)
            .background {
                if playing {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.pink.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.07), .clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Theme.pink.opacity(0.22), lineWidth: 1)
                        )
                        .padding(.horizontal, 6)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
            }
            .contentShape(Rectangle())
            .modifier(TrackRowTapModifier {
                if selectionMode {
                    if track.source == .local {
                        if selected.contains(track.id) { selected.remove(track.id) }
                        else { selected.insert(track.id) }
                    }
                } else {
                    app.play(track, queue: queue)
                }
            })
            .contextMenu {
                if track.source == .local {
                    Button {
                        restore(track)
                    } label: {
                        Label("Восстановить песню", systemImage: "waveform.badge.plus")
                    }
                }
            }
    }

    private func rowTitle(_ track: Track) -> String {
        guard !track.artist.isEmpty else { return track.title }
        return track.source == .appleMusic
            ? "\(track.artist) — \(track.title)"
            : "\(track.artist) - \(track.title)"
    }

    private var permissionState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "music.note.list")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(Theme.pink)
            Text("Нужен доступ к медиатеке")
                .font(.system(size: 16, weight: .semibold))
            Text("Он появится в списке «Песни» приложения «Музыка» — включая треки, добавленные по «+».")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0x9A9A9A))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("Разрешить доступ") {
                app.apple.requestAccess()
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(height: 44)
            .glass(14)
            .buttonStyle(ObeliskButtonStyle())
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Theme.pink)
                .scaleEffect(1.3)
            Text("Загружаю медиатеку Apple Music…")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            Text("Список треков появится здесь, как только библиотека загрузится. Остальные экраны работают как обычно.")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0x9A9A9A))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: isApple ? "music.note.list" : "music.note")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(Color.white.opacity(0.35))
            Text(isApple ? "В медиатеке пусто" : "Здесь пока пусто")
                .font(.system(size: 16, weight: .semibold))
            Text(isApple
                 ? "Добавьте музыку в приложении «Музыка» — треки появятся здесь."
                 : "Нажмите «+», чтобы добавить аудиофайлы, или выберите папку с загрузками (например, Yandex Browser) — плеер будет играть оригиналы прямо из неё.")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0x9A9A9A))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            if !isApple {
                FolderPickerButton { url in
                    await app.chooseMusicFolder(url)
                }
                .padding(.top, 6)
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Bottom slab

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            if selectionMode {
                HStack {
                    Button("Удалить (\(selected.count))") {
                        confirmDelete = true
                    }
                    .disabled(selected.isEmpty)
                    .opacity(selected.isEmpty ? 0.45 : 1)

                    Spacer()

                    Button("Отмена") {
                        selectionMode = false
                        selected.removeAll()
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .buttonStyle(ObeliskButtonStyle())
                .padding(.horizontal, 20)
                .frame(height: 48)
            } else {
                HStack(spacing: 24) {
                    Spacer()
                    if !isApple {
                        if let current = app.current, current.source == .local {
                            Button {
                                restore(current)
                            } label: {
                                Image(systemName: "waveform.badge.plus")
                                    .font(.system(size: 19, weight: .regular))
                                    .frame(width: 34, height: 40)
                            }
                            .buttonStyle(ObeliskButtonStyle())
                            .accessibilityLabel("Восстановить песню")
                        }
                        Button {
                            selectionMode = true
                            searchOpen = false
                            query = ""
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 19, weight: .regular))
                                .frame(width: 34, height: 40)
                        }
                        .buttonStyle(ObeliskButtonStyle())
                    }
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            searchOpen.toggle()
                        }
                        if searchOpen {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                searchFocused = true
                            }
                        } else {
                            query = ""
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19, weight: .medium))
                            .frame(width: 34, height: 40)
                    }
                    .buttonStyle(ObeliskButtonStyle())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .frame(height: 48)
            }

            HStack(spacing: 10) {
                Button {
                    app.setPage(0)
                } label: {
                    Text(miniTitle)
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ObeliskButtonStyle(scale: 0.98, opacity: 0.65))

                HStack(spacing: 14) {
                    Button { app.previous() } label: {
                        Image(systemName: "backward.end")
                            .font(.system(size: 18, weight: .medium))
                            .frame(width: 34, height: 44)
                    }
                    TransportPlayButton(apple: app.apple, iconSize: 22, width: 34, height: 44)
                    Button { app.next() } label: {
                        Image(systemName: "forward.end")
                            .font(.system(size: 18, weight: .medium))
                            .frame(width: 34, height: 44)
                    }
                }
                .foregroundStyle(.white)
                .buttonStyle(ObeliskButtonStyle(scale: 0.86, opacity: 0.7))
            }
            .padding(.horizontal, 18)
            .frame(height: 50)
        }
        .padding(.bottom, 18)
        .background {
            CoverPanelBackground(
                data: app.current?.artworkData,
                seed: app.current?.title ?? "Obelisk",
                radius: 24
            )
            .ignoresSafeArea(edges: .bottom)
        }
    }

    /// Extra clearance kept below the last row so it can scroll clear of the
    /// floating "+" button (54pt tall, sitting 14pt above the panel) on local
    /// playlists; Apple Music and album lists have no FAB.
    private var listBottomPadding: CGFloat { showFAB ? 84 : 20 }

    private var miniTitle: String {
        guard let track = app.current else { return "Ничего не играет" }
        return track.artist.isEmpty ? track.title : "\(track.artist) — \(track.title)"
    }

    // MARK: - Restore broken songs

    private func restoreNotice(_ text: String, busy: Bool, failed: Bool = false) -> some View {
        HStack(spacing: 9) {
            if busy {
                ProgressView()
                    .tint(Theme.pink)
                    .scaleEffect(0.8)
            } else {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(Theme.pink)
            }
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glass(16)
        .padding(.horizontal, 24)
    }

    /// Re-encodes a broken local file into a clean, seekable M4A. Works for
    /// songs that play from the start but cannot be scrubbed because of a
    /// damaged container / missing MP3 index (Xing header).
    private func restore(_ track: Track) {
        guard restoreTrackID == nil, track.source == .local else { return }
        restoreTrackID = track.id
        restoreFailed = false
        withAnimation(.easeOut(duration: 0.16)) { restoreBanner = nil }
        let name = track.title
        Task { @MainActor in
            let updated = await app.library.restore(track)
            restoreTrackID = nil
            if let updated {
                if app.source == .local, app.player.current?.id == updated.id {
                    // Point the live engine at the repaired file and keep
                    // playing if it was playing before the restore.
                    app.player.reload(updated)
                } else {
                    // Keep the queue entry in sync even while another source
                    // is active, so the old (deleted) URL is never loaded.
                    app.player.updateMetadata(updated)
                }
                showRestoreBanner("«\(name)» восстановлена — теперь её можно листать", failed: false)
            } else {
                showRestoreBanner("Не удалось восстановить «\(name)»", failed: true)
            }
        }
    }

    private func showRestoreBanner(_ text: String, failed: Bool) {
        bannerToken += 1
        let token = bannerToken
        restoreFailed = failed
        withAnimation(.easeOut(duration: 0.18)) { restoreBanner = text }
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard bannerToken == token else { return }
            withAnimation(.easeOut(duration: 0.25)) { restoreBanner = nil }
        }
    }
}

/// Lets the user point the local library at any folder from the Files app
/// (for instance the Yandex Browser downloads folder) and scans it in place.
private struct FolderPickerButton: View {
    let choose: @MainActor (URL) async -> String?
    @State private var showPicker = false
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        Button {
            showPicker = true
        } label: {
            HStack(spacing: 7) {
                if busy {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.75)
                }
                Text(busy ? "Сканирую папку…" : "Выбрать папку с музыкой…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 18)
            .frame(height: 42)
            .glass(14)
        }
        .buttonStyle(ObeliskButtonStyle())
        .disabled(busy)
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                busy = true
                Task { @MainActor in
                    let error = await choose(url)
                    busy = false
                    if let error { errorText = error }
                }
            case .failure(let error):
                errorText = error.localizedDescription
            }
        }
        .alert(
            "Папка с музыкой",
            isPresented: Binding(
                get: { errorText != nil },
                set: { if !$0 { errorText = nil } }
            )
        ) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }
}

/// Observes the Apple Music service so only this list (and its stats) updates
/// when the library finishes loading or starts loading.
private struct AppleTracksObserver<Content: View>: View {
    @ObservedObject var apple: AppleMusicService
    @ViewBuilder let content: (_ loading: Bool, _ authorized: Bool, _ tracks: [Track]) -> Content

    var body: some View {
        content(apple.loading, apple.authorized, apple.tracks)
    }
}

private struct AppleStatsView: View {
    @ObservedObject var apple: AppleMusicService

    var body: some View {
        let tracks = apple.tracks
        let duration = tracks.reduce(0) { $0 + $1.duration }
        let size = tracks.reduce(Int64(0)) { $0 + $1.fileSize }
        if size > 0 {
            Text("\(tracks.count) / \(duration.longClock) / \(byteString(size))")
        } else {
            Text("\(tracks.count) / \(duration.longClock)")
        }
    }
}

/// Row tap handling that never fires while the finger is scrolling or
/// swiping. The drag is tracked in **global** screen coordinates: while a page
/// swipe slides the whole row along under the finger, a local-space translation
/// shrinks back towards zero (the row follows the touch), which made a swipe
/// look like a tap. Global translation stays equal to the real finger travel,
/// so a scroll or page drag fails the tap check instead of also playing.
private struct TrackRowTapModifier: ViewModifier {
    let action: () -> Void
    @GestureState private var pressed = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.08), value: pressed)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($pressed) { value, state, _ in
                        let dx = abs(value.translation.width)
                        let dy = abs(value.translation.height)
                        if dx < 8, dy < 8 { state = true }
                    }
                    .onEnded { value in
                        let dx = abs(value.translation.width)
                        let dy = abs(value.translation.height)
                        guard dx < 8, dy < 8 else { return }
                        action()
                    }
            )
    }
}
