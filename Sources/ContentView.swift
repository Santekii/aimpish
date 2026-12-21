import SwiftUI

struct ContentView: View {
    @StateObject private var app = AppState()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // One page at a time. The old native TabView pager installed a
            // UIScrollView that delayed button taps by half a second and
            // turned stray horizontal drags into accidental page swipes;
            // navigation now happens only through explicit buttons.
            Group {
                if app.page == 0 {
                    PlayerView()
                        .transition(pageTransition(edge: .leading))
                } else if app.page == 2, app.isApplePlaylist {
                    AlbumsPageView()
                        .transition(pageTransition(edge: .trailing))
                } else {
                    MusicPageView()
                        .transition(pageTransition(edge: .trailing))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            if app.drawerOpen {
                DrawerView()
                    .zIndex(10)
            }

            // Hosts MPVolumeView so the volume swipe really drives the
            // device volume. Invisible, off-screen and non-interactive.
            SystemVolumeView()
                .frame(width: 40, height: 40)
                .opacity(0.01)
                .offset(x: -400, y: -400)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.keyboard, edges: .bottom)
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

    private func pageTransition(edge: Edge) -> AnyTransition {
        .asymmetric(
            insertion: .move(edge: edge).combined(with: .opacity),
            removal: .move(edge: edge).combined(with: .opacity)
        )
    }
}
