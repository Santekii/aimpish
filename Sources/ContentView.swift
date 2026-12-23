import SwiftUI

/// Global frame of the player's cover slot, reported by PlayerView. The pager
/// uses it to leave swipes that start on the artwork to the cover's own
/// next/previous and volume gestures.
struct CoverFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

/// Global frame of the player's seek bar. Horizontal drags there scrub the
/// track and must not be interpreted as page swipes.
struct ProgressFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

struct ContentView: View {
    @StateObject private var app = AppState()

    @State private var coverFrame: CGRect = .zero
    @State private var progressFrame: CGRect = .zero
    @State private var dragOffset: CGFloat = 0

    private let pageSpring = Animation.spring(response: 0.36, dampingFraction: 0.90)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        PlayerView()
                            .frame(width: width, height: geo.size.height)
                        MusicPageView()
                            .frame(width: width, height: geo.size.height)
                        Group {
                            // Page 2 is Albums in Apple Music mode; selecting an
                            // album swaps it to the album's track list.
                            if app.selectedAlbum != nil {
                                MusicPageView()
                            } else {
                                AlbumsPageView(store: app.albums)
                            }
                        }
                        .frame(width: width, height: geo.size.height)
                    }
                    .offset(x: -CGFloat(app.page) * width + dragOffset)
                    .animation(pageSpring, value: app.page)
                }
                .frame(width: width, height: geo.size.height, alignment: .leading)
                .contentShape(Rectangle())
                .simultaneousGesture(pageDrag(width: width))
            }
            // No .clipped(): it clipped full-bleed backdrops and bottom glass
            // panels to the safe area, leaving black bars at the screen edges.

            if app.drawerOpen {
                DrawerView()
                    .transition(.move(edge: .leading))
                    .zIndex(10)
            }

            // Hosts MPVolumeView so volume changes and hardware buttons are
            // reflected. Kept effectively invisible and non-interactive.
            SystemVolumeView()
                .frame(width: 40, height: 40)
                .opacity(0.012)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onPreferenceChange(CoverFramePreferenceKey.self) { rect in
            // Freeze the exclusion frames at their resting position while a
            // page drag shifts the pager horizontally.
            if dragOffset == 0 { coverFrame = rect }
        }
        .onPreferenceChange(ProgressFramePreferenceKey.self) { rect in
            if dragOffset == 0 { progressFrame = rect }
        }
        // Every plain button in the app uses instant touch-down feedback;
        // specific controls above override this with their own scale/opacity.
        .buttonStyle(ObeliskButtonStyle())
        .environmentObject(app)
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $app.showEQ) {
            EQView().environmentObject(app)
        }
        .fullScreenCover(isPresented: $app.showSettings) {
            SettingsView().environmentObject(app)
        }
        .fullScreenCover(isPresented: $app.showTags) {
            Group {
                if let track = app.tagTrack {
                    TagEditorView(track: track).environmentObject(app)
                } else {
                    Color.black.ignoresSafeArea()
                }
            }
        }
        .fullScreenCover(isPresented: $app.showLyrics) {
            LyricsView().environmentObject(app)
        }
        .sheet(isPresented: $app.showTempoPitch) {
            TempoPitchView()
                .environmentObject(app)
                .preferredColorScheme(.dark)
        }
    }

    // MARK: - Page swipes

    /// One drag gesture for the whole pager:
    /// - Player: swipe right starting in the left 10% opens the playlists
    ///   drawer; swipe left anywhere except the cover opens the tracks page.
    /// - Tracks: swipe right anywhere returns to the player; swipe left
    ///   anywhere opens Albums only in Apple Music mode.
    /// - Albums: swipe right goes back to the tracks page (or leaves an album).
    private func pageDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let horizontal = abs(dx) > abs(dy) * 1.15
                guard horizontal else {
                    if dragOffset != 0 { dragOffset = 0 }
                    return
                }
                let start = value.startLocation
                switch app.page {
                case 0:
                    // The cover and the seek bar own their own drags; never
                    // move the page from there. A right swipe never slides:
                    // only the left-edge zone opens the drawer on release.
                    if coverFrame.contains(start) || progressFrame.contains(start) || dx > 0 {
                        dragOffset = 0
                    } else {
                        dragOffset = dx
                    }
                case 1:
                    if dx > 0 {
                        dragOffset = dx
                    } else if app.albumsAvailable {
                        dragOffset = dx
                    } else {
                        // No third page for local playlists: rubber-band.
                        dragOffset = dx * 0.18
                    }
                case 2:
                    if dx > 0 {
                        dragOffset = dx
                    } else {
                        dragOffset = dx * 0.18
                    }
                default:
                    dragOffset = 0
                }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let start = value.startLocation
                let horizontal = abs(dx) > abs(dy) * 1.15 && abs(dx) > 50

                guard horizontal else {
                    settleBack()
                    return
                }

                switch app.page {
                case 0:
                    if dx > 0 {
                        // Drawer opening zone: left 10% of the screen width.
                        if start.x <= width * 0.10, !progressFrame.contains(start) {
                            withAnimation(pageSpring) {
                                dragOffset = 0
                                app.showPlayerMenu = false
                                app.drawerOpen = true
                            }
                        } else {
                            settleBack()
                        }
                    } else if coverFrame.contains(start) || progressFrame.contains(start) {
                        settleBack()
                    } else {
                        go(to: 1)
                    }
                case 1:
                    if dx > 0 {
                        app.showPlayerMenu = false
                        go(to: 0)
                    } else if app.albumsAvailable {
                        go(to: 2)
                    } else {
                        settleBack()
                    }
                case 2:
                    if dx > 0 {
                        if app.selectedAlbum != nil {
                            withAnimation(pageSpring) {
                                dragOffset = 0
                                app.selectedAlbum = nil
                            }
                        } else {
                            go(to: 1)
                        }
                    } else {
                        settleBack()
                    }
                default:
                    settleBack()
                }
            }
    }

    private func settleBack() {
        guard dragOffset != 0 else { return }
        withAnimation(pageSpring) { dragOffset = 0 }
    }

    private func go(to target: Int) {
        let clamped: Int
        if target == 2 {
            clamped = app.albumsAvailable ? 2 : 1
        } else {
            clamped = max(0, min(1, target))
        }
        guard app.page != clamped else {
            settleBack()
            return
        }
        withAnimation(pageSpring) {
            dragOffset = 0
            app.page = clamped
        }
    }
}
