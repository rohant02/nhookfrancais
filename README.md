# nhook français (Flutter / Android)

A French immersion learning app for Android combining **Podcasts**, **Books (EPUB/PDF)**, an **offline French dictionary with conjugations**, and a **Vocab Vault with Anki export**—styled with the official innerFrench palette.

*(Formerly **innerFrench Player**; package/app ID remains `innerfrench_player` / `com.example.innerfrench_player`.)*

## Features

- **3-Tab App Shell & Dual Themes:** Navigate between **Podcasts**, **Books**, and **Vocab** (with live badge count), a persistent floating mini-player, and 1-tap switching between **Spotify Midnight (Dark)** and **innerFrench Paper Cream (Light)**.
- **Multi-Podcast Immersion:** Built-in feeds for **innerFrench** and **Liminal French**, plus **Apple Podcasts Search API** discovery and direct **RSS 2.0 URL** import. Feeds cache locally for offline launch, with search, filters, and chronological sort toggle.
- **Offline Downloads & Background Audio:** Powered by `just_audio` + `audio_service` with lock-screen artwork and controls, `-10s` / `-5s` / `+10s` seeking, playback speed (`0.75x`–`1.5x`), saved progress, live download rings, cancellation, and offline-first playback.
- **Live Word-Synced Transcripts (5 Paths):** Spotify-Lyrics-style inline preview and full-screen karaoke view (auto-scroll, tap-to-seek, font sizing, `±1s / ±5s` offset nudge, and tap-any-word lookup):
  - **Paste & Auto-Sync** (with 1-tap external link to the episode's website page)
  - **File Import** (`.json`, `.srt`, `.vtt`, `.txt`)
  - **On-Device TinyASR (Android)** — downloadable French+German model pack + Silero VAD (~34 MB compressed)
  - **In-App Whisper API / Local GPU Server** (Groq, OpenAI, or local `faster-whisper`) with MPEG frame-aligned `Mp3Chunker` (~5 MB chunks to prevent long-audio drift)
  - **Local GPU Batch Generator** via [`tools/transcribe_episode.py`](./tools/transcribe_episode.py)
- **Books Reader (EPUB & PDF):** Import local `.epub` and `.pdf` files into SQLite (`books.db`), with cover extraction, bundled **Literata** and **Lora** serif fonts, customizable typography settings, fine-grained reading progress, and `TappableFrenchText` in EPUBs.
- **Offline French Dictionary & Conjugations:** On-demand download of `fr_immersion_dict.sqlite.gz` (`dict-v2` release) with elision normalization, IPA, POS, gender, inflection/lemma matching, and expanded Verbiste conjugation tables.
- **Vocab Vault & Anki Export:** Save words with automatic surrounding-sentence context and source metadata into SQLite (`vocab.db`), filter/search saved items, and share native **Anki `.apkg`** (`collection.anki2` ZIP) or **UTF-8 `.tsv`** decks.
- **In-App APK Updates:** Checks GitHub Releases (`rohant02/innerfrench-player`) silently on launch and supports downloading/installing newer Android `.apk` releases.

## Quick Start

```bash
# Analyze & run unit tests
flutter analyze
flutter test

# Run on a connected Android device or emulator
flutter run

# Export standalone release APK (build/app/outputs/flutter-apk/app-release.apk)
flutter build apk --release

# Optional: smaller per-ABI release APKs (~20 MB for arm64 phones)
flutter build apk --release --split-per-abi
```

## Generating Word-Level Synced Transcripts Locally (GPU)

If you have Python + an NVIDIA GPU (or CPU), you can generate exact word-level synced transcripts and push them straight to your connected emulator or phone:

```bash
pip install faster-whisper
python tools/transcribe_episode.py 1 --push
```

## Documentation

- [`docs/PM_ONBOARDING.md`](./docs/PM_ONBOARDING.md) — Product overview, user journeys, offline/online feature matrix, constraints, and links to editable **Excalidraw** diagrams in [`docs/diagrams/`](./docs/diagrams/).
- [`AGENTS.md`](./AGENTS.md) — Onboarding guide for developers & AI agents, tech stack, key invariants, and verification commands.
- [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) — Service wiring, storage layout, SQLite schemas, transcript pipeline, and RSS quirks.
