# AGENTS.md — nhook français (innerfrench_player)

This document provides complete onboarding context, architecture conventions, technical constraints, and verification steps for AI coding agents working on **nhook français** (package name `innerfrench_player`, application ID `com.example.innerfrench_player`).

## 1. Project Overview

**nhook français** is an offline-first Android French immersion learning app combining **Podcasts**, **Books (EPUB/PDF)**, an **offline French dictionary with conjugations**, and a **Vocab Vault with Anki export**.

### Core Product Pillars & UX Direction
- **3-Tab Navigation (`AppShell`):** **Podcasts** (`HomePage`), **Books** (`BooksPage`), and **Vocab** (`VocabPage` with live badge count), plus a persistent floating mini-player (`SpotifyMiniPlayer` → `NowPlayingSheet`) and `SettingsSheet`.
- **Dual themes** persisted via `SharedPreferences`:
  - **Spotify Midnight (Dark, default):** Deep midnight-ink canvas (`#0D1018`) + Cobalt hero gradients + Mint active indicators.
  - **innerFrench Paper Cream (Light):** Warm paper cream (`#F6F5F0`) + Cobalt Blue (`#093493`) branding.
- **Multi-Podcast Archive:** Built-in **innerFrench** and **Liminal French** sources, plus **Apple Podcasts Search API** discovery and direct **RSS 2.0 URL** import. XML feeds are cached locally for offline boot and sorted chronologically by default (with a newest-first toggle).
- **Background & Lock-Screen Playback:** Full Android foreground media service (`AudioServiceActivity` + `AudioService` + `MediaButtonReceiver`) with lock-screen artwork and controls.
- **Offline Downloads:** Per-episode `.mp3` downloads via `dio.download()` with live progress ring, cancellation, deletion, storage stats, automatic offline-first playback, and optional auto-transcribe queueing.
- **Live Word-Synced Transcripts:** Inline preview + full-screen auto-scrolling karaoke view with word-by-word highlight, tap-to-seek, font sizing, live `±1s / ±5s` offset fine-tuning, and tap-a-word lookup via `TappableFrenchText`.
- **Books Reader (EPUB/PDF):** Local `.epub` / `.pdf` import into `books.db`, cover extraction, **Literata** and **Lora** bundled fonts, fine-grained progress persistence, and tap-a-word dictionary lookup in EPUBs.
- **Offline Dictionary & Vocab Vault:** On-demand `fr_immersion_dict.sqlite.gz` (`dict-v2`) with elision normalization, lemmas, and Verbiste conjugation tables; saved vocab in `vocab.db` with native Anki `.apkg` / `.tsv` export.
- **In-App APK Updates:** `UpdateService` silently checks GitHub Releases (`rohant02/innerfrench-player`) on startup and supports downloading/installing newer `.apk` releases on Android.

*(For a product-level walkthrough and Excalidraw diagrams, see [`docs/PM_ONBOARDING.md`](./docs/PM_ONBOARDING.md).)*

---

## 2. Tech Stack & Dependencies

- **Framework:** Flutter (stable channel) / Dart (`^3.14.0`)
- **Target Platform:** Android (`minSdk = maxOf(flutter.minSdkVersion, 21)`, namespace `com.example.innerfrench_player`)
- **Packages (`pubspec.yaml`):**
  - `material_ui: ^1.1.0` — Material 3 UI components (replaces deprecated `package:flutter/material.dart` in Flutter 3.47+)
  - `just_audio: ^0.10.6` — Audio playback engine (HTTP streaming + local file playback)
  - `audio_service: ^0.18.19` — Android foreground media playback service & lock-screen/notification controls
  - `dio: ^5.11.1` — RSS feeds, `.mp3` / dictionary / TinyASR / APK downloads, podcast search, and Whisper multipart uploads
  - `xml: ^7.1.0` — RSS 2.0 / iTunes XML feed parsing
  - `path_provider: ^2.1.6` — App documents & temporary directories
  - `shared_preferences: ^2.5.6` — Playback positions, completed flags, theme, selected/custom podcasts, transcription config, and EPUB reader settings
  - `file_picker: ^13.4.1` — Importing transcripts (`.json`, `.srt`, `.vtt`, `.txt`) and books (`.epub`, `.pdf`)
  - `url_launcher: ^6.3.3` — Opening official episode pages in the external browser
  - `sqflite: ^2.4.7` — Local SQLite storage for `books.db`, `vocab.db`, read-only `fr_immersion_dict.sqlite`, and Anki `collection.anki2` export
  - `archive: ^4.7.1` — GZip decompression (dictionary) and ZIP encoding (`.apkg` export)
  - `share_plus: ^13.3.1` — Sharing exported `.apkg` / `.tsv` Anki decks
  - `syncfusion_flutter_pdfviewer: ^35.2.17` — PDF rendering in `PdfReaderPage`

---

## 3. Repository Structure

```text
.
├── AGENTS.md                         # This file (AI agent onboarding & rules)
├── README.md                         # Human-facing project overview & usage
├── docs/
│   ├── ARCHITECTURE.md               # Data flow, storage paths, schemas, pipeline
│   ├── PM_ONBOARDING.md              # Product overview, user journeys, matrices
│   └── diagrams/                     # Editable Excalidraw v2 diagrams
│       ├── product-map.excalidraw
│       ├── core-learning-loop.excalidraw
│       └── transcript-pipeline.excalidraw
├── assets/fonts/                     # Bundled Literata & Lora serif fonts
├── pubspec.yaml                      # Flutter/Dart dependencies
├── analysis_options.yaml             # flutter_lints ^6.0.0 rules
├── android/app/
│   ├── build.gradle.kts              # minSdk >= 21, namespace com.example.innerfrench_player
│   └── src/main/AndroidManifest.xml  # AudioServiceActivity, AudioService, MediaButtonReceiver, permissions, https query
├── lib/
│   ├── main.dart                     # App bootstrap, service init, AudioService.init, ThemeMode wiring
│   ├── theme/
│   │   └── innerfrench_theme.dart    # InnerFrenchColors + InnerFrenchTheme.dark / .light
│   ├── models/
│   │   ├── book.dart                 # BookItem & BookFormat
│   │   ├── episode.dart              # Episode model + parseEpisodesXml()
│   │   ├── epub_reader_settings.dart # Typography & layout settings
│   │   ├── podcast_source.dart       # Built-in (innerFrench, Liminal French) + custom RSS sources
│   │   ├── transcript.dart           # TranscriptWord, TranscriptSegment, EpisodeTranscript
│   │   └── vocab_item.dart           # VocabItem & VocabSourceType
│   ├── services/
│   │   ├── audio_handler.dart        # PodcastAudioHandler (BaseAudioHandler + SeekHandler)
│   │   ├── book_library_service.dart # SQLite books.db, EPUB/PDF import & progress
│   │   ├── dictionary_service.dart   # Offline dict-v2 SQLite, elision normalization, Verbiste expansion
│   │   ├── download_service.dart     # Offline .mp3 downloader & local storage manager
│   │   ├── epub_paginator.dart       # EPUB chapter pagination engine
│   │   ├── epub_parser.dart          # EPUB metadata, cover & content extraction
│   │   ├── feed_service.dart         # Network RSS loader + local XML cache fallback
│   │   ├── mp3_chunker.dart          # Pure-Dart MPEG frame-boundary splitter (~5 MB chunks)
│   │   ├── podcast_search_service.dart # Apple Podcasts Search API + RSS 2.0 validator
│   │   ├── progress_service.dart     # SharedPreferences persistence
│   │   ├── tinyasr_model_service.dart # Hugging Face download/gunzip for TinyASR + Silero VAD
│   │   ├── tinyasr_service.dart      # MethodChannel/EventChannel bridge to native Android TinyASR
│   │   ├── transcript_service.dart   # Transcript storage, import, paste, Whisper, TinyASR & bg queue
│   │   ├── update_service.dart       # GitHub Releases APK update checker/installer bridge
│   │   └── vocab_service.dart        # SQLite vocab.db + Anki .apkg / .tsv export
│   └── ui/
│       ├── app_shell.dart            # 3-tab NavigationBar + persistent floating mini-player
│       ├── books_page.dart           # Local book library & import
│       ├── epub_reader_page.dart     # Paginated EPUB reader with TappableFrenchText
│       ├── epub_reader_settings_sheet.dart # EPUB font/size/layout controls
│       ├── home_page.dart            # Hero header, podcast switcher, search/filters, episode cards
│       ├── now_playing_sheet.dart    # Full-screen player, scrubber, speed, inline transcript
│       ├── pdf_reader_page.dart      # Syncfusion PDF reader with page persistence
│       ├── podcast_search_sheet.dart # Apple Podcasts search + custom RSS URL import
│       ├── save_vocab_sheet.dart     # Edit/save word with context sentence
│       ├── settings_sheet.dart       # Theme, transcription engine, offline assets, updates
│       ├── tappable_french_text.dart # Word-level tap handler + sentence context extractor
│       ├── transcript_views.dart     # InlineTranscriptCard, FullTranscriptSheet, PasteTranscriptSheet
│       ├── vocab_page.dart           # Saved vocab browser, search, filters & Anki export
│       └── word_lookup_sheet.dart    # Offline dictionary & conjugation sheet
├── test/
│   └── widget_test.dart              # Unit tests for RSS, transcripts, etc.
├── .github/
│   └── ISSUE_TEMPLATE/               # Enforced GitHub Issue Forms (bug, feature, chore; blank disabled)
└── tools/
    ├── build_french_dict.py          # Builds fr_immersion_dict.sqlite.gz (dict-v2)
    ├── create_issue.py               # Validated gh CLI helper enforcing standard issue template
    └── transcribe_episode.py         # Companion faster-whisper (CUDA/CPU) word-timestamp generator + adb push
```

---

## 4. Critical Gotchas & Invariants (Read Before Editing)

1. **Use `package:material_ui/material_ui.dart` (NOT `package:flutter/material.dart`)**
   - Flutter `3.47+` deprecated `package:flutter/material.dart` (lint `deprecated_member_use`). All UI/theme files must import `package:material_ui/material_ui.dart`.
   - Avoid redundant `package:flutter/foundation.dart` imports in files that already import `material_ui.dart`.

2. **`file_picker` v13+ Breaking API**
   - `FilePicker.platform` does **not** exist in `file_picker ^13.4.1`.
   - Always use the static method `FilePicker.pickFiles(...)` which returns `Future<List<PlatformFile>>`, and read contents via `await picked.readAsBytes()`.

3. **Never `await _player.play()` Before UI Navigation**
   - In `just_audio`, `AudioPlayer.play()` returns a `Future` that does **not** resolve until playback stops or completes.
   - Always start playback with `unawaited(_player.play())` (see `lib/services/audio_handler.dart`) so tapping an episode card opens `NowPlayingSheet` immediately.

4. **Android Native Bridge & Background Playback Invariants**
   - `AndroidManifest.xml` must keep:
     - `android:name=".MainActivity"` extending `com.ryanheise.audioservice.AudioServiceActivity` (and requesting `POST_NOTIFICATIONS` on Android 13+)
     - `android:configChanges` using **`fontScale`** (never `fontLayoutScale`, which fails `aapt2`)
     - `<service android:name="com.ryanheise.audioservice.AudioService" android:foregroundServiceType="mediaPlayback" ... />`
     - `<receiver android:name="com.ryanheise.audioservice.MediaButtonReceiver" ... />`
     - Permissions: `INTERNET`, `WAKE_LOCK`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `POST_NOTIFICATIONS`
     - `<queries>` entry for `android.intent.action.VIEW` with `https` scheme so `url_launcher` works on Android 11+.
   - Keep `MethodChannel`/`EventChannel` names consistent with Android native code:
     - TinyASR: `com.example.innerfrench_player/tinyasr` & `com.example.innerfrench_player/tinyasr_events`
     - Updater: `com.example.innerfrench_player/updater`
   - In `PodcastAudioHandler`, keep `rewind()`, `fastForward()`, and `stop()` implemented and broadcast `playbackState` on `playingStream` + `processingStateStream` + `playbackEventStream` (never `playbackEventStream` alone).

5. **innerFrench Transcript Access Constraints**
   - `https://podcast.innerfrench.com/feed.xml` does **not** include `<podcast:transcript>` tags or `.srt`/`.vtt` enclosures.
   - `https://innerfrench.com` uses Cloudflare protection and requires a free user account to read transcripts. **Never** implement scraping or Cloudflare bypasses.
   - Supported transcript paths are strictly user-supplied or opt-in:
     1. Paste plain text → proportional Auto-Sync + live `offsetMs` nudge.
     2. Import `.json` (Whisper), `.srt`, `.vtt`, or `.txt` via `FilePicker`.
     3. On-device **TinyASR** (Android) via `TinyAsrModelService` + `TinyAsrService`.
     4. Optional **Whisper API** (`Groq`, `OpenAI`, or local `faster-whisper` server) with `Mp3Chunker` MPEG frame-boundary splitting (~5 MB chunks).
     5. Local GPU batch generation via `tools/transcribe_episode.py <ep_num> --push`.

6. **innerFrench Brand Palette (`lib/theme/innerfrench_theme.dart`)**
   - Cobalt Blue: `#093493` (`InnerFrenchColors.cobalt`) / Deep Cobalt: `#072163`
   - Warm Paper Cream: `#F6F5F0` (`InnerFrenchColors.cream`)
   - Periwinkle: `#8498CA` (`InnerFrenchColors.periwinkle`)
   - Dusty Rose: `#CE808D` (`InnerFrenchColors.rose`)
   - Mint Teal: `#6DCBA9` (`InnerFrenchColors.mint`)
   - Warm Amber: `#E0A458` (`InnerFrenchColors.amber`)
   - Midnight Dark Canvas: `#0D1018` (`InnerFrenchColors.midnight`)

7. **Windows Emulator / Lockfile Notes**
   - If a Flutter command hangs on `Waiting for another flutter command to release the startup lock...`, check for an abandoned `flutter run` process (`dart.exe` / `dartvm.exe`) or stale Flutter cache lockfile.
   - Launching `emulator.exe` from a non-interactive background agent shell may boot headless (`MainWindowHandle == 0`).

---

## 5. Build, Test, & Release Workflow

Run all commands from the repository root:

```bash
# 1. Static analysis (must report 0 issues)
flutter analyze

# 2. Unit tests (must pass 100%)
flutter test

# 3. Debug APK (fast incremental build for emulator/testing)
flutter build apk --debug

# 4. Install & launch on connected device/emulator
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell am start -n com.example.innerfrench_player/.MainActivity

# 5. Standalone Release APK (universal or --split-per-abi)
flutter build apk --release
```

### Verification Bar Before Finishing Any Change
- [ ] `flutter analyze` exits `0` with **No issues found**.
- [ ] `flutter test` passes all tests (add/update unit tests in `test/widget_test.dart` for model/parser changes).
- [ ] `flutter build apk --debug` succeeds whenever native Android files (`AndroidManifest.xml`, `build.gradle.kts`, or plugins in `pubspec.yaml`) are modified.
- [ ] When testing on emulator/device, verify `adb logcat -d -s flutter:E AndroidRuntime:E` is clean.

---

## 6. GitHub Issues & Tracking Standards

All issues on [`rohant02/innerfrench-player`](https://github.com/rohant02/innerfrench-player) **must** follow the repository's standardized template. Never file freeform or unstructured issues.

### How Enforcement Works
1. **GitHub Web UI:** `.github/ISSUE_TEMPLATE/` (`bug_report.yml`, `feature_request.yml`, `chore.yml`) with `blank_issues_enabled: false` in `config.yml`.
2. **CLI / AI Agents:** Always create issues via `python tools/create_issue.py` (which validates required fields, formats checklists, prefixes titles `[Bug]:` / `[Feature]:` / `[Chore]:`, and applies standard labels).

### Required Sections (Every Issue)
- `### Priority` (`High`, `Medium`, or `Low`)
- `### Area` (`Audio & Playback`, `Transcripts & Sync`, `UI & Theme`, `Offline & Downloads`, or `Build & Infra`)
- `### What is the issue?`
- `### Steps to reproduce` *(required for bugs)*
- `### Root cause` *(technical cause, hypothesis, or user problem/motivation)*
- `### Expected outcome`
- `### Acceptance criteria` *(verifiable `- [ ]` checklist)*
- `### Affected files / scope`
- `### Verification plan` *(exact commands/checks as `- [ ]` items)*

### Standard Labels
- **Type:** `bug`, `enhancement`, `chore`
- **Priority:** `priority: high`, `priority: medium`, `priority: low`
- **Area:** `area: audio`, `area: transcripts`, `area: ui`, `area: offline`, `area: infra`
- **Process:** `needs-format` (for flagging issues missing standard sections)
