import SwiftUI

struct ContentView: View {
    @StateObject private var app = AppState()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                HStack(spacing: 0) {
                    PlayerView()
                        .frame(width: geo.size.width, height: geo.size.height)
                    MusicPageView()
                        .frame(width: geo.size.width, height: geo.size.height)
                    if app.promax {
                        AlbumsPageView()
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .offset(x: -CGFloat(app.page) * geo.size.width)
                .animation(.spring(response: 0.36, dampingFraction: 0.86), value: app.page)

                if app.drawerOpen {
                    DrawerView()
                        .zIndex(10)
                }
            }
        }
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
}
