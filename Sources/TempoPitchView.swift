import SwiftUI

struct TempoPitchView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var pitch: Float = 0
    @State private var rate: Float = 1
    @State private var initialPitch: Float = 0
    @State private var initialRate: Float = 1
    @State private var loaded = false

    private var available: Bool {
        app.source == .local
    }

    var body: some View {
        ZStack {
            AmbientBackdrop(data: app.current?.artworkData, seed: app.current?.title ?? "Темп")

            VStack(spacing: 14) {
                Text("Темп и тональность")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.top, 8)

                if !available {
                    Text("Треки Apple Music играют через системный плеер — темп и тональность к ним неприменимы (DRM).")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0x9A9A9A))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 26)
                }

                VStack(spacing: 12) {
                    sliderBlock(
                        title: "Тональность: \(pitchText(pitch))",
                        value: Binding(
                            get: { Double(pitch) },
                            set: { newValue in
                                pitch = Float(newValue)
                                if available { app.player.setPitch(pitch) }
                            }
                        ),
                        range: -15...15,
                        step: 0.1,
                        leading: "−15st",
                        trailing: "+15st",
                        minus: { changePitch(-0.7) },
                        plus: { changePitch(0.7) }
                    )

                    sliderBlock(
                        title: "Скорость: \(rateText(rate))",
                        value: Binding(
                            get: { Double(rate) },
                            set: { newValue in
                                rate = Float(newValue)
                                if available { app.player.setRate(rate) }
                            }
                        ),
                        range: 0.5...2.0,
                        step: 0.01,
                        leading: "x0,5",
                        trailing: "x2",
                        minus: { changeRate(-0.5) },
                        plus: { changeRate(0.5) }
                    )
                }
                .opacity(available ? 1 : 0.35)
                .disabled(!available)

                HStack(spacing: 10) {
                    actionButton("СБРОС") {
                        pitch = 0
                        rate = 1
                        if available {
                            app.player.setPitch(0)
                            app.player.setRate(1)
                        }
                    }
                    actionButton("ОТМЕНА") {
                        if available {
                            app.player.setPitch(initialPitch)
                            app.player.setRate(initialRate)
                        }
                        dismiss()
                    }
                    actionButton("OK", prominent: true) {
                        dismiss()
                    }
                }
                .padding(.top, 2)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
        .presentationDetents([.height(470)])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            initialPitch = app.player.pitchSemitones
            initialRate = app.player.rate
            pitch = min(max(initialPitch, -15), 15)
            rate = min(max(initialRate, 0.5), 2.0)
        }
    }

    private func changePitch(_ delta: Float) {
        let next = min(max(pitch + delta, -15), 15)
        pitch = (next * 100).rounded() / 100
        if available { app.player.setPitch(pitch) }
    }

    private func changeRate(_ delta: Float) {
        let next = min(max(rate + delta, 0.5), 2.0)
        rate = (next * 100).rounded() / 100
        if available { app.player.setRate(rate) }
    }

    private func sliderBlock(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        leading: String,
        trailing: String,
        minus: @escaping () -> Void,
        plus: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)

            HStack(spacing: 8) {
                stepButton("minus", action: minus)
                Slider(value: value, in: range, step: step)
                    .tint(Theme.pink)
                stepButton("plus", action: plus)
            }

            HStack {
                Text(leading)
                Spacer()
                Text(trailing)
            }
            .font(.system(size: 10))
            .foregroundStyle(Theme.dim)
            .padding(.horizontal, 50)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .glass(16)
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .glassCircle()
                .contentShape(Circle())
        }
        .buttonStyle(ObeliskButtonStyle(scale: 0.9, opacity: 0.7))
    }

    private func actionButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: prominent ? .semibold : .medium))
                .foregroundStyle(prominent ? Theme.pink : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .glass(14, tint: prominent ? Theme.pink.opacity(0.16) : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(ObeliskButtonStyle(scale: 0.97, opacity: 0.7))
    }
}
