# nhook français — PM Onboarding Guide

> **Note on doc drift:** Older docs (`README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`) still describe the original single-show *innerFrench Player*. The app is now **nhook français**, a three-pillar French immersion app combining **Podcasts**, **Books**, and **Vocabulary** with an offline dictionary and Anki export.

---

## 1. Product Overview

- **Who it's for:** Intermediate French learners practicing comprehensible-input immersion on Android (with offline-first usage in mind).
- **Core promise:** *Listen to real French podcasts, read French books, tap any unfamiliar word to look it up offline with conjugations, and export saved words to Anki.*
- **Platform:** Flutter (`Material 3`), Android-first (foreground media service, lock-screen controls, native TinyASR bridge, in-app APK updater).
- **Visual identity:** Two persisted themes — **Spotify Midnight (Dark, default)** and **innerFrench Paper Cream (Light)** — using French Cobalt Blue (`#093493`), Warm Paper Cream (`#F6F5F0`), Periwinkle, Dusty Rose, and Mint Teal.

### Visual Diagrams (Editable Excalidraw)

Open any of the `.excalidraw` files below in [excalidraw.com](https://excalidraw.com), the Excalidraw VS Code extension, or Obsidian to pan, zoom, and edit:

- **[Product Map](file:///Users/rohan.taneja/Documents/nhookfrancais/docs/diagrams/product-map.excalidraw)** — App shell, 3 tabs, shared mini-player, Settings, and supporting services.
- **[Core Learning Loop](file:///Users/rohan.taneja/Documents/nhookfrancais/docs/diagrams/core-learning-loop.excalidraw)** — How Podcasts and Books both feed into tap-a-word lookup, Vocab saving, and Anki export.
- **[Transcript Pipeline](file:///Users/rohan.taneja/Documents/nhookfrancais/docs/diagrams/transcript-pipeline.excalidraw)** — How episodes get word-synced karaoke transcripts via 5 supported paths.

---

## 2. Navigation & Product Pillars

The app shell (`lib/ui/app_shell.dart`) uses a 3-tab bottom `NavigationBar` with a persistent floating mini-player above it.

```mermaid
flowchart TB
    Shell["AppShell (Bottom Nav + Floating Mini-Player)"]
    Shell --> P["Podcasts Tab (HomePage)"]
    Shell --> B["Books Tab (BooksPage)"]
    Shell --> V["Vocab Tab (VocabPage + badge count)"]
    Shell -.-> MP["SpotifyMiniPlayer -> NowPlayingSheet"]
    Shell -.-> S["SettingsSheet"]
```

### Pillar 1 — Podcasts (`HomePage`, `NowPlayingSheet`, `PodcastSearchSheet`)
- **Two built-in shows:** **innerFrench** (`podcast.innerfrench.com/feed.xml`) and **Liminal French** (`Slow, clear French with Félix`).
- **Multi-podcast discovery:** Users can search shows via the **Apple Podcasts Search API** (`itunes.apple.com/search`) or paste any **RSS 2.0 feed URL** directly (`PodcastSearchService`). Feeds are validated to ensure they contain playable audio episodes.
- **Chronological browsing:** RSS feeds are cached locally (`<source>_feed_cache.xml`) for offline launch. Episodes default to oldest-first (matching innerFrench's recommended progression) with search, filters (`All`, `Downloaded`, `In Progress`, `Unplayed`), and a sort toggle.
- **Playback & Offline:** `just_audio` + `audio_service` provide background and lock-screen playback with seek controls (`-10s / -5s / +10s`), speed control, automatic progress persistence, and offline-first playback from downloaded `.mp3` files.
- **Auto-transcribe queue:** When enabled in Settings, downloaded episodes can be queued automatically for background transcription (`syncDownloadedEpisodes`).

### Pillar 2 — Books (`BooksPage`, `EpubReaderPage`, `PdfReaderPage`)
- **Local import:** Users pick `.epub` or `.pdf` files from device storage (`BookLibraryService`), copied into app-private storage (`<appDocs>/books/`) and indexed in SQLite (`books.db`).
- **EPUB parsing & pagination:** Extracts title, author, chapters, and cover art (`EpubParser`), with customizable reader settings (`EpubReaderSettingsSheet`) and bundled serif fonts (**Literata** and **Lora**).
- **Fine-grained progress tracking:**
  - EPUB: saves chapter index, scroll offset, block index, character offset, and chapter progress (`0.0–1.0`).
  - PDF: rendered via `syncfusion_flutter_pdfviewer`, saves last page and total pages.
- **Tap-to-learn reading:** EPUB text renders through `TappableFrenchText`, so tapping any word opens the offline dictionary with its surrounding sentence captured automatically.

### Pillar 3 — Vocab (`VocabPage`, `SaveVocabSheet`, `WordLookupSheet`)
- **Offline French Immersion Dictionary (`DictionaryService`):**
  - Downloaded on demand as a compressed SQLite database (`fr_immersion_dict.sqlite.gz`) from GitHub Releases (`dict-v2`).
  - Normalizes French elisions (`l'`, `d'`, `j'`, `qu'`, etc., while preserving `aujourd'hui`) and applies simple plural/feminine fallbacks.
  - Returns IPA, part of speech, gender, definitions, **inflection/lemma matches**, and **Verbiste conjugation tables** expanded from compact templates.
- **Context-preserving Vocab Vault (`VocabService`):**
  - Stores saved words in SQLite (`vocab.db`) with `term`, `lemma`, `translation`, `context_sentence`, `source_type`, `source_title`, `source_location`, and `notes`.
  - Live badge count on the **Vocab** tab, plus search and source-type filtering.
- **Anki Export:**
  - **`.apkg` deck export:** Generates a real Anki SQLite `collection.anki2` packaged with `media` inside a `.apkg` ZIP (`nhook_francais_vocab.apkg`).
  - **`.tsv` export:** Generates Anki-compatible UTF-8 `Front\tBack\tTags` files.
  - Shared straight to AnkiDroid or other apps via `share_plus`.

### Cross-Cutting: Settings & Updates
- **Theme switch:** Dark (Midnight) vs Light (Paper Cream).
- **Transcription engine selector:** Choose between **On-Device (TinyASR)** and **Whisper API / Local GPU**, plus optional auto-transcribe for downloads.
- **Offline asset management:** Manage downloaded `.mp3` files, the offline French dictionary, and the TinyASR model pack (`fr-de.tzf` + `silero_vad.onnx`).
- **In-app APK updates (`UpdateService`):** Silently checks GitHub Releases (`/repos/rohant02/innerfrench-player/releases/latest`) on startup and supports downloading/installing newer `.apk` releases on Android.

---

## 3. Transcript Pipeline (5 Paths to Word-Synced Karaoke)

Because `innerfrench.com` is Cloudflare-protected and behind a free login—and its RSS feed has no `<podcast:transcript>` tags—the app **does not scrape** transcripts. Instead, it supports five user-initiated paths that all normalize into the same word-synced JSON schema (`<appDocs>/transcripts/<episodeId>.json`):

```mermaid
flowchart LR
    A["1. Paste Plain Text"] --> N["EpisodeTranscript JSON"]
    B["2. Import File (.json/.srt/.vtt/.txt)"] --> N
    C["3. On-Device TinyASR (Android)"] --> N
    D["4. Whisper API / Local Server (+ MP3 chunker)"] --> N
    E["5. Python GPU Script (adb push)"] --> N
    N --> K["Inline Card & Full-Screen Karaoke + TappableFrenchText"]
```

- **Path 1 — Paste & Auto-Sync:** User opens the episode page externally, pastes French text, and gets proportional sentence/word timings (fine-tunable live with `±1s / ±5s` offset controls).
- **Path 2 — File Import:** `.json` (Whisper), `.srt`, `.vtt`, or `.txt` via Android `FilePicker`.
- **Path 3 — On-Device TinyASR (Android):** Downloads Telegram's TinyASR French+German model (`~32 MB` compressed) + Silero VAD (`~2 MB` compressed) from Hugging Face; runs locally via a native Android `MethodChannel` / `EventChannel`.
- **Path 4 — Whisper API / Local GPU Server:** Sends audio to a user-configured OpenAI/Groq-compatible `/audio/transcriptions` endpoint. Uses a pure-Dart **MPEG frame-boundary splitter** (`Mp3Chunker`) with a **5 MB default chunk ceiling** (~5 min at 128 kbps) to stay under API size limits and re-anchor timestamps against long-audio drift.
- **Path 5 — Companion Python Script:** `tools/transcribe_episode.py <ep_num> --push` uses `faster-whisper` on a desktop GPU/CPU and pushes JSON directly to the debug app via `adb`.

---

## 4. Feature & Data Matrix

| Capability | Works Offline? | Storage / Source | User Setup Required |
|---|---|---|---|
| Browse cached podcasts & episodes | Yes | `<appDocs>/*_feed_cache.xml` | None (fetches online on first load) |
| Discover & add new podcasts | No (browse) | Apple Podcasts Search API / RSS URL | None |
| Stream episodes | No | Remote RSS enclosure URL | None |
| Downloaded episode playback | Yes | `<appDocs>/episodes/<id>.mp3` | Download episode |
| Read imported EPUB / PDF books | Yes | `<appDocs>/books/` + `books.db` | Import `.epub` / `.pdf` file |
| Tap-a-word dictionary & conjugations | Yes | `<appDocs>/dictionary/fr_immersion_dict.sqlite` | One-time download (`dict-v2` release) |
| Vocab Vault & Anki `.apkg`/`.tsv` export | Yes | `<appDocs>/vocab.db` (temp export dir) | Save words |
| Paste / file-import transcripts | Yes | `<appDocs>/transcripts/<id>.json` | Supply text or file |
| On-device TinyASR transcription | Yes (after download) | `<appDocs>/models/tinyasr/fr/` | Android only; download ~34 MB model pack |
| Whisper API transcription | No (unless local server) | Remote `/audio/transcriptions` | Configure URL (+ API key for cloud) |
| In-app app updates | No | GitHub Releases API | None (silent check on launch) |
| Preferences & playback progress | Yes | `SharedPreferences` | None |

---

## 5. Constraints, Trade-offs & Risk Areas

1. **Transcript licensing & access:** Never add scraping or Cloudflare bypasses for `innerfrench.com`. All transcript workflows remain user-supplied or opt-in local/API transcription.
2. **Android-first native bridges:** Background audio (`audio_service`), on-device TinyASR (`MethodChannel`/`EventChannel`), and the APK updater (`MethodChannel`) are Android-specific; iOS/desktop builds exist as Flutter scaffolding but are not primary targets.
3. **Storage footprint:** Heavy users accumulate MP3s, EPUB/PDF books, the SQLite dictionary, and the TinyASR model pack. Clear storage stats and deletion controls in Settings matter for retention.
4. **Long-audio Whisper drift:** Dynamically stitched podcast ads and stale ID3/TLEN headers cause timestamp drift; `Mp3Chunker` mitigates this by splitting on exact MPEG frame boundaries every ~5 MB.
5. **External URL dependencies:** Dictionary downloads and APK updates both point to `rohant02/innerfrench-player` GitHub Releases; TinyASR downloads from Hugging Face (`TelegramMessenger/TinyASR`).
6. **Stale engineering docs:** `README.md`, `AGENTS.md`, and `docs/ARCHITECTURE.md` still reflect the pre-books/pre-vocab version of the app and should be refreshed so docs and code stay aligned.

---

## 6. Key Files for Quick Orientation

| Area | Entry Points |
|---|---|
| App bootstrap & wiring | `lib/main.dart`, `lib/ui/app_shell.dart` |
| Podcasts & discovery | `lib/models/podcast_source.dart`, `lib/services/podcast_search_service.dart`, `lib/services/feed_service.dart`, `lib/ui/home_page.dart` |
| Audio & offline downloads | `lib/services/audio_handler.dart`, `lib/services/download_service.dart`, `lib/ui/now_playing_sheet.dart` |
| Transcripts & ASR | `lib/services/transcript_service.dart`, `lib/services/tinyasr_model_service.dart`, `lib/services/tinyasr_service.dart`, `lib/services/mp3_chunker.dart` |
| Books & readers | `lib/services/book_library_service.dart`, `lib/services/epub_parser.dart`, `lib/services/epub_paginator.dart`, `lib/ui/epub_reader_page.dart`, `lib/ui/pdf_reader_page.dart` |
| Dictionary, lookup & Vocab | `lib/services/dictionary_service.dart`, `lib/services/vocab_service.dart`, `lib/ui/tappable_french_text.dart`, `lib/ui/word_lookup_sheet.dart`, `lib/ui/vocab_page.dart` |
| Settings & updates | `lib/services/progress_service.dart`, `lib/services/update_service.dart`, `lib/ui/settings_sheet.dart` |
