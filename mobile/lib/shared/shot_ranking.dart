import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'package:pictoiq_mobile/core/media/image_processing.dart' show resizeLongestEdge;
import 'package:pictoiq_mobile/shared/photo_content.dart';

/// Longest edge, in pixels, that sharpness and exposure are measured at. The
/// same size is used for every photo, so scores are comparable.
const _measureEdge = 512;

/// Pixel-level measurements of one photo.
class ImageSignals {
  const ImageSignals({
    required this.sharpness,
    required this.meanLuma,
    required this.highlightClip,
    required this.shadowClip,
  });

  /// Nothing measured; used when a photo has no analysis data.
  static const unknown = ImageSignals(
    sharpness: 0,
    meanLuma: 128,
    highlightClip: 0,
    shadowClip: 0,
  );

  /// Laplacian variance of the sharpest quarter of the frame at
  /// [_measureEdge] pixels (so a blurred portrait-mode background does not
  /// count against a crisp subject). Only meaningful when compared with
  /// other photos of the same scene: higher means sharper.
  final double sharpness;

  /// Average brightness, 0 (black) to 255 (white).
  final double meanLuma;

  /// Share of pixels that are almost white (0-1).
  final double highlightClip;

  /// Share of pixels that are almost black (0-1).
  final double shadowClip;

  /// A frame that is almost all black or all white (a pocket shot, a lens
  /// cap, a blown-out frame). Never worth keeping or showing as a best photo.
  bool get isBlank =>
      (meanLuma < 20 && shadowClip > 0.85) ||
      (meanLuma > 238 && highlightClip > 0.85);

  /// 0-100. Penalises a mean brightness far from mid-grey and large areas of
  /// pure white or pure black. Highlights count against a photo more than
  /// shadows because blown highlights cannot be recovered.
  double get exposureScore {
    final tonal = 100 - math.min(60, (meanLuma - 120).abs() * 0.8);
    final clipPenalty = math.min(
      40,
      highlightClip * 100 * 4 + shadowClip * 100 * 1.5,
    );
    return (tonal - clipPenalty).clamp(0, 100).toDouble();
  }
}

/// Measures sharpness and exposure of [image] at a fixed working size.
ImageSignals measureImage(img.Image image) {
  final small = resizeLongestEdge(image, _measureEdge);
  final width = small.width;
  final height = small.height;
  final count = width * height;
  if (count == 0) return ImageSignals.unknown;

  final luma = Float64List(count);
  var sum = 0.0;
  var highlights = 0;
  var shadows = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final value = small.getPixel(x, y).luminanceNormalized * 255;
      luma[y * width + x] = value.toDouble();
      sum += value;
      if (value >= 250) highlights++;
      if (value <= 5) shadows++;
    }
  }

  // Sharpness is the Laplacian variance of the sharpest quarter of a grid of
  // tiles, not of the whole frame. Portrait mode and shallow depth of field
  // blur the background on purpose, and the whole-frame figure would call
  // such a photo soft even though its subject is crisp. A photo that is soft
  // everywhere still scores low, because every tile is soft.
  var variance = 0.0;
  if (width >= 3 && height >= 3) {
    final grid = math.max(1, math.min(6, math.min(width, height) ~/ 16));
    final tiles = <double>[];
    for (var ty = 0; ty < grid; ty++) {
      for (var tx = 0; tx < grid; tx++) {
        final x0 = math.max(1, tx * width ~/ grid);
        final x1 = math.min(width - 1, (tx + 1) * width ~/ grid);
        final y0 = math.max(1, ty * height ~/ grid);
        final y1 = math.min(height - 1, (ty + 1) * height ~/ grid);
        if (x1 <= x0 || y1 <= y0) continue;
        var lapSum = 0.0;
        var lapSquares = 0.0;
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            final i = y * width + x;
            final laplacian =
                luma[i - width] +
                luma[i + width] +
                luma[i - 1] +
                luma[i + 1] -
                4 * luma[i];
            lapSum += laplacian;
            lapSquares += laplacian * laplacian;
          }
        }
        final samples = (x1 - x0) * (y1 - y0);
        final mean = lapSum / samples;
        tiles.add(math.max(0.0, lapSquares / samples - mean * mean));
      }
    }
    if (tiles.isNotEmpty) {
      tiles.sort((a, b) => b.compareTo(a));
      final keep = math.max(1, (tiles.length / 4).ceil());
      var total = 0.0;
      for (var i = 0; i < keep; i++) {
        total += tiles[i];
      }
      variance = total / keep;
    }
  }

  return ImageSignals(
    sharpness: variance,
    meanLuma: sum / count,
    highlightClip: highlights / count,
    shadowClip: shadows / count,
  );
}

/// Sharpness (Laplacian variance) of the pixels of an RGBA bitmap between
/// [left], [top] and [right], [bottom]. Only meaningful when compared with
/// values measured on bitmaps of the same size. [step] samples every few
/// pixels, to keep large regions cheap. Null when the region is too small.
double? regionSharpness(
  Uint8List rgba,
  int width,
  int height,
  int left,
  int top,
  int right,
  int bottom, {
  int step = 1,
}) {
  final x0 = math.max(1, left);
  final y0 = math.max(1, top);
  final x1 = math.min(width - 1, right);
  final y1 = math.min(height - 1, bottom);
  if (x1 - x0 < 8 || y1 - y0 < 8) return null;
  if (rgba.length < width * height * 4) return null;
  final stride = math.max(1, step);
  double luma(int x, int y) {
    final i = (y * width + x) * 4;
    return 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
  }

  var sum = 0.0;
  var squares = 0.0;
  var samples = 0;
  for (var y = y0; y < y1; y += stride) {
    for (var x = x0; x < x1; x += stride) {
      final laplacian =
          luma(x, y - 1) +
          luma(x, y + 1) +
          luma(x - 1, y) +
          luma(x + 1, y) -
          4 * luma(x, y);
      sum += laplacian;
      squares += laplacian * laplacian;
      samples++;
    }
  }
  if (samples == 0) return null;
  final mean = sum / samples;
  return math.max(0.0, squares / samples - mean * mean);
}

/// What face detection found in one photo.
class FaceSignals {
  const FaceSignals({
    required this.count,
    required this.eyesOpenMin,
    required this.smileAverage,
    this.edgeCutoff = false,
    this.sunglassesCount = 0,
    this.lookingAwayMax,
    this.lookingAwayCount = 0,
    this.subjectColors,
    this.personColors,
    this.mainCount,
    this.mainColors,
    this.largestFaceArea,
    this.faceSharpness,
    this.frameSharpness,
  });

  static const none = FaceSignals(
    count: 0,
    eyesOpenMin: null,
    smileAverage: null,
  );

  final int count;

  /// Lowest eye-open probability (0-1) over all faces and both eyes, so one
  /// blinking or winking person is enough to lower it. Null when unknown.
  final double? eyesOpenMin;

  /// Average smile probability (0-1) over the faces that report one.
  final double? smileAverage;

  /// How many faces wear dark sunglasses. Their eye-open readings are left out
  /// of [eyesOpenMin] (the detector cannot see through the lenses), and the
  /// ranking does not mark them as blinking.
  final int sunglassesCount;

  /// True when at least one face wears sunglasses.
  bool get hasSunglasses => sunglassesCount > 0;

  /// True when a face touches or runs past the edge of the picture, which
  /// usually means someone's head is cut off.
  final bool edgeCutoff;

  /// Largest head turn away from the camera, in degrees, over all faces
  /// (0 = facing the camera). Null when unknown.
  final double? lookingAwayMax;

  /// How many faces are turned away from the camera by more than
  /// [faceTurnedAwayDegrees]. Faces whose angle is unknown are not counted.
  final int lookingAwayCount;

  /// Colours below the largest face (clothing), used only to keep photos of
  /// differently dressed people out of one group. Null when not measured.
  final List<double>? subjectColors;

  /// Clothing colours of up to the four largest faces, largest first, so a
  /// group can require the same people in the same clothes. Null when not
  /// measured.
  final List<List<double>>? personColors;

  /// How many of the faces are the people the photo is about: not a tiny face
  /// in the distance (under [mainFaceMinShare] of the largest face) and not a
  /// face cut by the picture edge unless it is nearly as big as the largest.
  /// Best moments groups by this count; null when not measured.
  final int? mainCount;

  /// Clothing colours of those main people only, largest first (see
  /// [mainCount]). Null when not measured.
  final List<List<double>>? mainColors;

  /// Area of the largest face as a share of the whole picture (0-1). Null when
  /// not measured.
  final double? largestFaceArea;

  /// Sharpness of the pixels inside the largest face, measured at the working
  /// size of the face detector. Compare it only with the same measure on
  /// other photos or with [frameSharpness]. Null when not measured.
  final double? faceSharpness;

  /// Sharpness of the whole picture measured the same way as [faceSharpness],
  /// so the two can be compared. Null when not measured.
  final double? frameSharpness;

  /// True when a person is clearly the subject but their face is soft: soft
  /// in absolute terms, or much softer than a picture that is otherwise in
  /// focus (the camera focused on the background). Small, distant faces are
  /// not judged, because a face of a few pixels is always soft.
  bool isUnclearSubject({
    double minSharpness = 3,
    double ratio = 0.08,
    double minFrameSharpness = 60,
  }) {
    if (!hasProminentFace) return false;
    final face = faceSharpness;
    if (face == null) return false;
    if (face < minSharpness) return true;
    final frame = frameSharpness;
    return frame != null && frame >= minFrameSharpness && face < frame * ratio;
  }

  /// A face big enough that the photo is probably about a person. A tiny
  /// face in the distance (a presenter far across a hall) does not count.
  bool get hasProminentFace =>
      count > 0 && (largestFaceArea == null || largestFaceArea! >= prominentFaceArea);
}

/// Smallest share of the picture the largest face must fill for the photo to
/// count as a photo of a person.
const prominentFaceArea = 0.002;

/// A face counts as one of the main people in Best moments when its area is at
/// least this share of the largest face's area (0.15: a person in the
/// background about 40% as tall as the main people still counts; the far-away
/// crowd does not).
const mainFaceMinShare = 0.15;

/// A face cut by the picture edge counts as a main person only when it is at
/// least this share of the largest face's area; a sliver of a bystander at the
/// edge does not.
const mainEdgeFaceShare = 0.5;

/// Everything the ranking needs to know about one photo.
class ShotFeatures {
  const ShotFeatures({
    required this.signals,
    required this.megapixels,
    this.faces,
    this.labels,
    this.notes = const [],
  });

  static const unknown = ShotFeatures(
    signals: ImageSignals.unknown,
    megapixels: 0,
  );

  final ImageSignals signals;

  /// Size of the original image in millions of pixels.
  final double megapixels;

  /// Null when face detection was turned off or failed for this photo.
  final FaceSignals? faces;

  /// What the image labeller recognised; null when it did not run (the
  /// filter is off, faces were found, or labelling failed).
  final List<PhotoLabel>? labels;

  /// Why a check did not run or failed, for the "Why is this here?" panel.
  final List<String> notes;
}

/// One photo handed to [rankShots].
class ShotInput {
  const ShotInput({
    required this.id,
    required this.features,
    required this.tieBreaker,
  });

  final String id;
  final ShotFeatures features;

  /// Stable ordering key (for example the relative path) for equal scores.
  final String tieBreaker;
}

class RankedShot {
  const RankedShot({
    required this.id,
    required this.rank,
    required this.score,
    required this.strengths,
    required this.concerns,
    required this.features,
    this.disqualifiers = const [],
    this.isFinalist = false,
  });

  final String id;

  /// 1 for the best shot.
  final int rank;

  /// 0-100, relative to the other photos in the same group. It says which
  /// shot is best here, not how good the photo is in absolute terms.
  final int score;

  /// Reasons in this photo's favour, compared with the rest of the group.
  final List<String> strengths;

  /// Reasons against it.
  final List<String> concerns;

  final ShotFeatures features;

  /// Faults serious enough that this photo should not be the one to keep or
  /// frame while a photo without them exists (closed eyes, a face cut off,
  /// looking away, badly blurred or washed out).
  final List<String> disqualifiers;

  bool get isDisqualified => disqualifiers.isNotEmpty;

  /// One of the few photos worth choosing between (at most three, none with a
  /// disqualifier, all close to the best score). The first is the top pick.
  final bool isFinalist;

  /// One line for a list row.
  String get summary {
    if (isDisqualified) return 'Not recommended: ${disqualifiers.first}';
    if (strengths.isEmpty && concerns.isEmpty) return 'Similar to the others';
    return [...strengths.take(2), ...concerns.take(1)].join(' · ');
  }
}

class GroupRanking {
  const GroupRanking({required this.shots, required this.usedFaceSignals});

  /// Best first.
  final List<RankedShot> shots;

  /// Whether face and eye signals contributed to the scores.
  final bool usedFaceSignals;

  RankedShot get best => shots.first;

  RankedShot? shotFor(String id) {
    for (final shot in shots) {
      if (shot.id == id) return shot;
    }
    return null;
  }

  /// Points between the best and second-best shot.
  int get margin => shots.length < 2 ? 100 : shots[0].score - shots[1].score;

  /// The photos worth choosing between, best first. Empty when every photo
  /// has a disqualifying fault.
  List<RankedShot> get finalists => [
    for (final shot in shots)
      if (shot.isFinalist) shot,
  ];

  /// False when the top two shots are too close to call, in which case the
  /// app should not choose between them without the user's help. A top shot
  /// with a fault is never a clear winner; a clean top shot beating a faulty
  /// runner-up always is.
  bool get isClearWinner {
    if (shots.length < 2) return true;
    if (best.isDisqualified) return false;
    if (shots[1].isDisqualified) return true;
    return margin >= clearWinnerMargin;
  }

  /// Minimum score gap for [isClearWinner].
  static const clearWinnerMargin = 6;

  /// Short explanation of the recommendation.
  String get headline {
    if (shots.isNotEmpty && best.isDisqualified) {
      return 'Every shot has a fault; look closely before choosing';
    }
    if (!isClearWinner) {
      final count = finalists.length;
      return count > 1
          ? '$count strong candidates; you decide'
          : 'These shots are very close; you decide';
    }
    final reasons = best.strengths.take(2).toList();
    return reasons.isEmpty
        ? 'Best overall balance'
        : 'Recommended: ${reasons.join(', ').toLowerCase()}';
  }
}

// A shot with a disqualifying fault loses this many points per fault (at most
// two count) and is never chosen over a shot without one.
const _faultPenalty = 20;

// Faults that rule a photo out as the one to keep.
const _closedEyes = 0.4;

// Eye score given to a face in sunglasses: the eyes cannot be seen, so they are
// treated as open rather than as a blink.
const _sunglassesEyes = 0.85;

/// The eye-open value other code should use for a photo: the measured one, or
/// a good one when sunglasses hide the eyes, or null when unknown.
double? effectiveEyesOpen(FaceSignals? faces) {
  if (faces == null) return null;
  return faces.eyesOpenMin ?? (faces.hasSunglasses ? _sunglassesEyes : null);
}

/// A head turned more than this many degrees from the camera is looking away.
const faceTurnedAwayDegrees = 30.0;
const _lookingAwayDegrees = faceTurnedAwayDegrees;
const _blurRatio = 0.35;
const _washedOutShare = 0.15;
const _crushedShare = 0.5;

// Finalists: up to this many photos within this many points of the best clean one.
const _maxFinalists = 3;
const _finalistWindow = 15;

/// Lowest sharpness (see [ImageSignals.sharpness]) a photo with nothing to be
/// compared with may have and still count as clearly good.
const loneShotMinSharpness = 60.0;

/// Lowest exposure score (0-100) for a clearly good photo.
const loneShotMinExposure = 80.0;

const _lightUnevenProblem =
    'The light is uneven (too dark or too bright overall).';

/// Lowest exposure score (0-100) for a best moment. Lower than
/// [loneShotMinExposure]: a candid moment indoors (lamps, a white wall, an
/// evening party) is rarely evenly lit, and 80 hid about a third of a real
/// party gallery. 55 still rules out a photo that is very dark or very bright
/// (mean brightness outside about 64 to 176, or large blown-out areas).
const momentMinExposure = 55.0;

/// Whether a photo, judged on its own, is clearly good: in focus, well
/// exposed, and when it shows a person, with open eyes, nothing cut off, and
/// a face that is in focus and looking at the camera. Used for photos that
/// have no similar shots to be ranked against, so only the clearly good ones
/// are offered as a best shot or moment.
bool isClearlyGood(ShotFeatures features) =>
    loneShotProblems(features).isEmpty;

/// Why a photo, judged on its own, is not clearly good, in plain words. Empty
/// when it is. Used by [isClearlyGood] and to explain to the person why a
/// photo that has no similar shots was not offered as a best shot or moment.
List<String> loneShotProblems(ShotFeatures features) {
  final problems = <String>[];
  final signals = features.signals;
  if (signals.isBlank) {
    return ['The photo is almost blank (very dark or very bright).'];
  }
  if (signals.sharpness < loneShotMinSharpness) {
    problems.add('It looks soft or slightly blurred.');
  }
  if (signals.exposureScore < loneShotMinExposure) {
    problems.add(_lightUnevenProblem);
  }
  if (signals.highlightClip > 0.05) {
    problems.add('Parts of it are washed out by bright light.');
  }
  if (signals.shadowClip > 0.2) {
    problems.add('Large parts of it are lost in shadow.');
  }
  final faces = features.faces;
  if (faces != null && faces.hasProminentFace) {
    final eyes = faces.eyesOpenMin;
    if (eyes != null && eyes < 0.5) {
      problems.add('Someone\'s eyes look closed.');
    }
    if (faces.edgeCutoff) problems.add(_edgeCutoffProblem);
    final away = faces.lookingAwayMax;
    if (away != null && away > _lookingAwayDegrees) {
      problems.add(_lookingAwayProblem);
    }
    if (faces.isUnclearSubject()) {
      problems.add('The main person is out of focus.');
    }
  } else {
    // No face big enough to judge. If the labeller still sees people (what
    // they wear or do), this is a photo of people with their backs turned or
    // far away, which is not a good photo to offer on its own.
    final labels = features.labels;
    if (labels != null && peopleCueScore(labels) >= _peopleCueMin) {
      problems.add(
        'People are in the picture but no face is clearly visible (turned away or too far).',
      );
    }
  }
  return problems;
}

// How sure the labeller must be about clothing or posture to say people are
// in a photo that has no face big enough to judge.
const _peopleCueMin = 0.55;

/// Face sharpness a best moment's photo must reach. Stricter than the default
/// of [FaceSignals.isUnclearSubject], because a moment is labelled "best".
/// Tune these on a real gallery.
/// Whether Best moments accepts a main person who is a little soft. It follows
/// the setting "Include slightly soft photos" (on by default) and is set when
/// the settings load or change. Best shots is not affected.
bool momentAllowSoftSubject = true;

const momentMinFaceSharpness = 6.0;

/// A face this much softer than the rest of an in-focus picture is not clear
/// enough for a best moment.
const momentFaceSharpnessRatio = 0.15;

const _eyesClosedProblem = 'Someone\'s eyes look closed.';

const _lookingAwayProblem = 'Someone is looking away from the camera.';

const _edgeCutoffProblem = 'Someone is cut off at the edge.';

/// From this many faces a photo is a group photo, and a person cropped at the
/// frame edge (leaning over a cake, standing at the side) is not a fault:
/// the people in the middle are the moment. For one or two people a cropped
/// head is the subject, so it still counts.
const momentEdgeCutoffGroupFaces = 3;

/// From this many faces the lowest eye reading is not held against a moment.
const momentEyesGroupFaces = 3;

/// For a best moment: an eye-open reading below this is closed whatever else
/// is true (0.15 = 15%).
const momentClosedEyes = 0.15;

/// An eye-open reading below this counts as closed only when nobody is
/// smiling much; a smile or glasses can lower the reading without a blink.
const momentSoftEyes = 0.5;

/// Average smile (0-1) from which a fairly low eye reading is forgiven.
const momentSmilingEyesOk = 0.5;

/// Smallest share of the picture the largest face must fill for a best moment
/// (0.006 = 0.6%) when the photo shows one person. Full-length photos have
/// small faces, so this is low; it only rules out someone far away or mostly
/// hidden. Tune this on a real gallery.
const momentMinFaceAreaSingle = 0.006;

/// A face filling more than this share of the picture is an extreme close-up
/// (the phone held against the face, a forehead or an open mouth), not a
/// moment worth keeping. Best moments only.
const momentMaxFaceArea = 0.40;

/// The same for a photo of two or more people (couples and groups are about
/// the people together, so each face may be smaller).
const momentMinFaceAreaGroup = 0.003;

/// From this many faces a best moment needs most people to face the camera.
/// A couple looking at each other, or one person looking away, is the story,
/// so one or two people are never held to it.
const momentFacingMinFaces = 3;

/// The facing rule applies only when the largest face fills less than this
/// share of the picture (0.015 = 1.5%): a distant crowd of backs and profiles.
/// In a close candid shot (candles, a toast) looking away is allowed.
const momentFacingMaxFaceArea = 0.015;

/// Share of the people (0.7 = 70%) who must face the camera in a photo of
/// [momentFacingMinFaces] or more people whose faces are small. Candid laughs and toasts pass when
/// most people still look toward the camera; a photo of backs and profiles
/// does not.
const momentFacingShare = 0.7;

/// Why a photo cannot be a best moment, in plain words. Empty when it can.
///
/// A best moment is about people, so the photo must show at least one clearly
/// visible, in-focus person whose face fills at least [momentMinFaceAreaSingle] (one person) or
/// [momentMinFaceAreaGroup] (two or more), and must also pass [loneShotProblems] (focus,
/// light, open eyes for one or two people; looking away from the camera is allowed, and so are closed eyes and someone cut off at the edge when three or more people are in the photo). Scenery and
/// photos where nobody can be seen clearly are never a best moment.
List<String> momentProblems(ShotFeatures? features) {
  if (features == null) {
    return ['PictoIQ could not measure the photo, so it cannot be a best moment.'];
  }
  final faces = features.faces;
  if (faces == null || !faces.hasProminentFace) {
    return ['No person can be seen clearly, and a best moment needs one.'];
  }
  final area = faces.largestFaceArea;
  final minArea = faces.count >= 2
      ? momentMinFaceAreaGroup
      : momentMinFaceAreaSingle;
  if (area != null && area < minArea) {
    return [
      'The largest face fills only ${(area * 100).toStringAsFixed(1)}% of the '
          'picture; a best moment needs at least '
          '${(minArea * 100).toStringAsFixed(1)}% '
          '(${faces.count >= 2 ? "two or more people" : "one person"}).',
    ];
  }
  if (area != null && area > momentMaxFaceArea) {
    return [
      'The face fills ${(area * 100).round()}% of the picture, which is too '
          'close for a best moment (at most '
          '${(momentMaxFaceArea * 100).round()}%).',
    ];
  }
  // The eye reading is the lowest of every eye of every face, and it is
  // unreliable for glasses, big smiles (squinting) and small faces. For a best
  // moment, treat eyes as closed only when the reading is clearly low, or
  // fairly low while nobody is smiling. Best shots keep the stricter check.
  final problems = <String>[
    for (final problem in loneShotProblems(features))
      // Looking away is not a fault in a moment: blowing out candles, a toast,
      // a game or a candid laugh is often the story. Eyes, focus and cut-off
      // faces still count.
      if (problem != _eyesClosedProblem &&
          problem != _lookingAwayProblem &&
          problem != _lightUnevenProblem &&
          !(problem == _edgeCutoffProblem &&
              faces.count >= momentEdgeCutoffGroupFaces))
        problem,
  ];
  final light = features.signals.exposureScore;
  if (light < momentMinExposure) {
    problems.add(
      'The light is uneven (too dark or too bright overall; light '
      '${light.round()} of 100, a best moment needs at least '
      '${momentMinExposure.round()}).',
    );
  }
  if (faces.count >= momentFacingMinFaces &&
      area != null &&
      area < momentFacingMaxFaceArea) {
    final facing = faces.count - faces.lookingAwayCount;
    if (facing < faces.count * momentFacingShare) {
      problems.add(
        'Only $facing of ${faces.count} people face the camera; a best moment '
        'needs at least ${(momentFacingShare * 100).round()}% of them to.',
      );
    }
  }
  final eyes = faces.eyesOpenMin;
  // From three faces up the reading says little: it is the lowest of every eye
  // of every face, so one person looking down at a cake or blinking would rule
  // out a group photo that is otherwise the moment. The ranking still prefers
  // the photo with the most open eyes.
  if (eyes != null && faces.count < momentEyesGroupFaces) {
    final smile = faces.smileAverage ?? 0;
    if (eyes < momentClosedEyes ||
        (eyes < momentSoftEyes && smile < momentSmilingEyesOk)) {
      problems.add(
        'Someone\'s eyes look closed (lowest eye-open reading '
        '${(eyes * 100).round()}%, smiling ${(smile * 100).round()}%).',
      );
    }
  }
  // Build 72: a slightly soft main person no longer rules a photo out of Best
  // moments (a lone photo of one person, say, from a compressed WhatsApp
  // image). A photo that is clearly out of focus still does (above), and
  // the ranking still puts the sharper photo first inside a moment.
  if (!momentAllowSoftSubject &&
      faces.isUnclearSubject(
        minSharpness: momentMinFaceSharpness,
        ratio: momentFaceSharpnessRatio,
      ) &&
      !problems.contains('The main person is out of focus.')) {
    problems.add('The main person is not sharp enough.');
  }
  return problems;
}

/// Whether a photo can be a best moment: it shows a clearly visible person and
/// has no quality problems. See [momentProblems].
bool isMeaningfulMoment(ShotFeatures? features) =>
    momentProblems(features).isEmpty;

// A face this much softer than the sharpest face in the group is out of focus.
const _faceBlurRatio = 0.35;

// Score weights. They add up to 100 when faces are used, 70 when not, and a
// further 15 when the sharpness of the faces themselves can be compared.
const _sharpnessWeight = 40.0;
const _exposureWeight = 20.0;
const _resolutionWeight = 10.0;
const _faceWeight = 30.0;
const _faceFocusWeight = 15.0;

/// How the face score is split between everyone's eyes being open, smiles and
/// everyone being in the frame, for a scene whose fullest photo shows [people]
/// faces. One person can really smile, so smiles count for a lot; in a large
/// group almost nobody gets everyone smiling at once, so open eyes and nobody
/// missing from the frame decide instead. Each row adds up to 1.
({double eyes, double smile, double presence}) faceMix(int people) {
  if (people <= 1) return (eyes: 0.50, smile: 0.40, presence: 0.10);
  if (people == 2) return (eyes: 0.55, smile: 0.25, presence: 0.20);
  return (eyes: 0.55, smile: 0.10, presence: 0.35);
}

/// Ranks photos of the same scene and explains why.
///
/// Sharpness is compared with the sharpest photo in the group, because the
/// raw value depends on the scene. Face signals only count when every photo
/// was assessed and at least one shows a face; otherwise their weight is left
/// out rather than guessed.
GroupRanking rankShots(List<ShotInput> inputs) {
  if (inputs.isEmpty) {
    return const GroupRanking(shots: [], usedFaceSignals: false);
  }

  final maxSharpness = inputs.map((i) => i.features.signals.sharpness).reduce(
    math.max,
  );
  final maxMegapixels = inputs.map((i) => i.features.megapixels).reduce(
    math.max,
  );
  final minMegapixels = inputs.map((i) => i.features.megapixels).reduce(
    math.min,
  );
  final allAssessed = inputs.every((i) => i.features.faces != null);
  final maxFaces = allAssessed
      ? inputs.map((i) => i.features.faces!.count).reduce(math.max)
      : 0;
  final minFaces = allAssessed
      ? inputs.map((i) => i.features.faces!.count).reduce(math.min)
      : 0;
  final useFaces = allAssessed && maxFaces > 0;
  // Face focus counts only when two or more photos show a face and every one
  // of them had its face measured, so the comparison is fair. The sharpest
  // face in the group is the reference, as with whole-picture sharpness.
  final facePhotos = useFaces
      ? [
          for (final input in inputs)
            if (input.features.faces!.count > 0) input,
        ]
      : <ShotInput>[];
  final useFaceFocus =
      facePhotos.length > 1 &&
      facePhotos.every((input) => input.features.faces!.faceSharpness != null);
  final maxFaceSharpness = useFaceFocus
      ? facePhotos
            .map((input) => input.features.faces!.faceSharpness!)
            .reduce(math.max)
      : 0.0;
  double faceFocusRatio(FaceSignals faces) {
    final sharpness = faces.faceSharpness;
    if (sharpness == null || maxFaceSharpness <= 0) return 1.0;
    return (sharpness / maxFaceSharpness).clamp(0.0, 1.0).toDouble();
  }

  final possible =
      _sharpnessWeight +
      _exposureWeight +
      _resolutionWeight +
      (useFaces ? _faceWeight : 0) +
      (useFaceFocus ? _faceFocusWeight : 0);

  final scored = <({ShotInput input, double points})>[];
  for (final input in inputs) {
    final features = input.features;
    final sharpRatio = maxSharpness <= 0
        ? 1.0
        : features.signals.sharpness / maxSharpness;
    final resolutionRatio = maxMegapixels <= 0
        ? 1.0
        : features.megapixels / maxMegapixels;
    var points =
        _sharpnessWeight * math.sqrt(sharpRatio.clamp(0, 1)) +
        _exposureWeight * features.signals.exposureScore / 100 +
        _resolutionWeight * resolutionRatio.clamp(0, 1);
    if (useFaces) {
      final faces = features.faces!;
      if (faces.count > 0) {
        // Sunglasses are a style choice, not a blink: count the eyes as fine.
        final eyes = faces.eyesOpenMin ?? (faces.hasSunglasses ? _sunglassesEyes : 0.5);
        final smile = faces.smileAverage ?? 0.5;
        final presence = faces.count / maxFaces;
        final mix = faceMix(maxFaces);
        points +=
            _faceWeight *
            (mix.eyes * eyes + mix.smile * smile + mix.presence * presence);
        if (useFaceFocus) {
          points += _faceFocusWeight * math.sqrt(faceFocusRatio(faces));
        }
      }
    }
    scored.add((input: input, points: points));
  }

  final shots = <RankedShot>[];
  for (final entry in scored) {
    final features = entry.input.features;
    final strengths = <String>[];
    final concerns = <String>[];

    final sharpRatio = maxSharpness <= 0
        ? 1.0
        : features.signals.sharpness / maxSharpness;
    if (inputs.length > 1 && maxSharpness > 0) {
      if (sharpRatio >= 0.995) {
        strengths.add('Sharpest in the group');
      } else if (sharpRatio >= 0.9) {
        strengths.add('Nearly as sharp as the best shot');
      } else {
        concerns.add(
          'Softer: sharpness is ${(sharpRatio * 100).round()}% of the best shot',
        );
      }
    }

    final signals = features.signals;
    if (signals.highlightClip > 0.03) {
      concerns.add(
        'Bright areas washed out (${(signals.highlightClip * 100).round()}% of the picture)',
      );
    }
    if (signals.shadowClip > 0.15) {
      concerns.add(
        'Dark areas lose detail (${(signals.shadowClip * 100).round()}% of the picture)',
      );
    }
    if (signals.meanLuma < 60) {
      concerns.add('Looks underexposed');
    } else if (signals.meanLuma > 200) {
      concerns.add('Looks overexposed');
    }
    if (signals.exposureScore >= 85 &&
        signals.highlightClip <= 0.03 &&
        signals.shadowClip <= 0.15) {
      strengths.add('Well exposed');
    }

    if (minMegapixels < maxMegapixels * 0.95) {
      if (features.megapixels >= maxMegapixels * 0.999) {
        strengths.add('Highest resolution (${_mp(features.megapixels)})');
      } else if (features.megapixels < maxMegapixels * 0.95) {
        concerns.add(
          'Lower resolution (${_mp(features.megapixels)} vs ${_mp(maxMegapixels)})',
        );
      }
    }

    if (useFaces) {
      final faces = features.faces!;
      if (faces.count == 0) {
        concerns.add('No face found (other shots show $maxFaces)');
      } else {
        final eyes = faces.eyesOpenMin;
        if (!faces.hasProminentFace) {
          // A face a fraction of a percent of the picture cannot be judged,
          // so no claim about eyes either way.
          concerns.add('Faces are too small to judge eyes or expression');
        } else if (eyes != null && eyes < 0.4) {
          concerns.add('Someone may have their eyes closed');
        } else if (eyes != null && eyes >= 0.65) {
          strengths.add(
            faces.count == 1 ? 'Eyes look open' : 'Everyone’s eyes look open',
          );
        }
        if (faces.hasSunglasses) {
          strengths.add(
            faces.sunglassesCount == 1
                ? 'Sunglasses on, so eyes are not judged'
                : 'Sunglasses on, so those eyes are not judged',
          );
        }
        if (useFaceFocus) {
          final focus = faceFocusRatio(faces);
          if (focus >= 0.995) {
            strengths.add('Face is the sharpest in the group');
          } else if (focus < 0.7) {
            concerns.add(
              'Face is softer: ${(focus * 100).round()}% as sharp as the best face',
            );
          }
        }
        final smile = faces.smileAverage;
        if (faces.hasProminentFace && smile != null && smile >= 0.55) {
          strengths.add(faces.count == 1 ? 'Smiling' : 'Mostly smiling');
        }
        if (faces.count < maxFaces) {
          concerns.add(
            'Fewer faces visible than other shots (${faces.count} of $maxFaces)',
          );
        } else if (minFaces < maxFaces) {
          strengths.add('Everyone in frame ($maxFaces faces)');
        }
      }
    }

    final faults = <String>[];
    if (inputs.length > 1 && maxSharpness > 0 && sharpRatio < _blurRatio) {
      faults.add('too blurry compared with the others');
    }
    if (signals.highlightClip > _washedOutShare) faults.add('washed out');
    if (signals.shadowClip > _crushedShare) faults.add('too dark');
    final faceInfo = features.faces;
    if (faceInfo != null && faceInfo.count > 0) {
      final eyes = faceInfo.eyesOpenMin;
      if (eyes != null && eyes < _closedEyes) faults.add('eyes closed');
      if (faceInfo.edgeCutoff) faults.add('a face is cut off at the edge');
      if (useFaceFocus && faceFocusRatio(faceInfo) < _faceBlurRatio) {
        faults.add('the face is out of focus');
      }
      final away = faceInfo.lookingAwayMax;
      if (away != null && away > _lookingAwayDegrees) {
        faults.add('someone is looking away');
      }
    }
    final rawScore = (100 * entry.points / possible).round();
    final penalty = _faultPenalty * math.min(faults.length, 2);

    shots.add(
      RankedShot(
        id: entry.input.id,
        rank: 0,
        score: (rawScore - penalty).clamp(0, 100).toInt(),
        strengths: List.unmodifiable(strengths),
        concerns: List.unmodifiable(concerns),
        features: features,
        disqualifiers: List.unmodifiable(faults),
      ),
    );
  }

  final tieBreakers = {for (final input in inputs) input.id: input.tieBreaker};
  shots.sort((a, b) {
    if (a.isDisqualified != b.isDisqualified) return a.isDisqualified ? 1 : -1;
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    final bySharpness = b.features.signals.sharpness.compareTo(
      a.features.signals.sharpness,
    );
    if (bySharpness != 0) return bySharpness;
    return tieBreakers[a.id]!.compareTo(tieBreakers[b.id]!);
  });

  final cleanBest = shots.isNotEmpty && !shots.first.isDisqualified
      ? shots.first.score
      : null;
  var finalists = 0;
  bool isFinalist(RankedShot shot) {
    if (cleanBest == null || shot.isDisqualified) return false;
    if (finalists >= _maxFinalists) return false;
    if (shot.score < cleanBest - _finalistWindow) return false;
    finalists++;
    return true;
  }

  return GroupRanking(
    shots: List.unmodifiable([
      for (var i = 0; i < shots.length; i++)
        RankedShot(
          id: shots[i].id,
          rank: i + 1,
          score: shots[i].score,
          strengths: shots[i].strengths,
          concerns: shots[i].concerns,
          features: shots[i].features,
          disqualifiers: shots[i].disqualifiers,
          isFinalist: isFinalist(shots[i]),
        ),
    ]),
    usedFaceSignals: useFaces,
  );
}

String _mp(double megapixels) => '${megapixels.toStringAsFixed(1)} MP';
