import SwiftUI

struct DrawerView: View {
    @EnvironmentObject private var app: AppState

    private enum ConfirmAction: Identifiable {
        case clearDefault
        case delete(Playlist)

        var id: String {
            switch self {
            case .clearDefault: return "clear-default"
            case .delete(let playlist): return "delete-\(playlist.id.uuidString)"
            }
        }
    }

    @State private var confirmAction: ConfirmAction?
    @State private var renameTarget: Playlist?
    @State private var renameText = ""
    @State private var showRename = false

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }

            VStack(spacing: 0) {
                topBar

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        appleRow
                        defaultRow
                        ForEach(app.library.playlists.filter { !$0.isDefault }) { playlist in
                            customRow(playlist)
                        }
                    }
                }
                .alert("Переименовать плейлист", isPresented: $showRename) {
                    TextField("Название", text: $renameText)
                    Button("Сохранить") {
                        if let playlist = renameTarget {
                            app.library.renamePlaylist(playlist.id, to: renameText)
                        }
                        renameTarget = nil
                        renameText = ""
                    }
                    Button("Отмена", role: .cancel) {
                        renameTarget = nil
                        renameText = ""
                    }
                }
            }
            .frame(width: 296)
            .frame(maxHeight: .infinity, alignment: .top)
            .background {
                DrawerBackground()
                    .ignoresSafeArea()
            }
            .shadow(color: .black.opacity(0.45), radius: 24, x: 10)
            .transition(.move(edge: .leading))
            // Swipe left closes the drawer; it never closes on its own.
            .simultaneousGesture(
                DragGesture(minimumDistance: 22)
                    .onEnded { value in
                        if value.translation.width < -46 { close() }
                    }
            )
            .alert(item: $confirmAction) { action in
                switch action {
                case .clearDefault:
                    return Alert(
                        title: Text("Удалить все треки из Default?"),
                        message: Text("Файлы будут удалены с устройства."),
                        primaryButton: .destructive(Text("Удалить")) {
                            app.library.clear(Library.defaultPlaylistID)
                        },
                        secondaryButton: .cancel(Text("Отмена"))
                    )
                case .delete(let playlist):
                    return Alert(
                        title: Text("Удалить плейлист «\(playlist.name)»?"),
                        message: Text("Файлы плейлиста также будут удалены."),
                        primaryButton: .destructive(Text("Удалить")) {
                            if app.selection == .local(playlist.id) {
                                app.selection = .local(Library.defaultPlaylistID)
                            }
                            app.library.deletePlaylist(playlist)
                        },
                        secondaryButton: .cancel(Text("Отмена"))
                    )
                }
            }
        }
    }

    private var topBar: some View {
        ZStack {
            Button {
                app.library.createPlaylist()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                    .frame(width: 40, height: 40)
                    .glassCircle()
            }
            .buttonStyle(ObeliskButtonStyle())

            HStack {
                Spacer()
                GlassIconButton(symbol: "gearshape", size: 38, iconSize: 17) {
                    // Close the drawer first and present settings on the next
                    // runloop turn: presenting while the drawer transition
                    // is in flight swallowed the first taps.
                    app.drawerOpen = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        app.showSettings = true
                    }
                }
            }
            .padding(.trailing, 14)
        }
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    private var appleRow: some View {
        drawerRow(
            icon: "music.note.list",
            name: "Apple Music",
            deletable: false,
            active: app.selection == .apple,
            onSelect: { choose(.apple) },
            onDelete: nil
        )
    }

    private var defaultRow: some View {
        drawerRow(
            icon: "list.bullet",
            name: "Default",
            deletable: true,
            active: app.selection == .local(Library.defaultPlaylistID),
            onSelect: { choose(.local(Library.defaultPlaylistID)) },
            onDelete: { confirmAction = .clearDefault },
            onRename: {
                guard let playlist = app.library.playlist(Library.defaultPlaylistID) else { return }
                renameTarget = playlist
                renameText = playlist.name
                showRename = true
            }
        )
    }

    private func customRow(_ playlist: Playlist) -> some View {
        drawerRow(
            icon: "list.bullet",
            name: playlist.name,
            deletable: true,
            active: app.selection == .local(playlist.id),
            onSelect: { choose(.local(playlist.id)) },
            onDelete: { confirmAction = .delete(playlist) },
            onRename: {
                renameTarget = playlist
                renameText = playlist.name
                showRename = true
            }
        )
    }

    private func drawerRow(
        icon: String,
        name: String,
        deletable: Bool,
        active: Bool,
        onSelect: @escaping () -> Void,
        onDelete: (() -> Void)?,
        onRename: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 0) {
            // Selection is its own Button so the nested delete control never
            // competes with a row-wide tap gesture (which sometimes swallowed
            // the first tap or fired both actions).
            Button(action: onSelect) {
                HStack(spacing: 14) {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(active ? Theme.pink : Color.white.opacity(0.85))
                        .frame(width: 24)

                    Text(name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(active ? Theme.pink : Color.white)
                        .lineLimit(1)

                    Spacer(minLength: 4)
                }
                .padding(.leading, 18)
                .frame(height: 62)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(ObeliskButtonStyle(scale: 0.99, opacity: 0.7))
            .contextMenu {
                if let onRename {
                    Button {
                        onRename()
                    } label: {
                        Label("Переименовать", systemImage: "pencil")
                    }
                }
                if let onDelete {
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }

            if deletable, let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .frame(width: 44, height: 62)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ObeliskButtonStyle(scale: 0.85, opacity: 0.6))
                .padding(.trailing, 6)
            } else {
                Spacer().frame(width: 12)
            }
        }
        .background {
            if active {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Theme.pink.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.10), .clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Theme.pink.opacity(0.26), lineWidth: 1)
                    )
                    .padding(.horizontal, 8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func choose(_ selection: PlaylistSelection) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            app.openPlaylist(selection)
        }
    }

    private func close() {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
            app.drawerOpen = false
        }
    }
}

struct DrawerBackground: View {
    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(
                    nativeGlass(tint: Color(hex: 0x1A151A).opacity(0.55)),
                    in: RightRoundedRectangle(radius: 26)
                )
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    private var fallback: some View {
        RightRoundedRectangle(radius: 26)
            .fill(
                LinearGradient(
                    colors: [Color(hex: 0x1A151A).opacity(0.92), Color(hex: 0x0E0C0E).opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                RightRoundedRectangle(radius: 26)
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
            )
    }
}
