import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

class InflectionMatch {
  final String lemma;
  final String pos;
  final String grammarTag;

  const InflectionMatch({
    required this.lemma,
    required this.pos,
    required this.grammarTag,
  });
}

class DictionaryLookupResult {
  final String query;
  final String displayWord;
  final String ipa;
  final String pos;
  final String gender;
  final List<String> definitions;
  final List<InflectionMatch> inflections;
  final String? conjugationLemma;
  final List<String> lemmaDefinitions;
  final Map<String, List<String>> conjugationTable;

  const DictionaryLookupResult({
    required this.query,
    required this.displayWord,
    this.ipa = '',
    this.pos = '',
    this.gender = '',
    this.definitions = const [],
    this.inflections = const [],
    this.conjugationLemma,
    this.lemmaDefinitions = const [],
    this.conjugationTable = const {},
  });

  bool get found =>
      definitions.isNotEmpty ||
      inflections.isNotEmpty ||
      conjugationTable.isNotEmpty;

  String get primaryTranslation {
    if (definitions.isNotEmpty) return definitions.take(3).join('; ');
    if (lemmaDefinitions.isNotEmpty) return lemmaDefinitions.take(3).join('; ');
    return '';
  }

  String get primaryLemma {
    if (conjugationLemma != null && conjugationLemma!.isNotEmpty) {
      return conjugationLemma!;
    }
    if (inflections.isNotEmpty) return inflections.first.lemma;
    return '';
  }

  String get primaryGrammarNote {
    if (inflections.isEmpty) return '';
    return inflections
        .take(3)
        .map((m) => '${m.lemma} (${m.grammarTag})')
        .join(' • ');
  }
}

class DictionaryService extends ChangeNotifier {
  static const String defaultDictionaryUrl =
      'https://github.com/rohant02/innerfrench-player/releases/download/dict-v2/fr_immersion_dict.sqlite.gz';
  static const String _dbFileName = 'fr_immersion_dict.sqlite';

  final Dio _dio;
  Database? _db;
  bool _initialized = false;
  bool _isDownloaded = false;
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String? _statusMessage;
  int _entryCount = 0;
  int _verbCount = 0;
  int _fileSizeBytes = 0;
  int _schemaVersion = 1;
  final Map<int, String> _grammarTagsCache = {};
  final Map<int, Map<String, List<String>>> _templatesCache = {};
  CancelToken? _cancelToken;

  DictionaryService({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(minutes: 5),
            ),
          );

  bool get isDownloaded => _isDownloaded;
  bool get isDownloading => _isDownloading;
  double get downloadProgress => _downloadProgress;
  String? get statusMessage => _statusMessage;
  int get entryCount => _entryCount;
  int get verbCount => _verbCount;

  String get formattedSize {
    if (_fileSizeBytes <= 0) return '';
    final mb = _fileSizeBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  Future<File> _dbFile() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}${Platform.pathSeparator}dictionary');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}${Platform.pathSeparator}$_dbFileName');
  }

  Future<void> init() async {
    if (_initialized) return;
    final file = await _dbFile();
    if (await file.exists() && await file.length() > 1024) {
      _fileSizeBytes = await file.length();
      await _openDb(file.path);
    }
    _initialized = true;
    notifyListeners();
  }

  Future<void> _openDb(String path) async {
    await _db?.close();
    _db = await openReadOnlyDatabase(path);
    _isDownloaded = true;
    _schemaVersion = 1;
    _grammarTagsCache.clear();
    _templatesCache.clear();
    try {
      final metaRows = await _db!.query('meta');
      for (final r in metaRows) {
        final k = r['key']?.toString();
        final v = r['value']?.toString() ?? '';
        if (k == 'version') _schemaVersion = int.tryParse(v) ?? 1;
        if (k == 'entry_count') _entryCount = int.tryParse(v) ?? 0;
        if (k == 'verb_count') _verbCount = int.tryParse(v) ?? 0;
      }
      if (_schemaVersion >= 2) {
        final tagRows = await _db!.query('grammar_tags');
        for (final r in tagRows) {
          final id = (r['id'] as num?)?.toInt();
          final tag = r['tag']?.toString();
          if (id != null && tag != null) {
            _grammarTagsCache[id] = tag;
          }
        }
        final tmplRows = await _db!.query('templates');
        for (final r in tmplRows) {
          final id = (r['id'] as num?)?.toInt();
          final table = _decodeConjTable(r['endings_json']?.toString());
          if (id != null && table.isNotEmpty) {
            _templatesCache[id] = table;
          }
        }
      }
    } catch (_) {}
  }

  /// Normalizes a tapped French word token by stripping surrounding punctuation
  /// and common elided prefixes (`l'`, `d'`, `j'`, `qu'`, `s'`, `n'`, `c'`, etc.).
  static String normalizeFrenchToken(String raw) {
    var s = raw.trim().replaceAll('’', "'").toLowerCase();
    // Strip leading/trailing punctuation while keeping internal hyphens & apostrophes
    s = s.replaceAll(RegExp(r"^[^\p{L}]+|[^\p{L}]+$", unicode: true), '');
    const elisions = [
      "jusqu'",
      "lorsqu'",
      "puisqu'",
      "quelqu'",
      "presqu'",
      "aujourd'",
      "qu'",
      "l'",
      "d'",
      "j'",
      "m'",
      "t'",
      "s'",
      "n'",
      "c'",
    ];
    for (final prefix in elisions) {
      if (prefix == "aujourd'") {
        // Keep "aujourd'hui" intact!
        if (s.startsWith("aujourd'hui")) return "aujourd'hui";
        continue;
      }
      if (s.startsWith(prefix) && s.length > prefix.length) {
        s = s.substring(prefix.length);
        break;
      }
    }
    return s.trim();
  }

  Future<void> downloadDictionary({String url = defaultDictionaryUrl}) async {
    await init();
    if (_isDownloading) return;

    _isDownloading = true;
    _downloadProgress = 0.0;
    _statusMessage = 'Downloading offline French dictionary...';
    _cancelToken = CancelToken();
    notifyListeners();

    final targetFile = await _dbFile();
    final gzPath = '${targetFile.path}.gz.part';
    final tempDbPath = '${targetFile.path}.part';

    try {
      await _dio.download(
        url,
        gzPath,
        cancelToken: _cancelToken,
        deleteOnError: true,
        onReceiveProgress: (received, total) {
          if (total > 0) {
            final pct = (received / total).clamp(0.0, 0.92);
            if ((pct - _downloadProgress).abs() >= 0.02) {
              _downloadProgress = pct;
              notifyListeners();
            }
          }
        },
      );

      _downloadProgress = 0.95;
      _statusMessage = 'Decompressing dictionary database...';
      notifyListeners();

      final gzBytes = await File(gzPath).readAsBytes();
      final decoded = const GZipDecoder().decodeBytes(gzBytes);
      await File(tempDbPath).writeAsBytes(decoded, flush: true);

      await _db?.close();
      _db = null;
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await File(tempDbPath).rename(targetFile.path);
      _fileSizeBytes = await targetFile.length();
      await _openDb(targetFile.path);

      _downloadProgress = 1.0;
      _statusMessage =
          'Ready offline (${_entryCount > 0 ? '$_entryCount words' : formattedSize} • $_verbCount verbs).';
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        _statusMessage = 'Download cancelled.';
      } else {
        _statusMessage = 'Download failed: ${e.message ?? e.type.name}';
      }
    } catch (e) {
      _statusMessage = 'Dictionary setup failed: $e';
    } finally {
      _isDownloading = false;
      _cancelToken = null;
      for (final p in [gzPath, tempDbPath]) {
        try {
          final f = File(p);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      notifyListeners();
    }
  }

  void cancelDownload() {
    _cancelToken?.cancel('Cancelled by user');
  }

  Future<void> deleteDictionary() async {
    await init();
    await _db?.close();
    _db = null;
    final file = await _dbFile();
    if (await file.exists()) {
      await file.delete();
    }
    _isDownloaded = false;
    _entryCount = 0;
    _verbCount = 0;
    _fileSizeBytes = 0;
    _schemaVersion = 1;
    _grammarTagsCache.clear();
    _templatesCache.clear();
    _statusMessage = null;
    notifyListeners();
  }

  Future<DictionaryLookupResult> lookupWord(String rawToken) async {
    await init();
    final query = normalizeFrenchToken(rawToken);
    if (query.isEmpty || _db == null) {
      return DictionaryLookupResult(
        query: query.isNotEmpty ? query : rawToken.trim(),
        displayWord: rawToken.trim(),
      );
    }

    final db = _db!;
    Map<String, Object?>? entryRow = await _findEntry(db, query);
    final inflections = await _findInflections(db, query);

    // Simple plural / feminine fallback if direct lookup missed
    if (entryRow == null && inflections.isEmpty) {
      for (final candidate in _morphologicalFallbacks(query)) {
        entryRow = await _findEntry(db, candidate);
        if (entryRow != null) break;
      }
    }

    // Load conjugation table if the word is an infinitive or matched a verb lemma
    String? conjLemma;
    Map<String, List<String>> conjTable = const {};
    List<String> lemmaDefs = const [];

    final directConj = await _findConjugationTable(db, query);
    if (directConj.isNotEmpty) {
      conjLemma = query;
      conjTable = directConj;
    } else if (inflections.isNotEmpty) {
      conjLemma = inflections.first.lemma;
      conjTable = await _findConjugationTable(db, conjLemma);
      final lemmaEntry = await _findEntry(db, conjLemma);
      if (lemmaEntry != null) {
        lemmaDefs = _extractDefs(lemmaEntry);
      }
    }

    final defs = entryRow != null ? _extractDefs(entryRow) : const <String>[];
    final rawDisplay = entryRow?['display_word']?.toString() ?? '';

    return DictionaryLookupResult(
      query: query,
      displayWord: rawDisplay.isNotEmpty ? rawDisplay : query,
      ipa: entryRow?['ipa']?.toString() ?? '',
      pos:
          entryRow?['pos']?.toString() ??
          (inflections.isNotEmpty ? 'verb' : ''),
      gender: entryRow?['gender']?.toString() ?? '',
      definitions: defs,
      inflections: inflections,
      conjugationLemma: conjLemma,
      lemmaDefinitions: lemmaDefs,
      conjugationTable: conjTable,
    );
  }

  Future<List<InflectionMatch>> _findInflections(
    Database db,
    String query,
  ) async {
    if (_schemaVersion >= 2) {
      final rows = await db.query(
        'inflections',
        where: 'form = ?',
        whereArgs: [query],
        limit: 12,
      );
      return rows.map((r) {
        final tid = (r['tag_id'] as num?)?.toInt() ?? 0;
        final tag = _grammarTagsCache[tid] ?? '';
        return InflectionMatch(
          lemma: (r['lemma'] ?? '').toString(),
          pos: 'verb',
          grammarTag: tag,
        );
      }).toList();
    }

    final inflRows = await db.query(
      'inflections',
      where: 'form = ?',
      whereArgs: [query],
      limit: 12,
    );
    return inflRows
        .map(
          (r) => InflectionMatch(
            lemma: (r['lemma'] ?? '').toString(),
            pos: (r['pos'] ?? 'verb').toString(),
            grammarTag: (r['grammar_tag'] ?? '').toString(),
          ),
        )
        .toList();
  }

  Future<Map<String, List<String>>> _findConjugationTable(
    Database db,
    String lemma,
  ) async {
    if (_schemaVersion >= 2) {
      final rows = await db.query(
        'verbs',
        where: 'lemma = ?',
        whereArgs: [lemma],
        limit: 1,
      );
      if (rows.isEmpty) return const {};
      final stem = (rows.first['stem'] ?? '').toString();
      final templateId = (rows.first['template_id'] as num?)?.toInt() ?? 0;
      final endings = _templatesCache[templateId];
      if (endings == null) return const {};
      return expandVerbTemplate(stem, endings);
    }

    final rows = await db.query(
      'conjugations',
      where: 'lemma = ?',
      whereArgs: [lemma],
      limit: 1,
    );
    if (rows.isEmpty) return const {};
    return _decodeConjTable(rows.first['table_json']?.toString());
  }

  /// Expands a compact Verbiste template (tense -> endings) using [stem].
  static Map<String, List<String>> expandVerbTemplate(
    String stem,
    Map<String, List<String>> endingsByTense,
  ) {
    final out = <String, List<String>>{};
    endingsByTense.forEach((tense, endings) {
      out[tense] = endings
          .map((ending) => ending == '—' ? '—' : '$stem$ending')
          .toList();
    });
    return out;
  }

  static List<String> _extractDefs(Map<String, Object?> row) {
    if (row.containsKey('defs')) {
      final raw = row['defs']?.toString() ?? '';
      if (raw.isEmpty) return const [];
      return raw
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return _decodeDefs(row['definitions_json']?.toString());
  }

  static Future<Map<String, Object?>?> _findEntry(
    Database db,
    String key,
  ) async {
    final rows = await db.query(
      'entries',
      where: 'word = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first : null;
  }

  static List<String> _morphologicalFallbacks(String word) {
    final out = <String>[];
    if (word.endsWith('aux') && word.length > 4) {
      out.add('${word.substring(0, word.length - 3)}al');
    }
    if (word.endsWith('es') && word.length > 3) {
      out.add(word.substring(0, word.length - 2));
      out.add(word.substring(0, word.length - 1));
    } else if ((word.endsWith('s') || word.endsWith('x')) && word.length > 2) {
      out.add(word.substring(0, word.length - 1));
    }
    if (word.endsWith('e') && word.length > 3) {
      out.add(word.substring(0, word.length - 1));
    }
    return out;
  }

  static List<String> _decodeDefs(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return const [];
  }

  static Map<String, List<String>> _decodeConjTable(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final out = <String, List<String>>{};
        decoded.forEach((k, v) {
          if (v is List) {
            out[k.toString()] = v.map((e) => e.toString()).toList();
          }
        });
        return out;
      }
    } catch (_) {}
    return const {};
  }
}
