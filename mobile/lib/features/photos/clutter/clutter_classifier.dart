import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart'
    show FolderScanPhoto;
import 'package:pictoiq_mobile/shared/photo_content.dart';
import 'package:pictoiq_mobile/shared/shot_ranking.dart' show FaceSignals;

/// Why a photo is probably clutter. Every photo gets at most one reason, the
/// first that applies in the order of [ClutterKind.values].
enum ClutterKind {
  screenshot('Screenshots', 'Pictures of your screen, not of life.'),
  document('Documents & receipts', 'Pages of text, receipts, notes and forms.'),
  screenOrObject(
    'Screens & objects',
    'Photos of a slide, a screen or an object, not of people or places.',
  ),
  blank('Blank or very dark', 'Black or white frames, pocket shots.'),
  unclearPeople(
    'Unclear people photos',
    'A person is in the photo, but their face is soft or out of focus.',
  ),
  blurry('Blurry', 'Soft all over, so nothing in focus.'),
  small('Tiny images', 'Very low resolution, such as forwards and stickers.');

  const ClutterKind(this.title, this.description);

  final String title;
  final String description;
}

/// How strictly a photo must be soft to count as blurry.
enum ClutterBlur {
  relaxed('Relaxed', 'Only photos that are very soft.', 8),
  balanced('Balanced', 'Photos that are soft all over.', 15),
  strict('Strict', 'Also slightly soft photos. May include some plain scenes.', 30);

  const ClutterBlur(this.label, this.description, this.sharpness);

  final String label;
  final String description;

  /// Sharpness below this counts as blurry (see `ImageSignals.sharpness`).
  final double sharpness;
}

/// One photo that looks like clutter, and why.
class ClutterItem {
  const ClutterItem({required this.photo, required this.kind});

  final FolderScanPhoto photo;
  final ClutterKind kind;
}

/// Tunable limits. Measured on the photo at analysis size, so they are the
/// same for every photo. They are cautious on purpose: the person always sees
/// the photos and confirms before anything is deleted.
class ClutterThresholds {
  const ClutterThresholds({
    this.blurrySharpness = 15,
    this.darkMeanLuma = 30,
    this.darkShadowShare = 0.6,
    this.smallMegapixels = 0.25,
    this.unclearFaceSharpness = 3,
    this.unclearFaceRatio = 0.08,
    this.unclearFrameSharpness = 60,
    this.crowdFaces = 2,
  });

  /// A photo with this many detected faces (even small, far ones) is a photo
  /// of people, such as a party or a group in a room, and is never called a
  /// "screen or object" because tables and furniture also show in it.
  final int crowdFaces;

  /// A person's face sharper than this is never called unclear (see
  /// `FaceSignals.faceSharpness`), and one softer than this always is.
  final double unclearFaceSharpness;

  /// A face this much softer than the rest of the picture (and the picture
  /// itself in focus, see [unclearFrameSharpness]) means the focus landed
  /// behind the person.
  final double unclearFaceRatio;
  final double unclearFrameSharpness;

  /// Sharpness (see `ImageSignals.sharpness`) below this counts as blurry.
  final double blurrySharpness;

  /// Average brightness below this, together with [darkShadowShare] of almost
  /// black pixels, counts as a dark frame.
  final double darkMeanLuma;
  final double darkShadowShare;

  /// Images below this many megapixels are tiny.
  final double smallMegapixels;
}

/// Words in a file name or folder that mark a screenshot or screen recording
/// frame, across the usual Android makers.
final _screenshotWords = RegExp(
  r'screen[\s_\-]?shot|screen[\s_\-]?cap|screen[\s_\-]?record|screenshots',
  caseSensitive: false,
);

/// True when the file name or its folder says it is a screenshot.
bool looksLikeScreenshot(String name, String relativePath) =>
    _screenshotWords.hasMatch(name) || _screenshotWords.hasMatch(relativePath);

/// True when a person is clearly the subject of the photo but their face is
/// soft: either soft in absolute terms, or much softer than a picture that is
/// otherwise in focus (the camera focused on the background). Small, distant
/// faces are not judged, because a face of a few pixels is always soft.
bool isUnclearPerson(
  FaceSignals? faces, [
  ClutterThresholds thresholds = const ClutterThresholds(),
]) {
  return faces != null &&
      faces.isUnclearSubject(
        minSharpness: thresholds.unclearFaceSharpness,
        ratio: thresholds.unclearFaceRatio,
        minFrameSharpness: thresholds.unclearFrameSharpness,
      );
}

/// The reason [photo] is clutter, or null when it is a normal photo.
///
/// A photo with faces in it is never called a document, blurry or tiny: those
/// signals misfire on portraits, and people are what the app is for.
ClutterKind? clutterKindOf(
  FolderScanPhoto photo, {
  ClutterThresholds thresholds = const ClutterThresholds(),
}) {
  if (looksLikeScreenshot(photo.name, photo.relativePath)) {
    return ClutterKind.screenshot;
  }
  final features = photo.features;
  if (features == null) return null;
  final signals = features.signals;
  final hasFaces = (features.faces?.count ?? 0) > 0;
  if (photo.isDocumentLike) return ClutterKind.document;
  final faces = features.faces;
  // Two or more faces, however small, mean people are in the photo: a party or
  // a group in a decorated room has strong "table" and "furniture" labels, but
  // it is not a photo of an object. One small face can still be a presenter far
  // across a hall behind a slide, so that case is still judged by the labels.
  final isCrowd = (faces?.count ?? 0) >= thresholds.crowdFaces;
  if (!isCrowd &&
      !isPeopleOrScenery(
        faceCount: faces == null
            ? null
            : (faces.hasProminentFace ? faces.count : 0),
        labels: features.labels,
      )) {
    return ClutterKind.screenOrObject;
  }
  if (signals.isBlank ||
      (signals.meanLuma < thresholds.darkMeanLuma &&
          signals.shadowClip > thresholds.darkShadowShare)) {
    return ClutterKind.blank;
  }
  if (hasFaces) {
    return isUnclearPerson(faces, thresholds) ? ClutterKind.unclearPeople : null;
  }
  if (signals.sharpness < thresholds.blurrySharpness) return ClutterKind.blurry;
  if (features.megapixels > 0 &&
      features.megapixels < thresholds.smallMegapixels) {
    return ClutterKind.small;
  }
  return null;
}

/// Every photo in [photos] that looks like clutter, biggest files first within
/// each kind so the most space is at the top.
///
/// Kinds in [leaveOut] are not looked for: a photo whose first reason is one
/// of them is simply not listed.
List<ClutterItem> findClutter(
  Iterable<FolderScanPhoto> photos, {
  ClutterThresholds thresholds = const ClutterThresholds(),
  Set<ClutterKind> leaveOut = const {},
}) {
  final items = <ClutterItem>[];
  for (final photo in photos) {
    // A photo the person starred is never suggested as clutter.
    if (photo.isFavorite) continue;
    final kind = clutterKindOf(photo, thresholds: thresholds);
    if (kind == null || leaveOut.contains(kind)) continue;
    items.add(ClutterItem(photo: photo, kind: kind));
  }
  items.sort((a, b) {
    final byKind = a.kind.index.compareTo(b.kind.index);
    if (byKind != 0) return byKind;
    final bySize = b.photo.size.compareTo(a.photo.size);
    return bySize != 0
        ? bySize
        : a.photo.relativePath.compareTo(b.photo.relativePath);
  });
  return items;
}
