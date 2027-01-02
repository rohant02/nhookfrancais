import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Manages on-demand download, gzip extraction, integrity checks, and deletion
/// for the Telegram TinyASR French model pack (`fr-de.tzf` + `silero_vad.onnx`).
class TinyAsrModelService extends ChangeNotifier {
  static const String asrModelUrl =
      'https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/fr-de.tzf.gz';
  static const String vadModelUrl =
      'https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/silero_vad.onnx.gz';

  static const String asrFileName = 'fr-de.tzf';
  static const String vadFileName = 'silero_vad.onnx';

  // Minimum sanity sizes after gunzip (protects against truncated downloads).
  static const int _minAsrBytes = 10 * 1024 * 1024;
  static const int _minVadBytes = 100 * 1024;

  final Dio _dio = Dio();
  Directory? _modelDir;
  CancelToken? _cancelToken;

  bool _initialized = false;
  bool _isDownloaded = false;
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  int _storageSizeBytes = 0;
  String? _statusMessage;
  String? _errorMessage;

  bool get isDownloaded => _isDownloaded;
  bool get isDownloading => _isDownloading;
  double get downloadProgress => _downloadProgress;
  int get storageSizeBytes => _storageSizeBytes;
  String? get statusMessage => _statusMessage;
  String? get errorMessage => _errorMessage;

  String get asrPath =>
      '${_modelDir!.path}${Platform.pathSeparator}$asrFileName';
  String get vadPath =>
      '${_modelDir!.path}${Platform.pathSeparator}$vadFileName';

  String get storageSizeLabel {
    if (_storageSizeBytes <= 0) return '0 MB';
    return '${(_storageSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> init() async {
    if (_initialized) return;
    final docs = await getApplicationDocumentsDirectory();
    _modelDir = Directory(
      '${docs.path}${Platform.pathSeparator}models${Platform.pathSeparator}tinyasr${Platform.pathSeparator}fr',
    );
    await _refreshState();
    _initialized = true;
    notifyListeners();
  }

  Future<void> _refreshState() async {
    final dir = _modelDir;
    if (dir == null || !await dir.exists()) {
      _isDownloaded = false;
      _storageSizeBytes = 0;
      return;
    }
    final asr = File(asrPath);
    final vad = File(vadPath);
    final asrOk = await asr.exists() && await asr.length() >= _minAsrBytes;
    final vadOk = await vad.exists() && await vad.length() >= _minVadBytes;
    _isDownloaded = asrOk && vadOk;
    if (_isDownloaded) {
      _storageSizeBytes = await asr.length() + await vad.length();
    } else {
      _storageSizeBytes = 0;
    }
  }

  Future<bool> downloadModel() async {
    await init();
    if (_isDownloading) return false;

    final dir = _modelDir!;
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    _isDownloading = true;
    _downloadProgress = 0.0;
    _errorMessage = null;
    _statusMessage = 'Downloading Silero VAD...';
    final token = CancelToken();
    _cancelToken = token;
    notifyListeners();

    final vadGz = File('${dir.path}${Platform.pathSeparator}$vadFileName.gz');
    final asrGz = File('${dir.path}${Platform.pathSeparator}$asrFileName.gz');

    try {
      // 1. Download Silero VAD (~2 MB compressed)
      await _dio.download(
        vadModelUrl,
        vadGz.path,
        cancelToken: token,
        onReceiveProgress: (received, total) {
          if (total > 0) {
            _downloadProgress = (received / total) * 0.08;
            notifyListeners();
          }
        },
      );
      _statusMessage = 'Extracting Silero VAD...';
      notifyListeners();
      await _gunzipFile(vadGz, File(vadPath));
      if (await vadGz.exists()) await vadGz.delete();

      // 2. Download French+German TinyASR pack (~32 MB compressed)
      _statusMessage = 'Downloading French TinyASR model (~32 MB)...';
      notifyListeners();
      await _dio.download(
        asrModelUrl,
        asrGz.path,
        cancelToken: token,
        onReceiveProgress: (received, total) {
          if (total > 0) {
            _downloadProgress = 0.08 + (received / total) * 0.84;
            notifyListeners();
          }
        },
      );

      _statusMessage = 'Extracting model pack...';
      _downloadProgress = 0.94;
      notifyListeners();
      await _gunzipFile(asrGz, File(asrPath));
      if (await asrGz.exists()) await asrGz.delete();

      await _refreshState();
      if (!_isDownloaded) {
        throw const FormatException(
          'Downloaded TinyASR model files appear incomplete.',
        );
      }

      _downloadProgress = 1.0;
      _statusMessage = 'French TinyASR ready offline ($storageSizeLabel).';
      _isDownloading = false;
      _cancelToken = null;
      notifyListeners();
      return true;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        _statusMessage = 'Download cancelled.';
        _errorMessage = null;
      } else {
        _errorMessage = 'Download failed: ${e.message ?? e.type.name}';
        _statusMessage = null;
      }
      _isDownloading = false;
      _cancelToken = null;
      notifyListeners();
      return false;
    } catch (e) {
      _errorMessage = 'Setup failed: $e';
      _statusMessage = null;
      _isDownloading = false;
      _cancelToken = null;
      notifyListeners();
      return false;
    } finally {
      for (final tmp in [vadGz, asrGz]) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
    }
  }

  void cancelDownload() {
    _cancelToken?.cancel('Cancelled by user');
  }

  Future<void> deleteModel() async {
    await init();
    final dir = _modelDir;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
    _isDownloaded = false;
    _storageSizeBytes = 0;
    _downloadProgress = 0.0;
    _statusMessage = null;
    _errorMessage = null;
    notifyListeners();
  }

  Future<void> _gunzipFile(File inputGz, File outputFile) async {
    final tempOut = File('${outputFile.path}.tmp');
    final inputStream = inputGz.openRead().transform(gzip.decoder);
    final sink = tempOut.openWrite();
    try {
      await sink.addStream(inputStream);
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (await outputFile.exists()) {
      await outputFile.delete();
    }
    await tempOut.rename(outputFile.path);
  }
}
