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

                // The whole screen scrolls vertically; the band bank is taller
                // than one screen viewport so every slider gets precise travel.
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 12) {
                        preampSection

                        EQBandBank(player: player)
                            .frame(height: 480)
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

/// All 31 one-third-octave bands across the full device width as vertical
/// sliders. The whole EQ screen scrolls vertically while the bank is taller,
/// so each band has plenty of travel. Dragging a column edits its gain with
/// high gesture priority, so the page never steals the drag.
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
            .padding(.bottom, 6)

            GeometryReader { geo in
                let count = max(labels.count, 1)
                let columnWidth = geo.size.width / CGFloat(count)
                HStack(spacing: 0) {
                    ForEach(0..<labels.count, id: \.self) { index in
                        EQBandColumn(
                            player: player,
                            index: index,
                            label: labels[index],
                            activeBand: $activeBand
                        )
                        .frame(width: columnWidth)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
    }

    static func gainText(_ gain: Float) -> String {
        if abs(gain) < 0.05 { return "0" }
        return String(format: "%+.1f", gain).replacingOccurrences(of: ".", with: ",")
    }
}

private struct EQBandColumn: View {
    @ObservedObject var player: PlayerEngine
    let index: Int
    let label: String
    @Binding var activeBand: Int?

    private var gain: Float {
        index < player.eqGains.count ? player.eqGains[index] : 0
    }

    private var isActive: Bool { activeBand == index }

    var body: some View {
        let value = min(max(gain, -15), 15)
        let norm = CGFloat((value + 15) / 30)
        let active = abs(value) >= 0.05

        VStack(spacing: 2) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let height = max(geo.size.height, 1)
                let inset: CGFloat = 7
                let usable = max(height - inset * 2, 1)
                let centerY = inset + usable / 2
                let knobY = inset + usable * (1 - norm)
                let knobSize = min(max(width - 0.5, 8), 11)
                let railWidth: CGFloat = 3.5

                ZStack {
                    // Rail
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: railWidth, height: usable)
                        .position(x: width / 2, y: centerY)
                    // 0 dB midpoint
                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(width: max(width - 3, 4), height: 1)
                        .position(x: width / 2, y: centerY)
                    // Value fill from the midpoint
                    Capsule()
                        .fill(Theme.pink.opacity(isActive ? 0.95 : 0.72))
                        .frame(width: railWidth, height: max(1, abs(centerY - knobY)))
                        .position(x: width / 2, y: (centerY + knobY) / 2)
                    // Knob
                    Circle()
                        .fill(Color.white)
                        .frame(width: knobSize, height: knobSize)
                        .overlay(
                            Circle().strokeBorder(
                                Theme.pink.opacity(isActive ? 1 : 0.9),
                                lineWidth: isActive ? 2.5 : 1.8
                            )
                        )
                        .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
                        .position(x: width / 2, y: knobY)
                }
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if activeBand != index { activeBand = index }
                            let y = min(max(drag.location.y, inset), inset + usable)
                            let n = 1 - (y - inset) / usable
                            let snapped = (((Float(n) * 30 - 15) * 10).rounded()) / 10
                            if abs(snapped - gain) > 0.001 {
                                player.setGain(snapped, at: index)
                            }
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Staggered two-row frequency labels so 5-character labels never
            // collide even at ~11 pt column widths.
            ZStack(alignment: .top) {
                Text(label)
                    .font(.system(size: 6.5).monospacedDigit())
                    .foregroundStyle(active || isActive ? Theme.pink : Color(hex: 0xB8B8B8))
                    .lineLimit(1)
                    .fixedSize()
                    .offset(y: index % 2 == 0 ? 0 : 9)
            }
            .frame(height: 20, alignment: .top)
            .allowsHitTesting(false)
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
