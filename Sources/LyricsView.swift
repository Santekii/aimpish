import SwiftUI
import UniformTypeIdentifiers

struct LyricsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var candidates: [LyricsCandidate] = []
    @State private var searching = false
    @State private var hasSearched = false
    @State private var showPaste = false
    @State private var pasteText = ""
    @State private var showImporter = false
    @State private var errorText: String?
    @State private var lastScrolledIndex = -2
    @State private var currentLine = -1
    /// Set when the user asked for lyrics search explicitly (even though a
    /// document is already attached): shows the search list until a text is
    /// picked or "back to lyrics" is tapped.
    @State private var searchOverride = false
    @AppStorage("lyricsScript") private var scriptRaw = LyricsScript.original.rawValue

    private var script: LyricsScript {
        LyricsScript(rawValue: scriptRaw) ?? .original
    }

    private var track: Track? { app.lyricsTrack ?? app.current }
    private var doc: LyricsDoc? {
        guard let track else { return nil }
        if script == .romaji, let romaji = app.romajiDoc, !romaji.lines.isEmpty {
            return romaji
        }
        return app.lyrics.doc(for: track)
    }
    private var showSearch: Bool { doc == nil || searchOverride }

    var body: some View {
        ZStack {
            AmbientBackdrop(data: track?.artworkData, seed: track?.title ?? "Текст")

            if let track {
                VStack(spacing: 0) {
                    header
                    if showSearch {
                        searchContent(track)
                    } else if let doc {
                        lyricsContent(track, doc: doc)
                    }
                }
            } else {
                header
                Spacer()
            }
        }
        .onAppear {
            if app.forceLyricsSearch {
                app.forceLyricsSearch = false
                searchOverride = true
                Task { @MainActor in await runSearch("") }
            } else if searchOverride == false {
                prepare()
            }
            syncCurrentLine()
        }
        .task(id: scriptRaw) {
            if script == .romaji { app.loadRomajiIfNeeded() }
        }
        .onReceive(app.clock.$position) { _ in
            syncCurrentLine()
        }
        .onChange(of: app.activeLyrics) { _ in
            syncCurrentLine()
        }
        .onChange(of: app.romajiDoc) { _ in
            syncCurrentLine()
        }
        .onChange(of: app.lyricsOffset) { _ in
            syncCurrentLine()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.plainText, UTType(filenameExtension: "lrc") ?? .plainText],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                attachText(text, source: "ФАЙЛ")
            } else if let data = try? Data(contentsOf: url),
                      let text = String(data: data, encoding: .utf16) {
                attachText(text, source: "ФАЙЛ")
            }
        }
        .sheet(isPresented: $showPaste) { pasteSheet }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            GlassIconButton(symbol: "arrow.left", size: 46, iconSize: 21) {
                dismiss()
            }

            if let track {
                CoverArt(data: track.artworkData, seed: track.title, radius: 9)
                    .frame(width: 36, height: 36)
                    .overlay(CoverSheen(radius: 9))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.artist.isEmpty ? track.displayTitle : track.artist)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !track.artist.isEmpty {
                        Text(track.displayTitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }

            if !showSearch, let doc, !doc.lines.isEmpty {
                scriptMenu
            } else if searchOverride, doc != nil {
                GlassIconButton(symbol: "text.alignleft", size: 38, iconSize: 15) {
                    searchOverride = false
                }
            } else {
                Color.clear.frame(width: 38, height: 38)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 62)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }

    /// Top-right language / script switch for the displayed lyrics.
    private var scriptMenu: some View {
        Menu {
            ForEach(LyricsScript.allCases, id: \.self) { mode in
                Button {
                    scriptRaw = mode.rawValue
                } label: {
                    if mode == script {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "character.book.closed")
                    .font(.system(size: 11, weight: .medium))
                Text(script.shortTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(minWidth: 38, minHeight: 38)
            .glass(19)
            .contentShape(Rectangle())
        }
        .buttonStyle(ObeliskButtonStyle(scale: 0.94, opacity: 0.75))
        .accessibilityLabel("Язык текста")
    }

    // MARK: - Track row

    private func trackRow(_ track: Track) -> some View {
        HStack(spacing: 10) {
            CoverArt(data: track.artworkData, seed: track.title, radius: 10)
                .frame(width: 56, height: 56)
                .overlay(CoverSheen(radius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(hex: 0xF0F0F0))
                    .lineLimit(1)
                Text(subtitle(track))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0x8F8F8F))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private func subtitle(_ track: Track) -> String {
        let format = track.format.isEmpty ? "AUDIO" : track.format
        let place = track.source == .appleMusic ? "Apple Music" : "локальный файл"
        return "\(track.duration.clock) · \(format) · \(place)"
    }

    // MARK: - Lyrics display

    private func lyricsContent(_ track: Track, doc: LyricsDoc) -> some View {
        lyricsScroll(doc, currentIndex: currentLine)
            .overlay(alignment: .bottom) {
                offsetRow
                    .padding(.bottom, 16)
            }
    }

    private func syncCurrentLine() {
        guard doc != nil else {
            if currentLine != -1 { currentLine = -1 }
            return
        }
        let value = app.lyricLineIndex(for: doc!)
        if value != currentLine { currentLine = value }
    }

    private var offsetRow: some View {
        HStack(spacing: 12) {
            Button("−0,5 с") { app.lyricsOffset -= 0.5 }
            Text(offsetLabel)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .frame(minWidth: 50)
            Button("+0,5 с") { app.lyricsOffset += 0.5 }
            if abs(app.lyricsOffset) > 0.001 {
                Button("Сброс") { app.lyricsOffset = 0 }
                    .foregroundStyle(Theme.pink)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.88))
        .buttonStyle(ObeliskButtonStyle(scale: 0.93, opacity: 0.62))
        .padding(.horizontal, 14)
        .frame(height: 38)
        .glass(19)
    }

    private var offsetLabel: String {
        let sign = app.lyricsOffset > 0 ? "+" : ""
        return "\(sign)\(String(format: "%.1f", app.lyricsOffset).replacingOccurrences(of: ".", with: ",")) с"
    }

    /// Apple Music style: huge lines filling the screen, the current one
    /// scales up and brightens, far lines dim, and the list glides to centre.
    private func lyricsScroll(_ doc: LyricsDoc, currentIndex: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .center, spacing: 26) {
                    ForEach(Array(doc.lines.enumerated()), id: \.offset) { index, line in
                        Button {
                            if let time = line.time {
                                app.seek(to: max(0, time - app.lyricsOffset))
                            }
                        } label: {
                            Text(display(line.text, index: index))
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .scaleEffect(index == currentIndex ? 1 : 0.86, anchor: .center)
                                .opacity(lineOpacity(index, current: currentIndex))
                                .animation(.spring(response: 0.46, dampingFraction: 0.84), value: currentIndex)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ObeliskButtonStyle(scale: 1.0, opacity: 0.86))
                        .id(index)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 240)
                .padding(.bottom, 280)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.14),
                        .init(color: .black, location: 0.86),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onAppear {
                lastScrolledIndex = currentIndex
                DispatchQueue.main.async {
                    proxy.scrollTo(max(0, currentIndex), anchor: .center)
                }
            }
            .onChange(of: currentIndex) { value in
                guard value != lastScrolledIndex else { return }
                lastScrolledIndex = value
                withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                    proxy.scrollTo(max(0, value), anchor: .center)
                }
            }
        }
    }

    private func display(_ raw: String, index: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "♪" }
        return app.displayText(raw, at: index, script: script)
    }

    private func lineOpacity(_ index: Int, current: Int) -> Double {
        guard current >= 0 else { return 0.88 }
        switch abs(index - current) {
        case 0: return 1
        case 1: return 0.60
        case 2: return 0.40
        case 3: return 0.26
        default: return 0.16
        }
    }

    // MARK: - Search

    private func searchContent(_ track: Track) -> some View {
        VStack(spacing: 0) {
            trackRow(track)
            searchField
            sectionLabel

            if searching {
                VStack(spacing: 10) {
                    ProgressView().tint(Theme.pink)
                    Text("Ищем текст…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.dim)
                }
                .padding(.top, 34)
                Spacer()
            } else if candidates.isEmpty {
                VStack(spacing: 8) {
                    if let errorText {
                        Text(errorText)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.pink)
                    }
                    Text("Попробуйте запрос «Исполнитель - Название»\nили добавьте текст вручную.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                }
                .padding(.top, 34)
                Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(candidates) { candidate in
                            candidateRow(candidate)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 18)
                }
            }

            bottomBar
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color(hex: 0x9A9A9A))
            TextField("Поиск в Genius: название, исполнитель", text: $query)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .tint(Theme.pink)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    Task { await runSearch(query) }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(ObeliskButtonStyle())
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 44)
        .glass(14)
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var sectionLabel: some View {
        Group {
            if searching {
                Text("ПОИСК…")
            } else if hasSearched, candidates.isEmpty {
                Text("НИЧЕГО НЕ НАЙДЕНО · ВЫБЕРИТЕ ДРУГОЙ ЗАПРОС")
            } else if candidates.isEmpty {
                Text("АВТОПОИСК…")
            } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("АВТОПОИСК НЕ НАШЁЛ · ВЫБЕРИТЕ ВАРИАНТ")
            } else {
                Text("РЕЗУЛЬТАТЫ · ВЫБЕРИТЕ ВАРИАНТ")
            }
        }
        .font(.system(size: 10))
        .tracking(0.6)
        .foregroundStyle(Color(hex: 0x7F7F7F))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private func candidateRow(_ candidate: LyricsCandidate) -> some View {
        Button {
            select(candidate)
        } label: {
            HStack(spacing: 10) {
                Text(candidate.source.uppercased())
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Theme.pink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Theme.pink.opacity(0.45), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.artist.isEmpty
                         ? candidate.title
                         : "\(candidate.artist) — \(candidate.title)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(hex: 0xF0F0F0))
                        .lineLimit(1)
                    Text(candidate.note)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: 0x8A8A8A))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let duration = candidate.duration, duration > 0 {
                    Text(duration.clock)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Color(hex: 0xA0A0A0))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .glass(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(ObeliskButtonStyle(scale: 0.98, opacity: 0.65))
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            barButton(symbol: "folder", title: "Из файлов") {
                showImporter = true
            }
            barButton(symbol: "doc.on.clipboard", title: "Вставить текст") {
                pasteText = ""
                showPaste = true
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private func barButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .font(.system(size: 12.5))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .glass(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(ObeliskButtonStyle(scale: 0.96, opacity: 0.7))
    }

    // MARK: - Paste sheet

    private var pasteSheet: some View {
        ZStack {
            AmbientBackdrop(data: track?.artworkData, seed: track?.title ?? "Текст")

            VStack(spacing: 12) {
                HStack {
                    Text("Вставить текст")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Отмена") { showPaste = false }
                        .foregroundStyle(.white.opacity(0.7))
                    Button("Сохранить") {
                        attachText(pasteText, source: "ВРУЧНУЮ")
                    }
                    .foregroundStyle(Theme.pink)
                    .fontWeight(.semibold)
                    .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .font(.system(size: 14))

                TextEditor(text: $pasteText)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .tint(Theme.pink)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 220)
                    .glass(14)

                Text("Можно вставить обычный текст или LRC с таймкодами [mm:ss.xx] — тогда строки будут подсвечиваться синхронно.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x7F7F7F))
                    .lineSpacing(3)
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
    }

    // MARK: - Actions

    private func prepare() {
        guard let track else { return }
        if doc != nil { return }
        Task { @MainActor in
            if let local = await app.lyrics.resolve(for: track, allowNetwork: false) {
                _ = local
                if app.current?.identity == track.identity {
                    app.refreshActiveLyrics()
                }
                return
            }
            await runSearch("")
        }
    }

    private func runSearch(_ text: String) async {
        guard let track else { return }
        searching = true
        hasSearched = false
        errorText = nil
        let result = await app.lyrics.search(query: text, for: track)
        candidates = result
        searching = false
        hasSearched = true
    }

    private func select(_ candidate: LyricsCandidate) {
        guard let track else { return }
        searching = true
        errorText = nil
        Task { @MainActor in
            if let resolved = await app.lyrics.resolve(candidate: candidate) {
                app.lyrics.attach(resolved, to: track)
                if app.current?.identity == track.identity {
                    app.refreshActiveLyrics()
                }
                candidates = []
                query = ""
                hasSearched = false
                searchOverride = false
            } else {
                errorText = "Не удалось получить текст с этой страницы"
            }
            searching = false
        }
    }

    private func attachText(_ text: String, source: String) {
        guard let track else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        app.lyrics.attach(raw: text, source: source, to: track)
        if app.current?.identity == track.identity {
            app.refreshActiveLyrics()
        }
        showPaste = false
        pasteText = ""
        candidates = []
        hasSearched = false
        searchOverride = false
    }
}
