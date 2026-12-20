# Aimpish

Плеер для iOS в духе AIMP: локальные файлы и медиатека Apple Music, 31-полосный
эквалайзер с вертикальной кривой из 20 точек, питч в полутонах, темп без смены
тональности, плотные плитки, редактор тегов и поиск текстов песен.

Собрано под iPhone, iOS 16+. На iPhone с iOS 26+ интерфейс использует нативный
Liquid Glass (`glassEffect`, `GlassEffectContainer`, `.glass`); на старых iOS
остаётся fallback на `.ultraThinMaterial`. Сборка идёт в GitHub Actions — Mac не нужен.

## Что внутри

| Фича | Реализация |
|---|---|
| 31 полоса EQ (1/3 октавы, 20 Гц – 20 кГц) | `AVAudioUnitEQ(numberOfBands: 31)` |
| Кривая EQ | 20 управляющих точек, лог-интерполяция на 31 фильтр |
| Preamp ±15 dB | `AVAudioUnitEQ.globalGain` |
| Баланс L/R | `AVAudioMixerNode.pan` |
| Питч ±14 st в UI (движок ±24) | `AVAudioUnitTimePitch.pitch` (центы) |
| Темп 0.5x – 2x без смены тона | `AVAudioUnitTimePitch.rate` |
| Пресеты EQ | `Documents/eq-presets.json`, только «По умолчанию» встроенный |
| Фон, экран блокировки | `AVAudioSession.playback` + `UIBackgroundModes: audio` |
| Импорт файлов | `.fileImporter` + Files / Finder |
| Плейлисты | `Documents/Music` (Default) и `Documents/Playlists/<uuid>` |
| Альбомы | группировка по `albumArtist + album`, сетка/список, экран альбома |
| Apple Music | `MPMediaQuery.songs()` + `MPMusicPlayerController.applicationQueuePlayer` |
| Теги | просмотр и запись ID3v2.4 для MP3; для остальных форматов — индекс |
| Тексты | теги → `.lrc` рядом → Musixmatch (если задан ключ) → lrclib → Genius → вручную |

Поддержка форматов: mp3, m4a, aac, alac, flac, wav, aiff, caf.
APE / OGG / OPUS системный декодер iOS не читает — это отдельная задача (FFmpeg).

Треки Apple Music с DRM играют через системный плеер: эквалайзер, питч и темп к ним
неприменимы, теги доступны только для чтения. Ключ Musixmatch необязателен и читается
из `UserDefaults` (`musixmatch.key`) или переменной окружения `MUSIXMATCH_KEY`.

## Сборка без Mac

1. Создай пустой репозиторий на GitHub (public — бесплатные минуты без лимита).
2. Залей этот каталог:

   ```bash
   git init
   git add .
   git commit -m "aimpish"
   git branch -M main
   git remote add origin https://github.com/<ты>/aimpish.git
   git push -u origin main
   ```

3. Открой вкладку **Actions** → workflow **Build IPA** → дождись зелёной галочки (3–4 мин).
4. Скачай артефакт **Aimpish-ipa**, внутри `Aimpish.ipa`.

## Установка на iPhone (Windows)

1. Поставь [Sideloadly](https://sideloadly.io/) на Windows.
2. Подключи iPhone кабелем, запусти Sideloadly, перетащи `Aimpish.ipa`.
3. Введи свой Apple ID (бесплатный), нажми Start.
4. На iPhone: **Настройки → Конфиденциальность и безопасность → Режим разработчика** → включить → перезагрузить.
5. **Настройки → Основные → VPN и управление устройством** → доверять сертификату.

Бесплатный Apple ID: приложение живёт 7 дней, потом переподписать (30 секунд, кабель).
Хочешь без возни — **SideStore** обновляет подпись сам, прямо на телефоне.

## Структура

```
project.yml                    конфиг XcodeGen (сам .xcodeproj не хранится)
Sources/AimpishApp.swift       точка входа
Sources/AppState.swift         общее состояние: страницы, шторки, единый плеер
Sources/ContentView.swift      корневой пейджер: Плеер / Музыка / Альбомы
Sources/Theme.swift            цвета, Liquid Glass, обложки, формы, время
Sources/Track.swift            модели Track / Album / Playlist / RepeatMode
Sources/Library.swift          библиотека, импорт, метаданные, индекс
Sources/PlayerEngine.swift     AVAudioEngine + EQ + TimePitch + очередь
Sources/AppleMusic.swift       медиатека и системный плеер Apple Music
Sources/PlayerView.swift       плеер: обложка, текст-стрип, транспорт, волна
Sources/DrawerView.swift       шторка плейлистов
Sources/MusicPageView.swift    список треков, мини-плеер, нижняя панель
Sources/AlbumsPageView.swift   сетка альбомов и экран альбома
Sources/EQView.swift           кривая EQ из 20 точек, Preamp, баланс, меню
Sources/EQPresets.swift        хранилище пресетов
Sources/TagEditorView.swift    просмотр/редактирование тегов
Sources/TagWriter.swift        запись ID3v2.4 в MP3
Sources/LyricsService.swift    поиск и кэш текстов (LRC/обычный текст)
Sources/LyricsView.swift       экран текста, поиск, кандидаты, файл/вставка
Sources/SettingsView.swift     AppleProMaxMode и «Плиток в ряду»
Sources/TempoPitchView.swift   шторка темпа и тональности
.github/workflows/build.yml    сборка .ipa
```
