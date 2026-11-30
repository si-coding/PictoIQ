import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/core/video/reel_error_message.dart';

void main() {
  test('known reel errors give a message with a way forward', () {
    expect(
      reelErrorMessage(PlatformException(code: 'audio_too_large')),
      contains('50 MB'),
    );
    expect(
      reelErrorMessage(PlatformException(code: 'reel_creation_failed')),
      contains('fewer or smaller photos'),
    );
    expect(
      reelErrorMessage(StateError('Not all selected photos could be read.')),
      contains('scan again'),
    );
  });

  test('unknown errors never show technical text', () {
    final message = reelErrorMessage(
      PlatformException(code: 'weird', message: 'java.lang.NullPointerException'),
    );
    expect(message, isNot(contains('NullPointer')));
    expect(message, contains('try again'));
    expect(reelErrorMessage(Exception('boom')), isNot(contains('boom')));
  });

  test('audio picking has its own fallback', () {
    expect(audioPickErrorMessage(Exception('x')), contains('audio'));
  });
}
