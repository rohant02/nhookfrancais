import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/transcript.dart';

class TinyAsrProgressEvent {
  final String episodeId;
  final String
  stage; // 'decoding', 'loading', 'transcribing', 'done', 'cancelled', 'error'
  final double progress; // 0.0..1.0
  final double positionSec;
  final String? message;

  const TinyAsrProgressEvent({
    required this.episodeId,
    required this.stage,
    required this.progress,
    this.positionSec = 0.0,
    this.message,
  });

  factory TinyAsrProgressEvent.fromMap(Map<dynamic, dynamic> map) =>
      TinyAsrProgressEvent(
        episodeId: (map['episodeId'] ?? '').toString(),
        stage: (map['stage'] ?? 'transcribing').toString(),
        progress: ((map['progress'] as num?)?.toDouble() ?? 0.0).clamp(
          0.0,
          1.0,
        ),
        positionSec: (map['positionSec'] as num?)?.toDouble() ?? 0.0,
        message: map['message']?.toString(),
      );
}

/// Dart bridge to the native Android TinyASR `MethodChannel` + `EventChannel`.
class TinyAsrService {
  static const MethodChannel _method = MethodChannel(
    'com.example.innerfrench_player/tinyasr',
  );
  static const EventChannel _events = EventChannel(
    'com.example.innerfrench_player/tinyasr_events',
  );

  Stream<TinyAsrProgressEvent>? _eventStream;

  Stream<TinyAsrProgressEvent> get progressStream {
    _eventStream ??= _events
        .receiveBroadcastStream()
        .where((e) => e is Map)
        .map((e) => TinyAsrProgressEvent.fromMap(e as Map));
    return _eventStream!;
  }

  Future<bool> isNativeAvailable() async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _method.invokeMethod<bool>('isAvailable');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<EpisodeTranscript> transcribeFile({
    required String episodeId,
    required String mp3Path,
    required String asrModelPath,
    required String vadModelPath,
    String lang = 'fr',
    int beam = 0,
    void Function(TinyAsrProgressEvent event)? onProgress,
  }) async {
    StreamSubscription<TinyAsrProgressEvent>? sub;
    if (onProgress != null && Platform.isAndroid) {
      sub = progressStream.listen((event) {
        if (event.episodeId == episodeId) {
          onProgress(event);
        }
      });
    }

    try {
      final rawWordsJson = await _method.invokeMethod<String>(
        'transcribeFile',
        {
          'episodeId': episodeId,
          'mp3Path': mp3Path,
          'asrModelPath': asrModelPath,
          'vadModelPath': vadModelPath,
          'lang': lang,
          'beam': beam,
        },
      );
      if (rawWordsJson == null || rawWordsJson.isEmpty) {
        throw const FormatException('TinyASR returned an empty transcript.');
      }
      final transcript = EpisodeTranscript.fromTinyAsrWordsJson(
        episodeId,
        rawWordsJson,
      );
      if (transcript.isEmpty) {
        throw const FormatException(
          'TinyASR detected no spoken words in audio.',
        );
      }
      return transcript;
    } finally {
      await sub?.cancel();
    }
  }

  Future<void> cancel(String episodeId) async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('cancel', {'episodeId': episodeId});
    } catch (_) {}
  }

  /// Helper for tests or diagnostics to encode a raw TinyASR word array.
  static String encodeWordsForTest(List<Map<String, dynamic>> words) =>
      jsonEncode(words);
}
