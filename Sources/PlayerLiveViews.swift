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

    var body: some View {
        let lines = app.stripLines()
        let track = app.current

        Button {
            if let track {
                app.openLyrics(for: track)
            }
        } label: {
            VStack(spacing: 0) {
                if lines.hasCurrent {
                    Text(lines.top.isEmpty ? " " : lines.top)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(height: 18)
                    Text(lines.current)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(height: 20)
                    Text(lines.bottom.isEmpty ? " " : lines.bottom)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(height: 18)
                } else {
                    Text(track == nil ? "Aimpish" : "Текст не найден")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(height: 20)
                    if track != nil {
                        Text("нажмите, чтобы найти")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.62))
                            .frame(height: 18)
                    }
                }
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
        .buttonStyle(.plain)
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
        }
    }
}
