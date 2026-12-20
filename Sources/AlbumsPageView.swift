import SwiftUI

struct AlbumsPageView: View {
    @EnvironmentObject private var app: AppState
    @State private var query = ""

    private var albums: [Album] {
        let all = app.allAlbums
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ZStack {
            AmbientBackdrop(data: app.current?.artworkData, seed: app.current?.title ?? "Альбомы")

            if let album = app.selectedAlbum {
                AlbumDetailView(album: album) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        app.selectedAlbum = nil
                    }
                }
            } else {
                gridPage
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 30)
                            .onEnded { value in
                                let dx = value.translation.width
                                let dy = value.translation.height
                                guard abs(dx) > abs(dy) * 1.4, abs(dx) > 50 else { return }
                                if dx > 0 { app.page = 1 }
                            }
                    )
            }
        }
    }

    private var gridPage: some View {
        VStack(spacing: 0) {
            header

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(hex: 0x9A9A9A))
                TextField("Поиск по альбомам", text: $query)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .glass(13)
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 4)

            ScrollView(showsIndicators: false) {
                if albums.isEmpty {
                    emptyState
                } else if app.promax {
                    LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                        ForEach(albums) { album in
                            albumCard(album)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(albums) { album in
                            albumListRow(album)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
            count: max(1, min(4, app.columns))
        )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            GlassIconButton(symbol: "arrow.left", size: 38, iconSize: 18) {
                app.page = 1
            }

            VStack(spacing: 2) {
                Text("Альбомы")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                Text("\(app.allAlbums.count) альбомов")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0xC9C9C9))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 3)

            Color.clear.frame(width: 38, height: 38)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private func albumCard(_ album: Album) -> some View {
        Button {
            open(album)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                CoverArt(data: album.artworkData, seed: album.title, radius: 13)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay(CoverSheen(radius: 13))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.32), Color.white.opacity(0.10)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: .black.opacity(0.42), radius: 10, y: 6)

                Text(album.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(albumSubtitle(album))
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: 0x8A8A8A))
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func albumListRow(_ album: Album) -> some View {
        Button {
            open(album)
        } label: {
            HStack(spacing: 12) {
                CoverArt(data: album.artworkData, seed: album.title, radius: 10)
                    .frame(width: 48, height: 48)
                    .overlay(CoverSheen(radius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(album.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(albumSubtitle(album))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: 0x8A8A8A))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("\(album.tracks.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color(hex: 0x8A8A8A))
            }
            .padding(.horizontal, 16)
            .frame(height: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func albumSubtitle(_ album: Album) -> String {
        var parts: [String] = []
        if !album.artist.isEmpty { parts.append(album.artist) }
        if let year = album.year { parts.append(String(year)) }
        if parts.isEmpty { parts.append("\(album.tracks.count) треков") }
        return parts.joined(separator: " · ")
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Color.white.opacity(0.35))
            Text(query.isEmpty ? "Альбомов пока нет" : "Ничего не найдено")
                .font(.system(size: 15, weight: .semibold))
            Text("Альбомы собираются из папок и тегов треков.")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0x8A8A8A))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }

    private func open(_ album: Album) {
        withAnimation(.easeOut(duration: 0.2)) {
            app.selectedAlbum = album
        }
    }
}

struct AlbumDetailView: View {
    let album: Album
    let onBack: () -> Void

    var body: some View {
        ZStack {
            AmbientBackdrop(data: album.artworkData, seed: album.title, intensity: 0.66)

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    GlassIconButton(symbol: "arrow.left", size: 38, iconSize: 18, action: onBack)
                    VStack(spacing: 1) {
                        Text("Альбом")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.pink)
                        Text(album.title)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    Color.clear.frame(width: 38, height: 38)
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)

                Spacer(minLength: 8)

                CoverArt(data: album.artworkData, seed: album.title, radius: 18)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay(CoverSheen(radius: 18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.36), Color.white.opacity(0.10)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
                    .padding(.horizontal, 20)

                Spacer(minLength: 14)

                VStack(spacing: 8) {
                    Text(album.title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .glass(16)

                    Text(meta)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5)
                        .glass(12)
                }
                .padding(.horizontal, 20)

                Spacer(minLength: 26)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var meta: String {
        var parts: [String] = []
        if !album.artist.isEmpty { parts.append(album.artist) }
        if let year = album.year { parts.append(String(year)) }
        parts.append(album.countText)
        return parts.joined(separator: " · ")
    }
}
