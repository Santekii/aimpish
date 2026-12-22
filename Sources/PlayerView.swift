import SwiftUI
import AVFoundation
import UIKit

func rateText(_ value: Float) -> String {
    var text = String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",")
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(",") { text.removeLast() }
    return "x" + text
}

func pitchText(_ value: Float) -> String {
    var text = String(format: "%+.1f", value).replacingOccurrences(of: ".", with: ",")
    if text.hasSuffix(",0") { text.removeLast(2) }
    return text + "st"
}

struct PlayerView: View {
    @EnvironmentObject private var app: AppState
    /// Live finger offset while dragging the cover, for a cheap transform-only
    /// reaction (tilt on horizontal, dip on vertical). Resets on release.
    @GestureState private var coverDrag: CGSize = .zero

    private var track: Track? { app.current }
    private var seed: String { track?.title ?? "Obelisk" }

    var body: some View {
        ZStack {
            CoverBackdrop(data: track?.artworkData, seed: seed)
                .contentShape(Rectangle())
                .gesture(pageSwipe)

            VStack(spacing: 0) {
                topBar
                cover
                pills
                Spacer(minLength: 8)
                bottomPanel
            }

            if app.showPlayerMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { app.showPlayerMenu = false }
                playerMenu
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 58)
                    .padding(.trailing, 12)
            }
        }
        // A swipe starting at the very left edge anywhere on the player opens
        // the playlists drawer (even over panels). It never triggers on the
        // cover's horizontal next/previous drags.
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .global)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard dx > 48,
                          abs(dx) > abs(dy) * 1.3,
                          value.startLocation.x < 24 else { return }
                    openDrawer()
                }
        )
    }

    /// Swipe left on the empty backdrop opens the tracks list. Swiping right
    /// on the left edge (and the hamburger button) opens the drawer; the cover
    /// keeps its own next/previous and volume gestures.
    private var pageSwipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard dx < -48, abs(dx) > abs(dy) else { return }
                app.setPage(1)
            }
    }

    private func openDrawer() {
        app.showPlayerMenu = false
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            app.drawerOpen = true
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 10) {
                GlassIconButton(symbol: "line.3.horizontal", size: 42, iconSize: 18) {
                    openDrawer()
                }

                LyricsStripView()

                GlassIconButton(symbol: "ellipsis", size: 42, iconSize: 18) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        app.showPlayerMenu.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    private var playerMenu: some View {
        VStack(spacing: 0) {
            menuRow(symbol: "pencil", title: "Редактировать") {
                guard let track = app.current else { return }
                app.openTags(for: track)
            }
            menuRow(symbol: "magnifyingglass", title: "Найти текст") {
                guard let track = app.current else { return }
                app.openLyricsSearch(for: track)
            }
        }
        .padding(6)
        .frame(width: 190)
        .glass(18)
    }

    private func menuRow(symbol: String, title: String, action: @escaping () -> Void) -> some View {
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
        .buttonStyle(ObeliskButtonStyle(scale: 0.98, opacity: 0.62))
    }

    // MARK: - Cover

    /// Fixed slot: always 40% of the screen height, so the layout never moves.
    /// The artwork itself is aspect-fit inside it — never cropped, never
    /// stretched; a wide cover simply becomes shorter inside the same slot.
    private var cover: some View {
        FittedCover(data: track?.artworkData, seed: seed, radius: 26)
            .overlay {
                if track == nil {
                    Image(systemName: "music.note")
                        .font(.system(size: 56, weight: .thin))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: max(180, UIScreen.main.bounds.height * 0.40))
            .offset(
                x: max(-26, min(26, coverDrag.width * 0.16)),
                y: max(-18, min(18, coverDrag.height * 0.10))
            )
            .rotationEffect(.degrees(Double(max(-7, min(7, coverDrag.width / 26)))))
            .scaleEffect(1 - min(max(abs(coverDrag.width), abs(coverDrag.height)) / 1400, 0.05))
            .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.72), value: coverDrag)
            // Gesture hit area is the artwork itself (plus its shadow), before
            // the side margins: swipes starting at the very left edge fall
            // through to the backdrop's page swipe and open the drawer.
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 14)
                    .updating($coverDrag) { value, state, _ in
                        state = value.translation
                    }
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > abs(dy) {
                            if dx < -40 { app.next() }
                            else if dx > 40 { app.previous() }
                        } else {
                            // Vertical swipe on the cover = real device volume.
                            let current = SystemVolumeController.shared.value
                            let next = min(max(current - Float(dy / 260), 0), 1)
                            SystemVolumeController.shared.set(next)
                        }
                    }
            )
            .padding(.horizontal, 26)
            .padding(.top, 2)
    }

    private var pills: some View {
        VStack(spacing: 6) {
            Text(track?.title ?? "Ничего не играет")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 15)
                .padding(.vertical, 7)
                .glass(14)

            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .glass(14)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private var subtitle: String {
        guard let track else { return "—" }
        if !track.artist.isEmpty { return track.artist }
        if !track.album.isEmpty { return track.album }
        return "—"
    }

    // MARK: - Bottom panel

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            transportRow

            PlayerProgressView()

            HStack {
                Button("EQ") {
                    app.showTempoPitch = false
                    app.showEQ = true
                }
                Spacer()
                Button {
                    app.showTempoPitch = true
                } label: {
                    TempoPitchLabel(player: app.player)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.92))
            .buttonStyle(ObeliskButtonStyle())
            .padding(.horizontal, 4)
            .padding(.top, 8)
        }
        .padding(.top, 14)
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
        .background {
            GlassPanelBackground(radius: 26)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var transportRow: some View {
        HStack {
            Button {
                app.player.repeatMode = app.player.repeatMode.next
            } label: {
                Image(systemName: app.player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white.opacity(app.player.repeatMode == .off ? 0.55 : 0.95))
            }

            Button { app.previous() } label: {
                Image(systemName: "backward.end")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 44, height: 44)
            }

            Button { app.togglePlayPause() } label: {
                Image(systemName: app.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .medium))
                    .frame(width: 62, height: 56)
            }

            Button { app.next() } label: {
                Image(systemName: "forward.end")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 44, height: 44)
            }

            Button {
                app.player.shuffle.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white.opacity(app.player.shuffle ? 0.95 : 0.55))
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(ObeliskButtonStyle(scale: 0.88, opacity: 0.7))
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Waveform seek bar

struct WaveformView: View {
    var progress: Double
    var onSeek: (Double) -> Void

    /// Static bar heights: computed once instead of 64 `sin/cos` calls per tick frame.
    private static let heights: [CGFloat] = (0..<64).map { index in
        let x = Double(index)
        let a = abs(sin(x * 0.63 + 0.4))
        let b = abs(cos(x * 0.27 + 0.8))
        let c = abs(sin(x * 1.31 + 1.7))
        return CGFloat(0.24 + 0.56 * (a * 0.5 + b * 0.3 + c * 0.2))
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let heights = Self.heights
                let count = heights.count
                let spacing: CGFloat = 2
                let width = max(1, (size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
                let radius = width / 2

                var played = Path()
                var rest = Path()
                for index in 0..<count {
                    let height = max(3, size.height * heights[index])
                    let rect = CGRect(
                        x: CGFloat(index) * (width + spacing),
                        y: (size.height - height) / 2,
                        width: width,
                        height: height
                    )
                    let bar = Path(roundedRect: rect, cornerRadius: radius)
                    if Double(index) / Double(count) <= progress {
                        played.addPath(bar)
                    } else {
                        rest.addPath(bar)
                    }
                }
                context.fill(rest, with: .color(Color.white.opacity(0.42)))
                context.fill(played, with: .color(Color.white))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = min(1, max(0, value.location.x / max(geo.size.width, 1)))
                        onSeek(fraction)
                    }
            )
        }
        .frame(height: 46)
    }
}

/// Observes the audio engine directly so pitch/rate changes refresh only this
/// label and never invalidate the whole page tree.
struct TempoPitchLabel: View {
    @ObservedObject var player: PlayerEngine

    var body: some View {
        Text("\(rateText(player.rate)) / \(pitchText(player.pitchSemitones))")
    }
}

extension View {
    func playerShadow() -> some View {
        shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }
}
