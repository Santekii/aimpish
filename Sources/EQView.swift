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

                // All 31 bands are stacked vertically and the page scrolls
                // down through them, AIMP-style.
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 12) {
                        preampSection

                        EQBandBank(player: player)
                            .glass(18)
                            .padding(.horizontal, 8)
                            .padding(.top, 2)

                        bottomSection
                    }
                    .padding(.bottom, 30)
                }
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
        .buttonStyle(ObeliskButtonStyle(scale: 0.98, opacity: 0.62))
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
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text("Эквалайзер")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Toggle(
                    "",
                    isOn: Binding(
                        get: { player.eqEnabled },
                        set: { player.setEQEnabled($0) }
                    )
                )
                .labelsHidden()
                .tint(Theme.pink)
            }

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

// MARK: - 31-band bank

/// AIMP-style vertical equalizer: every band is a row with the frequency on
/// the left, a horizontal gain slider in the middle and the current dB value
/// on the right. All 31 rows live inside the page's vertical ScrollView, so
/// the list scrolls down to reach the upper bands.
struct EQBandBank: View {
    @ObservedObject var player: PlayerEngine
    @State private var activeBand: Int?

    private let labels = PlayerEngine.controlLabels

    private var readout: String {
        if let index = activeBand, labels.indices.contains(index) {
            let gain = index < player.eqGains.count ? player.eqGains[index] : 0
            return "\(labels[index]) Гц · \(Self.gainText(gain)) дБ"
        }
        return "31 полоса · 1/3 октавы"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(readout)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(activeBand == nil ? Color(hex: 0xA8A8A8) : Theme.pink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Text("±15 дБ")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(Color(hex: 0x8F8F8F))
                Button("Сброс") {
                    activeBand = nil
                    player.resetEQ()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.pink)
                .contentShape(Rectangle())
                .buttonStyle(ObeliskButtonStyle(scale: 0.92, opacity: 0.6))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: 1)

            VStack(spacing: 0) {
                ForEach(0..<labels.count, id: \.self) { index in
                    EQBandRow(
                        player: player,
                        index: index,
                        label: labels[index],
                        activeBand: $activeBand
                    )
                }
            }
            .padding(.vertical, 4)
        }
    }

    static func gainText(_ gain: Float) -> String {
        if abs(gain) < 0.05 { return "0" }
        return String(format: "%+.1f", gain).replacingOccurrences(of: ".", with: ",")
    }
}

private struct EQBandRow: View {
    @ObservedObject var player: PlayerEngine
    let index: Int
    let label: String
    @Binding var activeBand: Int?

    @State private var dragging = false

    private var gain: Float {
        index < player.eqGains.count ? player.eqGains[index] : 0
    }

    private var isActive: Bool { activeBand == index }

    var body: some View {
        let value = min(max(gain, -15), 15)
        let norm = CGFloat((value + 15) / 30)
        let active = abs(value) >= 0.05

        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(isActive ? Theme.pink : (active ? Color(hex: 0xE2E2E2) : Color(hex: 0xB4B4B4)))
                .frame(width: 44, alignment: .trailing)

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let height = max(geo.size.height, 1)
                let inset: CGFloat = 12
                let usable = max(width - inset * 2, 1)
                let centerX = inset + usable / 2
                let knobX = inset + usable * norm
                let knobSize: CGFloat = 18

                ZStack(alignment: .leading) {
                    // Unfilled rail
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: usable, height: 5)
                        .offset(x: inset, y: (height - 5) / 2)

                    // 0 dB centre mark
                    Rectangle()
                        .fill(Color.white.opacity(0.20))
                        .frame(width: 1, height: 18)
                        .offset(x: centerX - 0.5, y: (height - 18) / 2)

                    // Filled part from 0 dB to the knob
                    Capsule()
                        .fill(Theme.pink.opacity(isActive ? 1 : 0.78))
                        .frame(width: max(1, abs(knobX - centerX)), height: 5)
                        .offset(x: min(knobX, centerX), y: (height - 5) / 2)

                    // Knob
                    Circle()
                        .fill(Color.white)
                        .frame(width: knobSize, height: knobSize)
                        .overlay(
                            Circle().strokeBorder(
                                Theme.pink.opacity(isActive ? 1 : 0.9),
                                lineWidth: isActive ? 3 : 2
                            )
                        )
                        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                        .scaleEffect(dragging ? 1.18 : 1)
                        .animation(.easeOut(duration: 0.12), value: dragging)
                        .offset(x: knobX - knobSize / 2, y: (height - knobSize) / 2)
                }
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                // Simultaneous so a vertical finger movement still scrolls
                // the page; the gain only moves once horizontal intent wins.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { drag in
                            if !dragging {
                                guard abs(drag.translation.width) > abs(drag.translation.height) * 1.2,
                                      abs(drag.translation.width) > 4 else { return }
                                dragging = true
                            }
                            if activeBand != index { activeBand = index }
                            let x = min(max(drag.location.x, inset), inset + usable)
                            let n = (x - inset) / usable
                            let snapped = (((Float(n) * 30 - 15) * 10).rounded()) / 10
                            if abs(snapped - gain) > 0.001 {
                                player.setGain(snapped, at: index)
                            }
                        }
                        .onEnded { _ in dragging = false }
                )
            }
            .frame(height: 38)

            Text(EQBandBank.gainText(gain))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(active ? Theme.pink : Color(hex: 0x8F8F8F))
                .frame(width: 48, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.055))
                    .padding(.horizontal, 6)
            }
        }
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
        .buttonStyle(ObeliskButtonStyle(scale: 0.98, opacity: 0.65))
    }
}
