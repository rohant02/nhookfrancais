# Architecture & Technical Reference

This document details the internal architecture, state flow, local storage layout, SQLite schemas, and transcript pipeline of **nhook français** (`innerfrench_player`).

*(For a product-level overview and editable Excalidraw diagrams, see [`PM_ONBOARDING.md`](./PM_ONBOARDING.md) and [`diagrams/`](./diagrams/).)*

---

## 1. High-Level Architecture

The app uses lightweight Flutter-native state management (`ChangeNotifier` + `ListenableBuilder` + `StreamBuilder`) initialized once in `lib/main.dart` and passed explicitly down through `AppShell` into each tab and modal sheet.

```text
main()
 ├── DownloadService (ChangeNotifier)      ──> <appDocs>/episodes/<id>.mp3
 ├── ProgressService (ChangeNotifier)      ──> SharedPreferences (progress, theme, podcasts, ASR, EPUB)
 ├── TranscriptService (ChangeNotifier)    ──> <appDocs>/transcripts/<id>.json + assets/transcripts/
 │    ├── TinyAsrModelService              ──> <appDocs>/models/tinyasr/fr/ (fr-de.tzf + silero_vad.onnx)
 │    ├── TinyAsrService                   ──> Android MethodChannel/EventChannel (tinyasr)
 │    └── Mp3Chunker                       ──> Pure-Dart MPEG frame-boundary splitter (~5 MB chunks)
 ├── FeedService                           ──> Dio GET RSS XML <-> <appDocs>/*_feed_cache.xml
 ├── PodcastSearchService                  ──> Apple Podcasts Search API + RSS 2.0 validator
 ├── BookLibraryService (ChangeNotifier)   ──> <appDocs>/books/ + <appDocs>/books.db (SQLite)
 ├── DictionaryService (ChangeNotifier)    ──> <appDocs>/dictionary/fr_immersion_dict.sqlite (read-only)
 ├── VocabService (ChangeNotifier)         ──> <appDocs>/vocab.db (SQLite) + Anki .apkg/.tsv export
 ├── UpdateService (ChangeNotifier)        ──> GitHub Releases API + Android MethodChannel (updater)
 └── AudioService.init()
      └── PodcastAudioHandler              ──> just_audio AudioPlayer + Android MediaSession
           ├── checks DownloadService.getLocalFilePath() first (offline-first)
           ├── restores saved position from ProgressService
           └── persists progress while playing + on pause/seek/stop
```

---

## 2. Multi-Podcast Discovery & RSS Parsing

- **Built-in sources (`lib/models/podcast_source.dart`):**
  - **innerFrench:** `https://podcast.innerfrench.com/feed.xml` (cached as `innerfrench_feed_cache.xml`)
  - **Liminal French:** `https://feeds.acast.com/public/shows/6596d8903a2c300016c9c8f5` (cached as `liminal_french_feed_cache.xml`)
- **Custom sources (`lib/services/podcast_search_service.dart`):**
  - Searches `https://itunes.apple.com/search` (`media=podcast`, `entity=podcast`) and deduplicates by normalized feed URL.
  - Direct RSS URLs are validated with `inspectRssFeed()` to ensure a valid `<channel>` and at least one playable audio episode.
  - Custom podcast IDs are deterministic FNV-1a hashes: `custom_<hash>`.
- **Feed parsing (`lib/models/episode.dart`):**
  - Reverses feed ordering so the oldest episode appears first by default.
  - Extracts stable IDs from `E(\d+)` title prefixes (with deterministic hash fallback).
  - Handles duplicate-host transcript link quirks and raw seconds / `MM:SS` / `HH:MM:SS` `<itunes:duration>` formats.

---

## 3. On-Device Storage Layout

Inside Android app private storage (`/data/user/0/com.example.innerfrench_player/app_flutter/` via `getApplicationDocumentsDirectory()`):

| Path | Owner | Purpose |
|---|---|---|
| `<source>_feed_cache.xml` | `FeedService` | Cached RSS XML per podcast source for offline startup |
| `episodes/<episodeId>.mp3` | `DownloadService` | Completed offline podcast audio files (`.part` while downloading) |
| `transcripts/<episodeId>.json` | `TranscriptService` | Persisted word-synced transcript JSON per episode |
| `models/tinyasr/fr/fr-de.tzf` | `TinyAsrModelService` | Downloaded French+German TinyASR model pack |
| `models/tinyasr/fr/silero_vad.onnx` | `TinyAsrModelService` | Downloaded Silero VAD model |
| `books/<bookId>.(epub\|pdf)` | `BookLibraryService` | Imported local EPUB/PDF book files (+ `*_cover.*` for EPUBs) |
| `books.db` | `BookLibraryService` | SQLite library index & fine-grained reading progress |
| `dictionary/fr_immersion_dict.sqlite` | `DictionaryService` | Read-only offline French dictionary (`dict-v2` release) |
| `vocab.db` | `VocabService` | SQLite saved vocabulary vault with context sentences |

### `SharedPreferences` Keys (`lib/services/progress_service.dart`)

| Key Pattern | Type | Description |
|---|---|---|
| `pos_<episodeId>` | `int` | Last playback position in milliseconds |
| `dur_<episodeId>` | `int` | Cached duration in milliseconds |
| `done_<episodeId>` | `bool` | Marked `true` once playback nears completion |
| `last_played_episode_id` | `String` | Drives the Home Hero Resume button |
| `app_theme_mode` | `String` | `'dark'` (Spotify Midnight) or `'light'` (innerFrench Paper Cream) |
| `selected_podcast_id` | `String` | Currently active podcast source ID |
| `custom_podcast_sources_v1` | `String` (JSON) | User-added custom podcast feeds |
| `transcription_engine_v1` | `String` | `'tinyasr'` or `'whisper'` |
| `auto_transcribe_downloads` | `bool` | Queue downloaded episodes for background transcription |
| `whisper_api_url` | `String` | OpenAI/Groq-compatible `/audio/transcriptions` endpoint |
| `whisper_api_model` | `String` | Model ID (default `whisper-large-v3-turbo`) |
| `whisper_api_key` | `String` | Bearer token (optional for local servers) |
| `epub_reader_settings_v1` | `String` (JSON) | Persisted EPUB typography/layout settings |

---

## 4. SQLite Schemas (Books, Dictionary & Vocab)

- **`books.db` (v2):** Stores `id`, `title`, `author`, `format` (`epub`/`pdf`), `file_path`, `cover_path`, `last_chapter_index`, `last_scroll_offset`, `last_block_index`, `last_char_offset`, `chapter_progress`, `last_page`, `total_pages`, `added_at_ms`, and `last_opened_at_ms`.
- **`fr_immersion_dict.sqlite` (v2, read-only):** Downloaded from GitHub Releases (`dict-v2`), decompressed from `.gz`, and queried for `meta`, `entries`, `inflections` + cached `grammar_tags`, and `verbs` + cached Verbiste `templates` (expanded dynamically with `expandVerbTemplate()`). Normalizes French elisions (`l'`, `d'`, `qu'`, etc., preserving `aujourd'hui`).
- **`vocab.db` (v1):** Stores `id`, `term`, `lemma`, `translation`, `context_sentence`, `source_type`, `source_title`, `source_location`, `notes`, and `created_at_ms`. Indexed by `created_at_ms DESC`.
- **Anki Export (`VocabService`):**
  - `.apkg`: builds a temporary Anki `collection.anki2` SQLite DB (`col`, `notes`, `cards`, `revlog`, `graves`) + `media` (`{}`), zipped into `nhook_francais_vocab.apkg`.
  - `.tsv`: UTF-8 `Front\tBack\tTags` with HTML-escaped context sentence, translation, lemma, notes, and source tag.

---

## 5. Live Synced Transcript Engine (`lib/models/transcript.dart`)

### Canonical Storage & Interchange JSON Schema

All 5 transcript paths (paste, file import, TinyASR, Whisper API, and `tools/transcribe_episode.py`) emit this JSON format:

```json
{
  "episodeId": "e01",
  "offsetMs": 0,
  "source": "whisper",
  "segments": [
    {
      "startMs": 10000,
      "endMs": 12400,
      "text": "Bonjour à tous et bienvenue",
      "words": [
        { "word": "Bonjour", "startMs": 10000, "endMs": 10600 },
        { "word": "à",       "startMs": 10600, "endMs": 10800 },
        { "word": "tous",    "startMs": 10800, "endMs": 11300 },
        { "word": "et",      "startMs": 11300, "endMs": 11500 },
        { "word": "bienvenue","startMs": 11500, "endMs": 12400 }
      ]
    }
  ]
}
```

### Key Behaviors
- **Binary Search Lookup (`O(log N)`):** `activeSegmentIndex(pos)` and `activeWordIndex(segIdx, pos)` subtract `offsetMs` from `pos.inMilliseconds` and binary-search `segments` / `words`.
- **Word Synthesis Fallback:** `.srt`, `.vtt`, and segment-only JSON synthesize proportional word timings automatically.
- **Plain-Text Auto-Sync:** Splits pasted French text on sentence boundaries, reserves intro/outro anchors, and assigns proportional timings fine-tunable with `±1s / ±5s` controls.
- **MP3 Frame-Boundary Chunking (`lib/services/mp3_chunker.dart`):** Splits audio larger than `5 MB` (`kDefaultMaxWhisperChunkBytes`) on exact MPEG frame boundaries (stripping stale ID3/Xing/VBRI duration headers) and sums exact per-frame millisecond durations so chunk `2..N` timestamps merge without drift.
- **On-Device TinyASR (`tinyasr_model_service.dart` + `tinyasr_service.dart`):** Android-only bridge downloading `fr-de.tzf.gz` (~32 MB) + `silero_vad.onnx.gz` (~2 MB) from Hugging Face (`TelegramMessenger/TinyASR`), streaming stage progress over `EventChannel`, and returning word timestamps converted via `EpisodeTranscript.fromTinyAsrWordsJson()`.
- **Tap-a-Word Integration:** Both `TranscriptViews` and `EpubReaderPage` render French text with `TappableFrenchText` (`lib/ui/tappable_french_text.dart`), capturing the surrounding sentence and opening `WordLookupSheet`.

---

## 6. Companion Tooling (`tools/`)

- **`tools/transcribe_episode.py`:** Uses `faster-whisper` (CUDA/CPU) to download episodes from `feed.xml`, transcribe in French with `word_timestamps=True`, and emit the canonical JSON above (`--push` copies via `adb shell run-as com.example.innerfrench_player`).
- **`tools/build_french_dict.py`:** Builds the compressed `fr_immersion_dict.sqlite.gz` (`dict-v2`) database consumed by `DictionaryService`.
- **`tools/create_issue.py`:** Validated `gh` CLI wrapper enforcing the repo's standardized GitHub issue templates.
