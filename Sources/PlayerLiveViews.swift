import SwiftUI

/// Observes only the playback clock so the 4 Hz tick re-renders this strip
/// instead of the whole player / page tree.
struct LyricsStripView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        LyricsStripBody(clock: app.clock)
    }
}

private struct LyricsStripBody: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var clock: PlaybackClock
    @AppStorage("lyricsScript") private var scriptRaw = LyricsScript.original.rawValue

    private var script: LyricsScript {
        LyricsScript(rawValue: scriptRaw) ?? .original
    }

    private func shown(_ text: String, index: Int, placeholder: String) -> String {
        guard !text.isEmpty else { return placeholder }
        return app.displayText(text, at: index, script: script)
    }

    var body: some View {
        let info = app.stripLines()
        let lines = (top: info.top, current: info.current, bottom: info.bottom, hasCurrent: info.hasCurrent)
        let base = info.index

        // No lyrics (or nothing playing): keep the layout slot so the top bar
        // stays balanced, but no glass blob at all.
        if lines.hasCurrent, let track = app.current {
            Button {
                app.openLyrics(for: track)
            } label: {
                VStack(spacing: 0) {
                    Text(shown(lines.top, index: base - 1, placeholder: " "))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(height: 18)
                    Text(shown(lines.current, index: base, placeholder: "♪"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(height: 20)
                    Text(shown(lines.bottom, index: base + 1, placeholder: " "))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(height: 18)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.26),
                            .init(color: .black, location: 0.74),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .glass(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(ObeliskButtonStyle(scale: 0.97, opacity: 0.8))
            .task(id: scriptRaw) {
                if script == .romaji { app.loadRomajiIfNeeded() }
            }
        } else {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .allowsHitTesting(false)
        }
    }
}

/// Play/pause button that observes Apple Music directly. While the Apple
/// Music library is still loading and there is nothing loaded to play yet, a
/// spinner replaces the Play icon, so the button never looks dead/frozen.
struct TransportPlayButton: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var apple: AppleMusicService
    var iconSize: CGFloat = 32
    var width: CGFloat = 62
    var height: CGFloat = 56

    /// The Apple Music source shows a spinner while the library is loading,
    /// while a tapped track is being handed to the system player, and until
    /// the first track appears. Local playback stays usable immediately.
    private var loading: Bool {
        guard app.source == .appleMusic else { return false }
        return apple.starting || (apple.loading && apple.nowPlaying == nil)
    }

    var body: some View {
        Button {
            guard !loading else { return }
            app.togglePlayPause()
        } label: {
            ZStack {
                if loading {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(min(1.2, max(0.8, iconSize / 24)))
                } else {
                    Image(systemName: app.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: iconSize, weight: .medium))
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(ObeliskButtonStyle(scale: 0.88, opacity: 0.7))
        .disabled(loading)
        .accessibilityLabel(loading ? "Загрузка Apple Music" : (app.isPlaying ? "Пауза" : "Воспроизвести"))
    }
}

/// Time labels + waveform live in their own clock-observing view.
struct PlayerProgressView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        PlayerProgressBody(clock: app.clock)
    }
}

private struct PlayerProgressBody: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var clock: PlaybackClock

    private var duration: TimeInterval { app.duration }

    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, clock.position / duration))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(clock.position.clock)
                Spacer()
                Text("−" + max(0, duration - clock.position).clock)
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 4)
            .padding(.top, 6)

            WaveformView(progress: progress) { fraction in
                app.seek(to: fraction * max(duration, 0.01))
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ProgressFramePreferenceKey.self,
                        value: proxy.frame(in: .global)
                    )
                }
            }
        }
    }
}
