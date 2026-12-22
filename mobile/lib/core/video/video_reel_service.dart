import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The built-in music a reel starts with (an original tune made for PictoIQ).
const defaultReelMusicAsset = 'assets/music/happy.mp3';

class VideoReelService {
  static const _channel = MethodChannel('com.pictoiq.app/video_reel');
  static const _progressChannel = EventChannel(
    'com.pictoiq.app/video_reel/progress',
  );

  Stream<double> get progress => _progressChannel.receiveBroadcastStream().map(
    (event) => (event as num).toDouble(),
  );

  Future<void> cancelReelCreation() =>
      _channel.invokeMethod<void>('cancelBestMomentsReel');

  Future<String?> pickAudio() => _channel.invokeMethod<String>('pickReelAudio');

  Future<void> discardAudio(String path) =>
      _channel.invokeMethod<void>('discardReelAudio', {'audioPath': path});

  /// Copies the built-in happy music to a temporary file the reel encoder can
  /// read and returns its path. It is removed with [discardAudio], like a
  /// chosen file.
  Future<String> prepareDefaultAudio() async {
    final data = await rootBundle.load(defaultReelMusicAsset);
    final directory = await getTemporaryDirectory();
    // Named like the copies of audio files the person picks (no extension),
    // so the reel encoder treats both the same way.
    final file = File(
      p.join(
        directory.path,
        'pictoiq_reel_audio_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await file.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return file.path;
  }

  /// Copies a finished reel into the phone's gallery (Movies/PictoIQ) and
  /// returns a short message saying where it went.
  Future<String> saveToDevice(String reelPath) async {
    final message = await _channel.invokeMethod<String>('saveReelToDevice', {
      'path': reelPath,
    });
    return message ?? 'Saved to Movies/PictoIQ.';
  }

  Future<String> createReel(
    List<String> imagePaths, {
    String? audioPath,
    required int secondsPerPhoto,
    required int transitionMillis,
    String title = '',
    required String titleStyle,
    bool Function()? isCancellationRequested,
    void Function()? onNativeCreationStarted,
  }) async {
    if (imagePaths.isEmpty) {
      throw ArgumentError.value(imagePaths, 'imagePaths', 'Must not be empty.');
    }

    final directory = await getTemporaryDirectory();
    await _deleteOldReels(directory);
    final outputPath = p.join(
      directory.path,
      'pictoiq_best_moments_${DateTime.now().microsecondsSinceEpoch}.mp4',
    );
    if (isCancellationRequested?.call() ?? false) {
      throw const ReelCreationCancelledException();
    }
    onNativeCreationStarted?.call();
    final String? resultPath;
    try {
      resultPath = await _channel.invokeMethod<String>(
        'createBestMomentsReel',
        {
          'imagePaths': imagePaths,
          'outputPath': outputPath,
          'audioPath': audioPath,
          'secondsPerPhoto': secondsPerPhoto,
          'transitionMillis': transitionMillis,
          'title': title,
          'titleStyle': titleStyle,
        },
      );
    } on PlatformException catch (error) {
      if (error.code == 'reel_creation_cancelled') {
        throw const ReelCreationCancelledException();
      }
      rethrow;
    }
    if (resultPath == null) {
      throw StateError('The video encoder did not return an output file.');
    }

    final output = File(resultPath);
    if (!await output.exists() || await output.length() == 0) {
      throw StateError('The video encoder did not create a usable reel.');
    }
    return resultPath;
  }
}

/// Removes reels left over from earlier runs. Each reel is only needed until
/// it has been shared, so they must not pile up in the cache.
Future<void> _deleteOldReels(Directory directory) async {
  try {
    if (!await directory.exists()) return;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('pictoiq_best_moments_') &&
          name.endsWith('.mp4')) {
        try {
          await entity.delete();
        } catch (_) {
          // A reel that is still open elsewhere is left for next time.
        }
      }
    }
  } catch (_) {
    // Cleaning up is best effort; creating the reel does not depend on it.
  }
}

class ReelCreationCancelledException implements Exception {
  const ReelCreationCancelledException();
}
