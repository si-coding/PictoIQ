import 'package:flutter/services.dart' show PlatformException;

/// A plain-language message for something that went wrong while choosing
/// audio or making a reel, with what the person can do about it. The raw
/// error is only ever logged, never shown.
String reelErrorMessage(Object error) {
  if (error is PlatformException) {
    switch (error.code) {
      case 'audio_too_large':
        return 'That audio file is too big (over 50 MB). Choose a shorter or smaller audio file.';
      case 'audio_file_unavailable':
        return 'PictoIQ could not read that audio file. Pick it again, or choose a file stored on this phone.';
      case 'picker_busy':
        return 'The audio picker is already open.';
      case 'audio_picker_failed':
      case 'activity_closed':
        return 'The audio picker could not open. Please try again.';
      case 'reel_creation_failed':
        return 'The reel could not be made. Try fewer or smaller photos, make sure the phone has some free storage, or remove the audio and try again.';
      case 'invalid_arguments':
        return 'The reel settings are not valid. Check the time per photo and title, then try again.';
    }
  }
  if (error is StateError &&
      error.message.contains('photos could be read')) {
    return 'Some of the selected photos could not be read. They may have been moved or deleted. Go back, scan again and pick the photos once more.';
  }
  return 'Could not create the reel. Please try again. If it keeps failing, restart PictoIQ and choose fewer photos.';
}

/// Message for a failed audio pick (same rules, different fallback).
String audioPickErrorMessage(Object error) {
  if (error is PlatformException) return reelErrorMessage(error);
  return 'Could not select an audio file. Please try again.';
}
