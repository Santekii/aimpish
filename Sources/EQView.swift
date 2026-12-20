import SwiftUI

struct EQView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        EQScreen(app: app, player: app.player)
    }
}

/// Observes the audio engine directly: EQ gains, preamp and balance change
/// many times per second while dragging and must not invalidate other pages.
private struct EQScreen: View {
    @ObservedObject var app: AppState
    @ObservedObject var player: PlayerEngine
    @Environment(\.dismiss) private var dismiss

    @State private var showMenu = false
    @State private var showCreate = false
    @State private var showPicker = false
    @State private var showDelete = false
    @State private var presetName = ""
    @State private var currentPresetID: UUID?

    private var currentPreset: EQPreset? {
        guard let currentPresetID else { return nil }
        return app.presets.presets.first { $0.id == currentPresetID }
    }

    private var presetNameText: String {
        currentPreset?.name ?? "По умолчанию"
    }

    var body: some View {
        ZStack {
            AmbientBackdrop(data: app.current?.artworkData, seed: app.current?.title ?? "Эквалайзер")

            VStack(spacing: 0) {
                header
                preampSection

                EQCurveView(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glass(18)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                bottomSection
            }

            if showMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { showMenu = false }

                eqMenu
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 54)
                    .padding(.trailing, 12)
            }
        }
        .onAppear(perform: syncPreset)
        .alert("Создать пресет", isPresented: $showCreate) {
            TextField("Название", text: $presetName)
            Button("Создать") {
                let preset = app.presets.create(
                    name: presetName,
                    gains: player.eqGains,
                    preamp: player.preamp
                )
                currentPresetID = preset.id
                presetName = ""
            }
            Button("Отмена", role: .cancel) {
                presetName = ""
            }
        } message: {
            Text("Текущие настройки эквалайзера сохранятся как пресет.")
        }
        .alert("Удалить пресет «\(currentPreset?.name ?? "")»?", isPresented: $showDelete) {
            Button("Удалить", role: .destructive) {
                if let preset = currentPreset {
                    app.presets.delete(preset)
                }
                currentPresetID = nil
                player.resetEQ()
            }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(isPresented: $showPicker) {
            EQPresetPicker(currentPresetID: $currentPresetID)
                .environmentObject(app)
                .preferredColorScheme(.dark)
        }
    }

    private func syncPreset() {
        if let match = app.presets.presets.first(where: {
            $0.gains == player.eqGains && abs($0.preamp - player.preamp) < 0.01
        }) {
            currentPresetID = match.id
        } else {
            currentPresetID = nil
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            VStack(spacing: 1) {
                Text("Эквалайзер")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.pink)
                Text(presetNameText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            HStack {
                GlassIconButton(symbol: "arrow.left", size: 38, iconSize: 18) {
                    dismiss()
                }
                Spacer()
                GlassIconButton(symbol: "ellipsis", size: 38, iconSize: 18) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showMenu.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
    }

    private var eqMenu: some View {
        VStack(spacing: 0) {
            eqMenuRow(symbol: "plus", title: "Создать пресет", enabled: true) {
                showMenu = false
                showCreate = true
            }
            eqMenuRow(symbol: "trash", title: "Удалить пресет", enabled: currentPreset != nil) {
                showMenu = false
                showDelete = true
            }
            eqMenuRow(symbol: "list.bullet", title: "Выбрать пресет", enabled: true) {
                showMenu = false
                showPicker = true
            }
        }
        .padding(6)
        .frame(width: 212)
        .glass(18)
    }

    private func eqMenuRow(symbol: String, title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(enabled ? 0.94 : 0.35))
            .padding(.horizontal, 10)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Preamp

    private var preampSection: some View {
        VStack(spacing: 4) {
            Text(preampLabel)
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.white)

            HStack(spacing: 10) {
                Text("−15 dB")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.dim)
                    .frame(width: 44, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { Double(player.preamp) },
                        set: { player.setPreamp(Float($0)) }
                    ),
                    in: -15...15
                )
                .tint(Theme.pink)

                Text("+15 dB")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.dim)
                    .frame(width: 44, alignment: .trailing)
            }

            Text("Preamp")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(hex: 0xDCDCDC))
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    private var preampLabel: String {
        let value = player.preamp
        let sign = value > 0 ? "+" : ""
        return "\(sign)\(String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")) dB"
    }

    // MARK: - Bottom

    private var bottomSection: some View {
        VStack(spacing: 16) {
            Toggle(
                "",
                isOn: Binding(
                    get: { player.eqEnabled },
                    set: { player.setEQEnabled($0) }
                )
            )
            .labelsHidden()
            .tint(Theme.pink)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    Text("L")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0xD4D4D4))
                    Slider(
                        value: Binding(
                            get: { Double(player.balance) },
                            set: { player.setBalance(Float($0)) }
                        ),
                        in: -1...1
                    )
                    .tint(Theme.pink)
                    Text("R")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0xD4D4D4))
                }
                Text("Баланс")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(hex: 0xDCDCDC))
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }
}

// MARK: - Curve

struct EQCurveView: View {
    @ObservedObject var player: PlayerEngine

    private let labels = PlayerEngine.controlLabels
    private let leftInset: CGFloat = 50
    private let rightInset: CGFloat = 58

    var body: some View {
        GeometryReader { geo in
            let n = labels.count
            let height = max(geo.size.height, 1)
            let width = geo.size.width
            let plotWidth = max(width - leftInset - rightInset, 1)
            let centerX = leftInset + plotWidth / 2
            let gains = player.eqGains

            Canvas { context, size in
                let h = max(size.height, 1)
                let ys = (0..<n).map { (CGFloat($0) + 0.5) / CGFloat(n) * h }
                let xs = (0..<n).map { index -> CGFloat in
                    let value = index < gains.count ? CGFloat(gains[index]) / 15 : 0
                    return centerX + value * (plotWidth / 2)
                }

                var axis = Path()
                axis.move(to: CGPoint(x: centerX, y: 4))
                axis.addLine(to: CGPoint(x: centerX, y: h - 4))
                context.stroke(axis, with: .color(Color.white.opacity(0.42)), lineWidth: 1)

                var curve = Path()
                curve.move(to: CGPoint(x: xs[0], y: ys[0]))
                for index in 1..<n {
                    curve.addLine(to: CGPoint(x: xs[index], y: ys[index]))
                }
                context.stroke(
                    curve,
                    with: .color(Theme.pink),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )

                for index in 0..<n {
                    let freq = Text(labels[index])
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(Color(hex: 0xC9C9C9))
                    context.draw(freq, at: CGPoint(x: 26, y: ys[index]), anchor: .center)

                    let gain = index < gains.count ? gains[index] : 0
                    let gainText = Text(Self.gainLabel(gain))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(Color(hex: 0xC9C9C9))
                    context.draw(gainText, at: CGPoint(x: size.width - 28, y: ys[index]), anchor: .center)
                }

                var dots = context
                dots.addFilter(.shadow(color: Theme.pink.opacity(0.45), radius: 3))
                for index in 0..<n {
                    let rect = CGRect(x: xs[index] - 5, y: ys[index] - 5, width: 10, height: 10)
                    let circle = Path(ellipseIn: rect)
                    dots.fill(circle, with: .color(Theme.pink))
                    dots.stroke(circle, with: .color(Color.white.opacity(0.55)), lineWidth: 0.7)
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let index = min(n - 1, max(0, Int(value.location.y / height * CGFloat(n))))
                        let fraction = (value.location.x - centerX) / (plotWidth / 2)
                        let gain = Float(max(-1, min(1, fraction)) * 15)
                        player.setGain(gain, at: index)
                    }
            )
        }
    }

    private static func gainLabel(_ gain: Float) -> String {
        if abs(gain) < 0.05 { return "0.0" }
        return String(format: "%+.1f", gain).replacingOccurrences(of: ".", with: ",")
    }
}

// MARK: - Preset picker

struct EQPresetPicker: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Binding var currentPresetID: UUID?

    var body: some View {
        ZStack {
            AmbientBackdrop(data: app.current?.artworkData, seed: app.current?.title ?? "Пресеты")

            VStack(spacing: 0) {
                HStack {
                    Text("Выбрать пресет")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Готово") { dismiss() }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.pink)
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 10)

                ScrollView {
                    VStack(spacing: 8) {
                        presetRow(name: "По умолчанию", selected: currentPresetID == nil) {
                            currentPresetID = nil
                            app.player.resetEQ()
                            dismiss()
                        }

                        ForEach(app.presets.presets) { preset in
                            presetRow(name: preset.name, selected: currentPresetID == preset.id) {
                                currentPresetID = preset.id
                                app.player.applyPreset(gains: preset.gains, preamp: preset.preamp)
                                dismiss()
                            }
                        }

                        if app.presets.presets.isEmpty {
                            Text("Своих пресетов пока нет. Создайте их в меню ⋮ на экране эквалайзера.")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.dim)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 26)
                                .padding(.top, 24)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 30)
                }
            }
        }
    }

    private func presetRow(name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.pink : .white)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.pink)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .glass(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
