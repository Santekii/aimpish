import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var showFolderPicker = false
    @State private var folderBusy = false
    @State private var folderError: String?
    @State private var showFolderError = false

    var body: some View {
        ZStack {
            AmbientBackdrop(data: app.current?.artworkData, seed: app.current?.title ?? "Настройки")

            VStack(spacing: 0) {
                header

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Воспроизведение")
                            .font(.system(size: 10))
                            .tracking(0.6)
                            .textCase(.uppercase)
                            .foregroundStyle(Color(hex: 0x7F7F7F))
                            .padding(.horizontal, 18)
                            .padding(.top, 20)
                            .padding(.bottom, 8)

                        pauseOnZeroCard

                        Text("Файлы и папки")
                            .font(.system(size: 10))
                            .tracking(0.6)
                            .textCase(.uppercase)
                            .foregroundStyle(Color(hex: 0x7F7F7F))
                            .padding(.horizontal, 18)
                            .padding(.top, 20)
                            .padding(.bottom, 8)

                        storageCard

                        Text("Экспериментальное")
                            .font(.system(size: 10))
                            .tracking(0.6)
                            .textCase(.uppercase)
                            .foregroundStyle(Color(hex: 0x7F7F7F))
                            .padding(.horizontal, 18)
                            .padding(.top, 20)
                            .padding(.bottom, 8)

                        promaxCard

                        if app.promax {
                            columnsCard
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        Text("Параметр «Плиток в ряду» появляется только при включённом AppleProMaxMode. Альбомы доступны только в режиме Apple Music.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: 0x6F6F6F))
                            .lineSpacing(4)
                            .padding(.horizontal, 20)
                            .padding(.top, 14)

                        Spacer(minLength: 30)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.promax)
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                folderBusy = true
                Task { @MainActor in
                    let error = await app.chooseMusicFolder(url)
                    folderBusy = false
                    if let error {
                        folderError = error
                        showFolderError = true
                    }
                }
            case .failure(let error):
                folderError = error.localizedDescription
                showFolderError = true
            }
        }
        .alert("Папка «Music»", isPresented: $showFolderError) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(folderError ?? "Не удалось выбрать папку.")
        }
    }

    private var header: some View {
        ZStack {
            Text("Настройки")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(.white)
            HStack {
                GlassIconButton(symbol: "arrow.left", size: 38, iconSize: 18) {
                    dismiss()
                }
                Spacer()
                Color.clear.frame(width: 38, height: 38)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }

    private var pauseOnZeroCard: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Старт-стоп при звуке")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                Text("Когда громкость устройства падает до нуля, трек встаёт на паузу; когда звук возвращается — продолжает играть.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x8F8F8F))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle("", isOn: $app.pauseOnZeroVolume)
                .labelsHidden()
                .tint(Theme.pink)
        }
        .padding(14)
        .glass(16)
        .padding(.horizontal, 16)
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Папка «Music»")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
            Text(app.library.isMusicFolderUnavailable
                 ? "Сохранённая папка сейчас недоступна — доступ к ней потерян. Выберите её заново в «Файлах» кнопкой ниже; сохранённый список треков не удалён."
                 : (app.library.usesCustomMusicFolder
                    ? "Плеер играет и сохраняет теги прямо в оригиналах выбранной папки (включая вложенные папки загрузок). Ничего не копируется в папку приложения."
                    : "Чтобы не держать дубликаты в папке приложения, выберите в «Файлах» папку загрузок Yandex Browser (или любую другую) — плеер будет работать с оригиналами прямо в ней. Сейчас используется «На iPhone → Obelisk → Music»."))
                .font(.system(size: 10.5))
                .foregroundStyle(app.library.isMusicFolderUnavailable ? Color.orange.opacity(0.9) : Color(hex: 0x8F8F8F))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(app.library.musicFolderPath)
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: 0x6F6F6F))
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 8) {
                Button {
                    showFolderPicker = true
                } label: {
                    HStack(spacing: 6) {
                        if folderBusy {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.72)
                        }
                        Text(folderBusy ? "Сканирую папку…" : "Выбрать папку…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .glass(12)
                }
                .buttonStyle(ObeliskButtonStyle())
                .disabled(folderBusy)

                if app.library.usesCustomMusicFolder {
                    Button {
                        folderBusy = true
                        Task { @MainActor in
                            await app.resetMusicFolder()
                            folderBusy = false
                        }
                    } label: {
                        Text("Сбросить")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                            .frame(width: 92, height: 38)
                            .glass(12)
                    }
                    .buttonStyle(ObeliskButtonStyle())
                    .disabled(folderBusy)
                }
            }
        }
        .padding(14)
        .glass(16)
        .padding(.horizontal, 16)
    }

    private var promaxCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AppleProMaxMode")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                Text("Плитка обложки, альбомы сеткой, liquid glass на панелях")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x8F8F8F))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle("", isOn: $app.promax)
                .labelsHidden()
                .tint(Theme.pink)
        }
        .padding(14)
        .glass(16)
        .padding(.horizontal, 16)
    }

    private var columnsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Плиток в ряду")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xD8D8D8))
                Spacer()
                Text("\(app.columns)")
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 4)

            HStack(spacing: 6) {
                ForEach(1...4, id: \.self) { count in
                    Button {
                        app.columns = count
                    } label: {
                        Text("\(count)")
                            .font(.system(size: 13))
                            .foregroundStyle(app.columns == count ? .white : Color(hex: 0xCFCFCF))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(app.columns == count
                                          ? Theme.pink.opacity(0.24)
                                          : Color.white.opacity(0.05))
                            )
                            .overlay {
                                if app.columns == count {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.16), .clear],
                                                startPoint: .top,
                                                endPoint: .center
                                            )
                                        )
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        app.columns == count
                                            ? Theme.pink.opacity(0.48)
                                            : Color.white.opacity(0.08),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(ObeliskButtonStyle())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 13)
        .glass(16)
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }
}
