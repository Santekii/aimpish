import SwiftUI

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
    @State private var volumeHUD: Float?
    @State private var hudToken = 0

    private var track: Track? { app.current }
    private var seed: String { track?.title ?? "Aimpish" }

    var body: some View {
        ZStack {
            CoverBackdrop(data: track?.artworkData, seed: seed)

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

            if let volumeHUD {
                volumeOverlay(volumeHUD)
            }
        }
        .clipped()
        .overlay(alignment: .trailing) {
            Color.clear
                .frame(width: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 10)
                        .onEnded { value in
                            if value.translation.width < -30 {
                                app.showPlayerMenu = false
                                app.page = 1
                            }
                        }
                )
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 10) {
                GlassIconButton(symbol: "line.3.horizontal", size: 42, iconSize: 18) {
                    app.showPlayerMenu = false
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        app.drawerOpen = true
                    }
                }

                lyricsStrip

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

    private var lyricsStrip: some View {
        let lines = app.stripLines()
        return Button {
            if let track = app.current {
                app.openLyrics(for: track)
            }
        } label: {
            VStack(spacing: 0) {
                if lines.hasCurrent {
                    Text(lines.top.isEmpty ? " " : lines.top)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(height: 22)
                    Text(lines.current)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(height: 22)
                    Text(lines.bottom.isEmpty ? " " : lines.bottom)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(height: 22)
                } else {
                    Text(track == nil ? "Aimpish" : "Текст не найден")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(height: 22)
                    if track != nil {
                        Text("нажмите, чтобы найти")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.62))
                            .frame(height: 22)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 70)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.30),
                        .init(color: .black, location: 0.70),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var playerMenu: some View {
        VStack(spacing: 0) {
            menuRow(symbol: "pencil", title: "Редактировать") {
                guard let track = app.current else { return }
                app.openTags(for: track)
            }
            menuRow(symbol: "text.alignleft", title: "Текст") {
                guard let track = app.current else { return }
                app.openLyrics(for: track)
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
        .buttonStyle(.plain)
    }

    // MARK: - Cover

    private var cover: some View {
        CoverArt(data: track?.artworkData, seed: seed, radius: 26)
            .overlay {
                if track == nil {
                    Image(systemName: "music.note")
                        .font(.system(size: 56, weight: .thin))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: app.promax ? CGFloat.infinity : 168)
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(.white.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 22, y: 14)
            .padding(.horizontal, 26)
            .padding(.top, 2)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > abs(dy) {
                            if dx < -40 { app.next() }
                            else if dx > 40 { app.previous() }
                        } else if track != nil {
                            let next = app.player.volume - Float(dy / 260)
                            app.player.setVolume(next)
                            showVolume(next)
                        }
                    }
            )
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

            HStack {
                Text(app.position.clock)
                Spacer()
                Text("−" + max(0, app.duration - app.position).clock)
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 4)
            .padding(.top, 6)

            WaveformView(progress: progress) { fraction in
                app.seek(to: fraction * max(app.duration, 0.01))
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)

            HStack {
                Button("EQ") {
                    app.showTempoPitch = false
                    app.showEQ = true
                }
                Spacer()
                Button("\(rateText(app.player.rate)) / \(pitchText(app.player.pitchSemitones))") {
                    app.showTempoPitch = true
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.92))
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .padding(.top, 8)
        }
        .padding(.top, 14)
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
        .background {
            TopGlassBackground(radius: 26, tint: Color(hex: 0xE08FB4).opacity(0.30))
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var progress: Double {
        guard app.duration > 0 else { return 0 }
        return min(1, max(0, app.position / app.duration))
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
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Volume HUD

    private func showVolume(_ value: Float) {
        hudToken += 1
        let token = hudToken
        volumeHUD = value
        Task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            if hudToken == token {
                withAnimation(.easeOut(duration: 0.25)) { volumeHUD = nil }
            }
        }
    }

    private func volumeOverlay(_ value: Float) -> some View {
        VStack(spacing: 10) {
            Image(systemName: value <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 18))
                .foregroundStyle(.white)
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(.white)
                    .frame(height: max(4, 76 * CGFloat(max(0, min(1, value)))))
            }
            .frame(width: 6, height: 76)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .glass(20)
        .transition(.opacity)
    }
}

// MARK: - Top-rounded glass panel background (native on iOS 26+)

struct TopGlassBackground: View {
    var radius: CGFloat = 26
    var tint: Color? = nil

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(
                    nativeGlass(tint: tint),
                    in: TopRoundedRectangle(radius: radius)
                )
        } else {
            TopRoundedRectangle(radius: radius)
                .fill(.ultraThinMaterial)
                .overlay(
                    TopRoundedRectangle(radius: radius)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.26),
                                    Color.white.opacity(0.06),
                                    Theme.pinkDeep.opacity(0.20)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                )
                .overlay(
                    TopRoundedRectangle(radius: radius)
                        .fill(tint ?? .clear)
                )
                .overlay(
                    TopRoundedRectangle(radius: radius)
                        .stroke(Color.white.opacity(0.30), lineWidth: 1)
                )
        }
    }
}

// MARK: - Waveform seek bar

struct WaveformView: View {
    var progress: Double
    var onSeek: (Double) -> Void

    private let bars = 64

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<bars, id: \.self) { index in
                    Capsule()
                        .fill(Double(index) / Double(bars) <= progress
                              ? Color.white
                              : Color.white.opacity(0.42))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, geo.size.height * height(for: index)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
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

    private func height(for index: Int) -> CGFloat {
        let x = Double(index)
        let a = abs(sin(x * 0.63 + 0.4))
        let b = abs(cos(x * 0.27 + 0.8))
        let c = abs(sin(x * 1.31 + 1.7))
        return CGFloat(0.24 + 0.56 * (a * 0.5 + b * 0.3 + c * 0.2))
    }
}

extension View {
    func playerShadow() -> some View {
        shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }
}
