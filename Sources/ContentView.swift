import SwiftUI

struct ContentView: View {
    @StateObject private var app = AppState()

    /// Programmatic page switches (drawer, back arrows, mini player) slide
    /// through the same native pager the user swipes.
    private var pageSelection: Binding<Int> {
        Binding(
            get: { app.page },
            set: { value in
                guard value != app.page else { return }
                withAnimation(.easeInOut(duration: 0.26)) {
                    app.page = value
                }
            }
        )
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // Native paging: UIKit-backed, interactive and far cheaper
                // than animating an HStack offset with three glass pages.
                TabView(selection: pageSelection) {
                    PlayerView()
                        .tag(0)
                    MusicPageView()
                        .tag(1)
                    if app.promax {
                        AlbumsPageView()
                            .tag(2)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(width: geo.size.width, height: geo.size.height)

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
