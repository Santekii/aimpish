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
            // No .clipped(): it clipped full-bleed backdrops and bottom glass
            // panels to the safe area, leaving black bars at the screen edges.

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

    /// Lightweight directional transition: a short slide + fade instead of a
    /// full-screen `.move(edge:)` that dragged the heavy backdrop across the
    /// whole display and stuttered. Short travel + spring reads smoother.
    private func pageTransition(edge: Edge) -> AnyTransition {
        let dx: CGFloat = edge == .leading ? -34 : 34
        return .asymmetric(
            insertion: .offset(x: dx).combined(with: .opacity),
            removal: .offset(x: -dx * 0.7).combined(with: .opacity)
        )
    }
}
