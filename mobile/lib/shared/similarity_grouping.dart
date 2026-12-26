import 'dart:math' as math;

import 'package:image/image.dart' as img;

/// Where a capture time came from. Times from different sources are never
/// compared with each other, because EXIF stores local wall-clock time while
/// the file's modified time is a real instant.
abstract final class CaptureSource {
  static const unknown = 0;
  static const exif = 1;
  static const modified = 2;

  /// Only the day is known (from a file name such as `IMG-20221109-WA0007`).
  /// Same-day photos are not treated as shot at the same moment.
  static const day = 3;
}

/// Number of differing bits between two 64-bit hashes.
int hammingDistance(int left, int right) {
  var x = left ^ right;
  x = x - ((x >>> 1) & 0x5555555555555555);
  x = (x & 0x3333333333333333) + ((x >>> 2) & 0x3333333333333333);
  x = (x + (x >>> 4)) & 0x0f0f0f0f0f0f0f0f;
  return (x * 0x0101010101010101) >>> 56;
}

/// 64-bit difference hash: each bit records whether a pixel is brighter than
/// its right-hand neighbour in a 9x8 downscale. It reacts to structure rather
/// than overall brightness, so it separates different scenes better than an
/// average hash while still matching near-identical burst frames.
int differenceHash(img.Image image) {
  final small = img.copyResize(
    image,
    width: 9,
    height: 8,
    interpolation: img.Interpolation.average,
  );
  int luminance(int x, int y) {
    final pixel = small.getPixel(x, y);
    return (pixel.r.toInt() * 299 +
            pixel.g.toInt() * 587 +
            pixel.b.toInt() * 114) ~/
        1000;
  }

  var hash = 0;
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      hash = (hash << 1) | (luminance(x, y) > luminance(x + 1, y) ? 1 : 0);
    }
  }
  return hash;
}

/// Number of colour bins in a [colorHistogram] (4 levels per channel).
const colorHistogramBins = 64;

/// Coarse colour profile of [image]: the share of pixels in each of 64 colour
/// bins. It ignores where things are in the picture, so it survives small
/// camera movements, zoom and people shifting position, which the structure
/// hash [differenceHash] does not.
List<double> colorHistogram(img.Image image) {
  final small = img.copyResize(
    image,
    width: 64,
    height: 64,
    interpolation: img.Interpolation.average,
  );
  final counts = List<double>.filled(colorHistogramBins, 0);
  for (var y = 0; y < small.height; y++) {
    for (var x = 0; x < small.width; x++) {
      final pixel = small.getPixel(x, y);
      final r = math.min(255, math.max(0, pixel.r.toInt())) >> 6;
      final g = math.min(255, math.max(0, pixel.g.toInt())) >> 6;
      final b = math.min(255, math.max(0, pixel.b.toInt())) >> 6;
      counts[(r << 4) | (g << 2) | b] += 1;
    }
  }
  final total = small.width * small.height;
  return [for (final count in counts) count / total];
}

/// How different two colour profiles are: 0 for the same, towards 1 for
/// nothing in common (one minus the Bhattacharyya coefficient).
double histogramDistance(List<double> a, List<double> b) {
  var overlap = 0.0;
  final length = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    overlap += math.sqrt(a[i] * b[i]);
  }
  return (1 - overlap).clamp(0.0, 1.0).toDouble();
}

/// A histogram (same 64 colour bins as [colorHistogram]) of the pixels of an
/// RGBA image inside the box [left, top, right, bottom], sampled so that at
/// most about 2,500 pixels are read. Null when the box has no pixels.
List<double>? regionHistogram(
  List<int> rgba,
  int width,
  int height,
  int left,
  int top,
  int right,
  int bottom,
) {
  final x0 = math.max(0, left);
  final y0 = math.max(0, top);
  final x1 = math.min(width, right);
  final y1 = math.min(height, bottom);
  if (x1 <= x0 || y1 <= y0 || rgba.length < width * height * 4) return null;
  final area = (x1 - x0) * (y1 - y0);
  final step = math.max(1, math.sqrt(area / 2500).ceil());
  final counts = List<double>.filled(colorHistogramBins, 0);
  var total = 0;
  for (var y = y0; y < y1; y += step) {
    for (var x = x0; x < x1; x += step) {
      final offset = (y * width + x) * 4;
      final r = rgba[offset] >> 6;
      final g = rgba[offset + 1] >> 6;
      final b = rgba[offset + 2] >> 6;
      counts[(r << 4) | (g << 2) | b] += 1;
      total += 1;
    }
  }
  if (total == 0) return null;
  return [for (final count in counts) count / total];
}

/// True for pages of text, forms, receipts and similar: almost all pixels
/// are grey or white and most are bright. A heuristic, so a pale snowy photo
/// could be mistaken for one; callers also check that no faces were found.
bool looksLikeDocument(img.Image image) {
  final small = img.copyResize(
    image,
    width: 48,
    height: 48,
    interpolation: img.Interpolation.average,
  );
  var neutral = 0;
  var bright = 0;
  for (var y = 0; y < small.height; y++) {
    for (var x = 0; x < small.width; x++) {
      final pixel = small.getPixel(x, y);
      final r = pixel.r.toInt();
      final g = pixel.g.toInt();
      final b = pixel.b.toInt();
      if (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b)) <= 40) {
        neutral += 1;
        if ((r * 299 + g * 587 + b * 114) ~/ 1000 >= 160) bright += 1;
      }
    }
  }
  const total = 48 * 48;
  return neutral / total >= 0.9 && bright / total >= 0.6;
}

/// Brightness on a 24 x 24 grid (0-1), a finer view than [colorLayout] so two
/// pages with different text can be told apart.
List<double> documentDetail(img.Image image) {
  final small = img.copyResize(
    image,
    width: 24,
    height: 24,
    interpolation: img.Interpolation.average,
  );
  return [
    for (var y = 0; y < small.height; y++)
      for (var x = 0; x < small.width; x++)
        (small.getPixel(x, y).r * 0.299 +
                small.getPixel(x, y).g * 0.587 +
                small.getPixel(x, y).b * 0.114) /
            255,
  ];
}

/// Grid size of a [colorLayout] (6 x 6 cells, 3 channels each).
const colorLayoutSize = 6;

/// Where the colours are: the average colour of each cell of a 6 x 6 grid,
/// scaled to 0-1. Unlike [colorHistogram] it keeps position, so it tells a
/// beach background from a restaurant even when both contain the same people
/// in dark clothes.
List<double> colorLayout(img.Image image) {
  final small = img.copyResize(
    image,
    width: colorLayoutSize,
    height: colorLayoutSize,
    interpolation: img.Interpolation.average,
  );
  final values = <double>[];
  for (var y = 0; y < small.height; y++) {
    for (var x = 0; x < small.width; x++) {
      final pixel = small.getPixel(x, y);
      values
        ..add(pixel.r / 255)
        ..add(pixel.g / 255)
        ..add(pixel.b / 255);
    }
  }
  return values;
}

/// Mean absolute difference between two [colorLayout]s: 0 for the same
/// arrangement of colours, towards 1 for opposite.
double layoutDistance(List<double> a, List<double> b) {
  final length = math.min(a.length, b.length);
  if (length == 0) return 1;
  var total = 0.0;
  for (var i = 0; i < length; i++) {
    total += (a[i] - b[i]).abs();
  }
  return total / length;
}

/// The date (and time, when present) written in a file name such as
/// `IMG-20221109-WA0007.jpg`, `IMG_20221109_123456.jpg` or
/// `PXL_20221109_123456789.jpg`. Returns the date, the time of day in
/// seconds, or null seconds when only the date is given; null when the name
/// has no plausible date.
(DateTime, int?)? fileNameDate(String name) {
  final match = RegExp(
    r'(?<!\d)((?:19|20)\d{2})(\d{2})(\d{2})(?:[_-]?(\d{2})(\d{2})(\d{2}))?',
  ).firstMatch(name);
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  if (year < 1990 || year > 2100 || month < 1 || month > 12) return null;
  if (day < 1 || day > 31) return null;
  final date = DateTime(year, month, day);
  if (date.month != month) return null;
  final hour = match.group(4);
  if (hour == null) return (date, null);
  final h = int.parse(hour);
  final m = int.parse(match.group(5)!);
  final sec = int.parse(match.group(6)!);
  if (h > 23 || m > 59 || sec > 59) return (date, null);
  return (date, h * 3600 + m * 60 + sec);
}

/// Where a photo was taken, as (latitude, longitude) in degrees, from its
/// EXIF GPS data. Null when the photo has no location (or the system removed
/// it, which Android does for photos opened through the media library
/// without location access).
(double, double)? gpsOf(img.Image image) {
  try {
    if (!image.hasExif) return null;
    final gps = image.exif.gpsIfd;
    var latitude = gps.gpsLatitude;
    var longitude = gps.gpsLongitude;
    if (latitude == null || longitude == null) return null;
    latitude = latitude.abs();
    longitude = longitude.abs();
    if ((gps.gpsLatitudeRef ?? 'N').toUpperCase().startsWith('S')) {
      latitude = -latitude;
    }
    if ((gps.gpsLongitudeRef ?? 'E').toUpperCase().startsWith('W')) {
      longitude = -longitude;
    }
    if (latitude == 0 && longitude == 0) return null;
    if (latitude.abs() > 90 || longitude.abs() > 180) return null;
    return (latitude, longitude);
  } catch (_) {
    return null;
  }
}

/// Distance in metres between two points given in degrees (haversine).
double distanceMeters(double lat1, double lon1, double lat2, double lon2) {
  const radius = 6371000.0;
  double rad(double degrees) => degrees * math.pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLon = rad(lon2 - lon1);
  final a =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(lat1)) *
          math.cos(rad(lat2)) *
          math.pow(math.sin(dLon / 2), 2);
  return 2 * radius * math.asin(math.min(1.0, math.sqrt(a)));
}

/// When the photo was taken, as (milliseconds, [CaptureSource]): EXIF capture
/// time when present; otherwise the file's modified time, unless the file
/// name shows a different day (a bulk copy or download resets modified times,
/// and trusting it would make photos from different years look simultaneous);
/// otherwise the date in the file name; otherwise unknown.
(int, int) captureTimeOf(img.Image image, int modifiedAt, {String? fileName}) {
  try {
    if (image.hasExif) {
      final raw = image.exif.exifIfd[0x9003]?.toString().trim();
      final match = raw == null
          ? null
          : RegExp(
              r'^(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2}):(\d{2})',
            ).firstMatch(raw);
      if (match != null) {
        final year = int.parse(match.group(1)!);
        final month = int.parse(match.group(2)!);
        final day = int.parse(match.group(3)!);
        if (year >= 1990 && month >= 1 && month <= 12 && day >= 1) {
          final time = DateTime(
            year,
            month,
            day,
            int.parse(match.group(4)!),
            int.parse(match.group(5)!),
            int.parse(match.group(6)!),
          );
          return (time.millisecondsSinceEpoch, CaptureSource.exif);
        }
      }
    }
  } catch (_) {
    // Fall back to the file's modified time below.
  }
  final named = fileName == null ? null : fileNameDate(fileName);
  if (named != null) {
    final (date, seconds) = named;
    // A time in the name was written by the camera at capture; file dates
    // change when files are copied, so the name is the better witness.
    if (seconds != null) {
      return (
        date.millisecondsSinceEpoch + seconds * 1000,
        CaptureSource.exif,
      );
    }
    final modifiedAgrees =
        modifiedAt > 0 &&
        (DateTime.fromMillisecondsSinceEpoch(modifiedAt)
                    .difference(date)
                    .inHours
                    .abs() <=
                48);
    if (!modifiedAgrees) {
      return (date.millisecondsSinceEpoch, CaptureSource.day);
    }
  }
  if (modifiedAt > 0) return (modifiedAt, CaptureSource.modified);
  return (0, CaptureSource.unknown);
}

/// How readily the scan groups photos. Stricter finds fewer, safer groups;
/// looser finds more groups but may put different scenes together.
enum MatchLevel {
  strict(
    'Strict',
    'Only near-identical pictures. Fewest groups, safest for cleanup.',
  ),
  balanced(
    'Balanced',
    'Similar background and framing, with checks for people and clothing.',
  ),
  loose(
    'Loose',
    'Also groups shots with moved poses or framing. More groups; review them before deleting.',
  );

  const MatchLevel(this.label, this.description);

  final String label;
  final String description;
}

/// Whether, and how, capture time takes part in grouping.
enum TimeMode {
  off(
    'Ignore',
    'Only the pictures matter. Best when files were copied from elsewhere.',
  ),
  hint(
    'Hint',
    'Pictures decide. Photos with a reliable camera time (EXIF, or a time in the file name) taken within about 10 seconds also group when their colours match, even if people moved or the framing changed.',
  ),
  moment(
    'Moment',
    'Photos must also be taken within about 30 seconds of each other.',
  ),
  session(
    'Session',
    'Photos must also be taken within about 10 minutes of each other.',
  );

  const TimeMode(this.label, this.description);

  final String label;
  final String description;
}

/// Which photos the best shot and best moments results may contain.
enum ContentFilter {
  everything(
    'All photos',
    'Nothing is left out: objects, screens and screenshots can appear in the results. Switch on People and/or Scenery to leave them out.',
  ),
  peopleAndScenery(
    'People and scenery only',
    'An on-device model leaves out documents, screens, food and other objects. Photos with faces, and photos of places and nature, stay. Nothing leaves your phone.',
  ),
  peopleOnly(
    'People only',
    'Only photos where a person is clearly the subject. Scenery, objects, screens and photos with a tiny, far-away person are left out. Nothing leaves your phone.',
  ),
  sceneryOnly(
    'Scenery only',
    'Only photos of places and nature. Photos of people, objects, screens and documents are left out. Nothing leaves your phone.',
  );

  const ContentFilter(this.label, this.description);

  final String label;
  final String description;

  /// Photos where a person is the subject are shown.
  bool get includesPeople => this != sceneryOnly;

  /// Photos of places and nature are shown.
  bool get includesScenery => this != peopleOnly;

  /// The filter for the "People" and "Scenery" switches. Neither switched on
  /// means every photo is considered.
  static ContentFilter fromChoice({
    required bool people,
    required bool scenery,
  }) {
    if (people && scenery) return peopleAndScenery;
    if (people) return peopleOnly;
    if (scenery) return sceneryOnly;
    return everything;
  }
}

/// What to do with pages of text, receipts and similar document images.
enum DocumentMode {
  leaveOut(
    'Leave out',
    'Pages of text, receipts and screenshots (files named Screenshot…) are not grouped or offered for deletion at all. A photo taken of a screen or slide looks like any other photo, so it is still shown.',
  ),
  strict(
    'Compare strictly',
    'Documents are grouped only when they are near-identical copies of the same page.',
  );

  const DocumentMode(this.label, this.description);

  final String label;
  final String description;
}

/// Tunable limits for similar-photo grouping and its confidence levels.
///
/// The defaults are starting points. Measure them on a labelled photo set
/// (see `test/similarity_evaluation_test.dart`) before trusting them.
class SimilarityThresholds {
  const SimilarityThresholds({
    this.maxLinkDistance = 10,
    this.windowMs = 30 * 1000,
    this.highDistance = 4,
    this.highSpanMs = 10 * 1000,
    this.mediumDistance = 8,
    this.maxClusterForDiameter = 300,
    this.isSession = false,
    this.burstGapMs = 8 * 1000,
    this.burstHashDistance = 14,
    this.burstColorDistance = 0.25,
    this.maxFaceCountDifference = 2,
    this.useCaptureTime = true,
    this.layoutLinkDistance = 0.10,
    this.shiftHashDistance = 20,
    this.shiftLayoutDistance = 0.07,
    this.noLayoutHashDistance = 6,
    this.highLayoutDistance = 0.04,
    this.mediumLayoutDistance = 0.12,
    this.maxSubjectDistance = 1.0,
    this.documentHashDistance = 4,
    this.documentDetailDistance = 0.02,
    this.histLinkDistance = 0,
    this.histLayoutDistance = 0,
    this.histHashDistance = 32,
    this.trustedGapMs = 0,
    this.trustedColorDistance = 0.25,
    this.trustedLayoutDistance = 0.16,
    this.splitShare = 0.5,
    this.maxLinkGapMs = 0,
    this.splitComposition = false,
    this.maxPlaceMeters = 0,
    this.attachRelax = 1.0,
    this.peopleHistDistance = 0,
    this.requireSamePeople = false,
    this.sceneOverridesClothing = false,
    this.partitionSamePeople = false,
  });

  /// Groups photos by what is in them, ignoring when they were taken or
  /// modified. Files are copied between folders and devices, so their dates
  /// say little about the scene. Two photos are linked when their structure
  /// hashes are close and their colour layouts match ([maxLinkDistance] with
  /// [layoutLinkDistance]), or when the colour layout matches very closely
  /// even though framing shifted ([shiftHashDistance] with
  /// [shiftLayoutDistance]). All limits are untuned starting points.
  static const content = SimilarityThresholds(
    useCaptureTime: false,
    maxLinkDistance: 10,
    highDistance: 4,
    mediumDistance: 20,
  );

  /// Thresholds for a user-chosen [level] and [timeMode]. With the time mode
  /// off they are content-only; otherwise photos must also be close in time. With [splitByPeople]
  /// off, photos are grouped whatever the number of faces in them. All values
  /// are untuned starting points.
  /// Thresholds for "best moments": the same people at the same place and
  /// time, even when they moved or changed pose. Photos with a reliable camera
  /// time within two minutes link on their colours and clothing (not their
  /// exact framing), and groups are allowed to be looser chains than for best
  /// shots. All values are untuned starting points.
  factory SimilarityThresholds.moments({
    bool splitByPeople = true,
    int windowMs = 20 * 60 * 1000,
    int trustedGapMs = 3 * 60 * 1000,
    MatchLevel people = MatchLevel.balanced,
    bool splitComposition = true,
    int placeMeters = 0,
  }) => SimilarityThresholds(
        useCaptureTime: false,
        maxLinkDistance: 12,
        layoutLinkDistance: 0.14,
        shiftHashDistance: 24,
        shiftLayoutDistance: 0.10,
        highDistance: 4,
        mediumDistance: 26,
        mediumLayoutDistance: 0.16,
        maxFaceCountDifference: splitByPeople ? 2 : 1000,
        maxSubjectDistance: splitByPeople
            ? switch (people) {
                MatchLevel.strict => 0.18,
                MatchLevel.balanced => 0.25,
                MatchLevel.loose => 0.32,
              }
            : 1.0,
        histLinkDistance: 0.10,
        histLayoutDistance: 0.16,
        trustedGapMs: trustedGapMs,
        trustedColorDistance: 0.35,
        trustedLayoutDistance: 0.28,
        splitShare: 0.25,
        maxLinkGapMs: windowMs,
        splitComposition: splitByPeople && splitComposition,
        maxPlaceMeters: placeMeters,
        partitionSamePeople: splitByPeople,
        sceneOverridesClothing: splitByPeople,
      );

  factory SimilarityThresholds.forLevel(
    MatchLevel level, {
    bool splitByPeople = true,
    TimeMode timeMode = TimeMode.off,
    MatchLevel? people,
    bool samePeople = false,
  }) {
    final faces = splitByPeople ? (samePeople ? 1 : 2) : 1000;
    // How closely clothing must match is its own choice, so "loose" photo
    // matching can still keep different people apart.
    final subject = !splitByPeople
        ? 1.0
        : switch (people ?? level) {
            MatchLevel.strict => 0.12,
            MatchLevel.balanced => 0.18,
            MatchLevel.loose => 0.32,
          };
    if (timeMode == TimeMode.moment) {
      return switch (level) {
        MatchLevel.strict => SimilarityThresholds(
          maxLinkDistance: 8,
          burstHashDistance: 10,
          burstColorDistance: 0.15,
          maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
        ),
        MatchLevel.balanced => SimilarityThresholds(
          maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
        ),
        MatchLevel.loose => SimilarityThresholds(
          maxLinkDistance: 12,
          windowMs: 60 * 1000,
          burstHashDistance: 16,
          burstColorDistance: 0.3,
          maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
        ),
      };
    }
    if (timeMode == TimeMode.session) {
      final link = switch (level) {
        MatchLevel.strict => 14,
        MatchLevel.balanced => 18,
        MatchLevel.loose => 22,
      };
      return SimilarityThresholds(
        maxLinkDistance: link,
        windowMs: 10 * 60 * 1000,
        highDistance: -1,
        highSpanMs: 0,
        mediumDistance: link + 8,
        isSession: true,
        maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
      );
    }
    return switch (level) {
      MatchLevel.strict => SimilarityThresholds(
        useCaptureTime: false,
        maxLinkDistance: 8,
        layoutLinkDistance: 0.06,
        shiftHashDistance: 14,
        shiftLayoutDistance: 0.04,
        highDistance: 4,
        mediumDistance: 14,
        mediumLayoutDistance: 0.09,
        maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
        sceneOverridesClothing: splitByPeople,
        maxSubjectDistance: subject,
        splitComposition: splitByPeople,
        peopleHistDistance: 0.12,
        histLinkDistance: 0.03,
        histLayoutDistance: 0.07,
        trustedGapMs: timeMode == TimeMode.hint ? 10 * 1000 : 0,
        trustedColorDistance: 0.15,
        trustedLayoutDistance: 0.10,
      ),
      MatchLevel.balanced => SimilarityThresholds(
        useCaptureTime: false,
        // Keep Balanced focused on visually similar frames. The broader
        // scene matching in Loose is more likely to join different people
        // photographed against the same background.
        maxLinkDistance: 10,
        highDistance: 4,
        mediumDistance: 20,
        maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
        sceneOverridesClothing: splitByPeople,
        maxSubjectDistance: subject,
        splitComposition: splitByPeople,
        // Require stronger clothing and scene colour agreement before using
        // the pose independent people matching path.
        peopleHistDistance: 0.12,
        histLinkDistance: 0.05,
        histLayoutDistance: 0.10,
        trustedGapMs: timeMode == TimeMode.hint ? 10 * 1000 : 0,
        trustedColorDistance: 0.20,
        trustedLayoutDistance: 0.14,
        splitShare: timeMode == TimeMode.hint ? 0.3 : 0.5,
      ),
      MatchLevel.loose => SimilarityThresholds(
        useCaptureTime: false,
        maxLinkDistance: 12,
        layoutLinkDistance: 0.14,
        shiftHashDistance: 24,
        shiftLayoutDistance: 0.10,
        highDistance: 4,
        mediumDistance: 26,
        mediumLayoutDistance: 0.16,
        maxFaceCountDifference: faces,
        requireSamePeople: splitByPeople && samePeople,
        sceneOverridesClothing: splitByPeople,
        maxSubjectDistance: subject,
        splitComposition: splitByPeople,
        peopleHistDistance: 0.24,
        histLinkDistance: 0.08,
        histLayoutDistance: 0.13,
        trustedGapMs: timeMode == TimeMode.hint ? 15 * 1000 : 0,
        trustedColorDistance: 0.3,
        trustedLayoutDistance: 0.22,
        splitShare: timeMode == TimeMode.hint ? 0.3 : 0.35,
        attachRelax: 1.3,
      ),
    };
  }

  /// Content mode: photos whose main person's clothing colours differ by
  /// more than this (see [histogramDistance]) are never grouped. 1.0 turns
  /// the check off. A weak stand-in for telling people apart.
  final double maxSubjectDistance;

  /// Best shots "Same people only": with faces in the picture, two photos are
  /// grouped only when there is evidence they show the same people (matching
  /// clothing colours, or a near-identical frame), never on a matching
  /// background alone. Stricter than [maxSubjectDistance] by itself, which
  /// lets a pair through when one photo has no clothing colours to compare.
  final bool requireSamePeople;

  /// Content mode: a pair also links when its position-free colour profiles
  /// match within [histLinkDistance] and its colour layouts within
  /// [histLayoutDistance], whatever the structure hash (up to
  /// [histHashDistance]). This catches people who moved or a camera that
  /// zoomed, which change the hash but not the colours. 0 turns it off.
  final double histLinkDistance;
  final double histLayoutDistance;
  final int histHashDistance;

  /// Content mode, [TimeMode.hint]: photos with a reliable capture time
  /// (EXIF or a time in the file name) within this many milliseconds link
  /// when their colour profiles differ by at most [trustedColorDistance].
  /// 0 turns it off.
  final int trustedGapMs;
  final double trustedColorDistance;

  /// ...and their colour layouts by at most this much, so two different
  /// places saved in the same second (an app export, a carousel) do not link.
  final double trustedLayoutDistance;

  /// Content mode: a photo stays in a group only when it is directly alike at
  /// least this share of the photos already in it. 0.5 keeps groups tight
  /// (same pose, same spot); a lower value lets a whole scene with changing
  /// poses stay together.
  final double splitShare;

  /// Content mode: two photos that both have a reliable camera time never
  /// link when they were taken further apart than this. 0 turns it off. Keeps
  /// the same people at the same place on different days (or hours) apart.
  final int maxLinkGapMs;

  /// Content mode: photos with a different kind of people count (no faces,
  /// one person, a couple, a group) never link, so a portrait and a family
  /// photo at the same place are different moments.
  final bool splitComposition;

  /// Whether two photos of the same number of people that are nearly the same
  /// frame (same backdrop and layout) may link when exactly one person's
  /// clothing does not match, because people move, turn or are half hidden
  /// between shots. Needs three or more people in Best moments and in Best
  /// shots with "same people only"; used by Best shots and Best moments.
  final bool sceneOverridesClothing;

  /// Best shots with "same people only": the plain clothing test of the first
  /// builds. No relaxed limit for small faces, no "one match is enough" for a
  /// partly read crowd, and a miss is allowed only from four people up. Photos
  /// are kept together only when the same people are in them. Best moments
  /// (which sets [partitionSamePeople]) keeps its own, looser test.
  bool get strictPeople => requireSamePeople && !partitionSamePeople;

  /// Up to this many people two photos must show the same number of people:
  /// Best shots "Same people only" up to four, Best moments up to three (a
  /// pair is never grouped with a trio; a tighter crop of four people may
  /// still lose one). Zero for Best shots without "Same people only".
  int get exactFacesUpTo => strictPeople ? 4 : (partitionSamePeople ? 3 : 0);

  /// Best moments: instead of splitting loose chains by how many links a photo
  /// has, every pair of photos in a moment must itself be the same people
  /// (alike, or compatible in number of faces and clothing), so a chain of
  /// look-alikes cannot join different people and two photos that match each
  /// other are not parted by a third.
  final bool partitionSamePeople;

  /// Content mode, people first: two photos whose people match (same kind of
  /// people count, everyone in the clothes of someone in the other photo) also
  /// link when their overall colours differ by at most this much, whatever the
  /// structure hash or layout (pose and framing change those, not the people
  /// or the setting). Needs clothing colours for both photos. 0 turns it off.
  final double peopleHistDistance;

  /// Content mode: after grouping, leftover photos and neighbouring groups are
  /// joined when enough of their photos match under limits this many times
  /// wider (colours and layout; the people checks stay as strict). 1 turns
  /// the second pass off. Catches the same people at the same place whose
  /// pose or framing changed between shots.
  final double attachRelax;

  /// Photos with a known location further apart than this (metres) never
  /// link. 0 turns the check off. Photos without a location are not limited.
  final int maxPlaceMeters;

  /// Content mode, document images: both limits must hold for a link.
  final int documentHashDistance;
  final double documentDetailDistance;

  /// When false, capture and modified times play no part in grouping.
  final bool useCaptureTime;

  /// Content mode: largest colour-layout difference for a close hash match.
  final double layoutLinkDistance;

  /// Content mode: largest hash difference for the shifted-framing match...
  final int shiftHashDistance;

  /// ...which also needs a colour layout at least this close.
  final double shiftLayoutDistance;

  /// Content mode, photos without a colour layout: hash-only limit.
  final int noLayoutHashDistance;

  /// Content mode: a group is High only when its colour layouts all differ by
  /// at most this much (and the hashes by at most [highDistance])...
  final double highLayoutDistance;

  /// ...and is Low when any pair differs by more than this.
  final double mediumLayoutDistance;

  /// Looser grouping for "same session" photos: the same people and place
  /// over several minutes, where poses differ. Groups are never rated High,
  /// because look-alike photos minutes apart are not duplicates, and the hash
  /// distances are untuned starting points.
  static const session = SimilarityThresholds(
    maxLinkDistance: 18,
    windowMs: 10 * 60 * 1000,
    highDistance: -1,
    highSpanMs: 0,
    mediumDistance: 26,
    isSession: true,
  );

  /// Photos whose face counts differ by this many or more are never linked
  /// (a couple and a family are different scenes, whatever the background).
  /// Only applies when face detection ran for both photos.
  final int maxFaceCountDifference;

  /// True for the looser session settings, so the UI can say so.
  final bool isSession;

  /// Photos taken within this many milliseconds of each other are almost
  /// certainly the same moment (a burst, or a few quick shots), so they are
  /// linked on a looser test: a hash difference up to [burstHashDistance], or
  /// a colour difference up to [burstColorDistance]. Small camera movement
  /// changes the structure hash a lot but barely changes the colours.
  final int burstGapMs;
  final int burstHashDistance;

  /// Colour difference (see [histogramDistance]) allowed within the burst gap.
  final double burstColorDistance;

  /// Two photos may be linked when their hashes differ by at most this many
  /// bits (out of 64).
  final int maxLinkDistance;

  /// Photos with a known capture time are only linked when taken within this
  /// many milliseconds of each other.
  final int windowMs;

  /// A group is "high" confidence only when every pair differs by at most
  /// this many bits...
  final int highDistance;

  /// ...and the whole group was taken within this many milliseconds, and the
  /// capture time comes from EXIF.
  final int highSpanMs;

  /// Above this pairwise difference a group is always "low" confidence.
  final int mediumDistance;

  /// Groups larger than this are not measured pair by pair and are treated as
  /// low confidence.
  final int maxClusterForDiameter;
}

enum SimilarityConfidence {
  high('High'),
  medium('Medium'),
  low('Low');

  const SimilarityConfidence(this.label);

  final String label;
}

/// Why a group was given its confidence level.
class SimilarityEvidence {
  const SimilarityEvidence({
    required this.confidence,
    required this.maxDistance,
    required this.spanMs,
    required this.captureSource,
    required this.size,
    this.isSession = false,
    this.maxColorDistance,
    this.byContent = false,
    this.maxLayoutDistance,
  });

  /// True when the group was formed from picture content alone, with no
  /// capture times involved.
  final bool byContent;

  /// Largest colour-layout difference between any two photos (0-1), or null.
  final double? maxLayoutDistance;

  /// Colour differences up to this count as "the same scene" in the UI and
  /// keep a quick burst at medium confidence even when the hash differs.
  static const sameSceneColor = 0.1;

  final SimilarityConfidence confidence;

  /// Largest colour difference between any two photos in the group (0-1), or
  /// null when colour profiles were not available.
  final double? maxColorDistance;

  /// True when the group came from the looser same-session settings.
  final bool isSession;

  /// Largest hash difference between any two photos in the group (0-64).
  final int maxDistance;

  /// Time between the first and last photo, or null when no capture time is
  /// available.
  final int? spanMs;

  final int captureSource;
  final int size;

  /// Plain-language facts behind the confidence level, for the UI.
  List<String> get notes {
    if (size == 1) {
      return const ['Only photo of its kind; nothing similar to compare with'];
    }
    if (byContent) {
      final layout = maxLayoutDistance;
      return [
        maxDistance <= 4
            ? 'Nearly identical pictures'
            : 'Similar pictures (up to $maxDistance of 64 structure differences'
                  '${layout == null ? '' : ', colour layout ${(layout * 100).round()}% apart'})',
        'Grouped by what is in the pictures, not by when they were taken',
      ];
    }
    final sameColors =
        maxColorDistance != null && maxColorDistance! <= sameSceneColor;
    final content = maxDistance <= 4
        ? 'Nearly identical content'
        : (maxDistance <= 8
              ? 'Very similar content'
              : (sameColors
                    ? 'Same scene, framing differs'
                    : 'Loosely similar content'));
    final result = <String>[
      if (isSession) 'Same session: poses and framing may differ',
      '$content (up to $maxDistance of 64 differences)',
    ];
    final span = spanMs;
    if (span == null) {
      result.add('No capture time, so grouping relied on appearance only');
    } else {
      final seconds = (span / 1000).ceil();
      final basis = captureSource == CaptureSource.exif
          ? 'camera time'
          : 'file time, less reliable';
      result.add(
        seconds <= 0
            ? 'Taken at the same moment ($basis)'
            : 'Taken within $seconds s ($basis)',
      );
    }
    return result;
  }
}

/// What the grouping step needs to know about one photo.
class SimilarityCandidate {
  const SimilarityCandidate({
    required this.visualHash,
    required this.capturedAt,
    required this.captureSource,
    required this.tieBreaker,
    this.colorHistogram,
    this.faceCount,
    this.colorLayout,
    this.subjectColors,
    this.personColors,
    this.isDocument = false,
    this.documentDetail,
    this.latitude,
    this.longitude,
    this.largestFaceArea,
    this.mainFaceCount,
    this.mainPeople,
  });

  /// How many of the faces are the main people (not far in the distance and
  /// not slivers cut by the edge), or null when not measured. Best moments
  /// groups by this count instead of [faceCount]; Best shots ignores it.
  final int? mainFaceCount;

  /// Clothing colours of those main people, or null. See [mainFaceCount].
  final List<List<double>>? mainPeople;

  /// The same photo seen as Best moments sees it: only the main people count
  /// for the number of faces and for clothing. Returns this when the main
  /// people were not measured, and after the switch the extra fields are null,
  /// so applying it twice changes nothing more.
  SimilarityCandidate asMainPeople() {
    if (mainFaceCount == null && mainPeople == null) return this;
    return SimilarityCandidate(
      visualHash: visualHash,
      capturedAt: capturedAt,
      captureSource: captureSource,
      tieBreaker: tieBreaker,
      colorHistogram: colorHistogram,
      faceCount: mainFaceCount ?? faceCount,
      colorLayout: colorLayout,
      subjectColors: mainPeople == null ? subjectColors : mainPeople!.first,
      personColors: mainPeople ?? personColors,
      isDocument: isDocument,
      documentDetail: documentDetail,
      latitude: latitude,
      longitude: longitude,
      largestFaceArea: largestFaceArea,
    );
  }

  /// Share of the picture the largest face fills (0 to 1), or null when
  /// unknown. Small faces give noisy clothing colours.
  final double? largestFaceArea;

  /// Where the photo was taken (degrees), from its EXIF data, or null.
  final double? latitude;
  final double? longitude;

  /// Colours of the main person's clothing (see [regionHistogram]), or null.
  final List<double>? subjectColors;

  /// Clothing colours of up to four faces (see [FaceSignals.personColors]).
  final List<List<double>>? personColors;

  /// Everyone's clothing, from [personColors] or the single [subjectColors].
  List<List<double>>? get people =>
      personColors ?? (subjectColors == null ? null : [subjectColors!]);

  /// True for document-like images; they only link to each other, strictly.
  final bool isDocument;

  /// Fine brightness grid for [isDocument] images.
  final List<double>? documentDetail;

  /// Colour arrangement from [colorLayout], when available.
  final List<double>? colorLayout;

  /// Number of faces found, or null when face detection did not run. Photos
  /// with clearly different numbers of people are different scenes.
  final int? faceCount;

  /// Colour profile from [colorHistogram], when available.
  final List<double>? colorHistogram;

  final int visualHash;
  final int capturedAt;
  final int captureSource;

  /// Stable ordering key for photos with identical timestamps (for example
  /// the relative path), so results do not depend on file order.
  final String tieBreaker;
}

class SimilarityCluster {
  const SimilarityCluster({required this.members, required this.evidence});

  /// Indexes into the candidate list passed to [clusterSimilar], in capture
  /// order.
  final List<int> members;
  final SimilarityEvidence evidence;
}

/// Groups visually similar photos that were taken close together.
///
/// Photos are put in capture-time order and linked to earlier neighbours
/// whose hash is close enough; linked photos form one group, so the result
/// does not depend on input order. Photos with different time sources are
/// never compared with each other, and photos with a known time must fall
/// within [SimilarityThresholds.windowMs] of each other.
///
/// Linking is transitive, so a chain of look-alikes can form a group whose
/// first and last photos differ a lot. The returned [SimilarityEvidence]
/// measures the real spread and marks such groups as low confidence.
List<SimilarityCluster> clusterSimilar(
  List<SimilarityCandidate> candidates, {
  SimilarityThresholds thresholds = const SimilarityThresholds(),
}) {
  if (thresholds.partitionSamePeople) {
    candidates = [for (final c in candidates) c.asMainPeople()];
  }
  if (!thresholds.useCaptureTime) {
    return _clusterByContent(candidates, thresholds);
  }
  final order = List<int>.generate(candidates.length, (index) => index)
    ..sort((a, b) {
      final left = candidates[a];
      final right = candidates[b];
      final bySource = left.captureSource.compareTo(right.captureSource);
      if (bySource != 0) return bySource;
      final byTime = left.capturedAt.compareTo(right.capturedAt);
      if (byTime != 0) return byTime;
      return left.tieBreaker.compareTo(right.tieBreaker);
    });

  final parent = List<int>.generate(order.length, (index) => index);
  int find(int index) {
    var root = index;
    while (parent[root] != root) {
      parent[root] = parent[parent[root]];
      root = parent[root];
    }
    return root;
  }

  for (var i = 1; i < order.length; i++) {
    final current = candidates[order[i]];
    final timed =
        current.captureSource != CaptureSource.unknown &&
        current.captureSource != CaptureSource.day;
    for (var j = i - 1; j >= 0; j--) {
      final earlier = candidates[order[j]];
      if (earlier.captureSource != current.captureSource) break;
      final gap = current.capturedAt - earlier.capturedAt;
      if (timed && gap > thresholds.windowMs) break;
      // Day-only photos must at least share the same day.
      if (current.captureSource == CaptureSource.day && gap > 0) break;
      // Without a capture time there is nothing to keep loose matches local,
      // so session grouping falls back to the strict distance.
      final limit = timed || !thresholds.isSession
          ? thresholds.maxLinkDistance
          : const SimilarityThresholds().maxLinkDistance;
      final earlierFaces = earlier.faceCount;
      final currentFaces = current.faceCount;
      if (faceCountsConflict(
        earlierFaces,
        currentFaces,
        thresholds.maxFaceCountDifference,
      )) {
        continue;
      }
      final distance = hammingDistance(earlier.visualHash, current.visualHash);
      var linked = distance <= limit;
      if (!linked && timed && gap <= thresholds.burstGapMs) {
        // Same moment: tolerate small shifts in framing.
        final a = earlier.colorHistogram;
        final b = current.colorHistogram;
        linked =
            distance <= thresholds.burstHashDistance ||
            (a != null &&
                b != null &&
                histogramDistance(a, b) <= thresholds.burstColorDistance);
      }
      if (linked) {
        final rootCurrent = find(i);
        final rootEarlier = find(j);
        if (rootCurrent != rootEarlier) parent[rootCurrent] = rootEarlier;
      }
    }
  }

  final positions = <int, List<int>>{};
  for (var i = 0; i < order.length; i++) {
    positions.putIfAbsent(find(i), () => []).add(i);
  }
  return [
    for (final group in positions.values)
      if (group.length > 1)
        SimilarityCluster(
          members: [for (final position in group) order[position]],
          evidence: _evidenceFor(
            [for (final position in group) candidates[order[position]]],
            thresholds,
          ),
        ),
  ];
}

/// The colours of [region] (a person's clothing) that stand out from the
/// [whole] picture, normalised to sum to one. Colours the whole scene shares,
/// such as the rocks and trees behind two different people, cancel out. Null
/// when almost nothing stands out, so the clothing is treated as unknown.
List<double>? distinctiveColors(List<double> region, List<double> whole) {
  final out = List<double>.filled(region.length, 0);
  var total = 0.0;
  for (var k = 0; k < region.length; k++) {
    final extra = region[k] - (k < whole.length ? whole[k] : 0.0);
    if (extra > 0) {
      out[k] = extra;
      total += extra;
    }
  }
  if (total < 0.08) return null;
  return [for (final value in out) value / total];
}

/// True when two photos cannot show the same people in the same clothes:
/// someone in the photo with fewer people has no clothing match (within
/// [limit]) among the people of the other. Extra people in one photo are
/// fine (a stranger walking by); unknown clothing never conflicts.
/// Whether two photos are different kinds of people shot: no faces, one
/// person, a couple, or a group. Unknown counts never conflict.
bool compositionsConflict(int? a, int? b) {
  if (a == null || b == null) return false;
  // A couple and a trio are the same shot when one person steps in or out of
  // the frame, or one small face is missed. The clothing test still requires
  // both people of the couple to be in the trio.
  if (math.min(a, b) == 2 && (a - b).abs() == 1) return false;
  int kind(int count) => count <= 0 ? 0 : (count >= 3 ? 3 : count);
  return kind(a) != kind(b);
}

/// Whether two photos show too different a number of people to be the same
/// shot. The count must differ by at least [limit], and in a crowd also by at
/// least 40 % of the larger count, because face detection misses a few faces
/// in big groups. Unknown counts never conflict.
bool faceCountsConflict(int? a, int? b, int limit, {int exactUpTo = 0}) {
  if (a == null || b == null) return false;
  final difference = (a - b).abs();
  // Up to [exactUpTo] people the count must be the same, so a pair is never
  // grouped with a trio (someone else is in it).
  if (difference > 0 && math.max(a, b) <= exactUpTo) return true;
  final crowd = (math.max(a, b) * 0.4).ceil();
  return difference >= math.max(limit, crowd);
}

/// How many of the people read in the photo with fewer people may lack a
/// match in the other photo's clothing before the two count as different
/// people.
///
/// People move, turn away or are hidden, so a pair must match fully but a
/// group of three or more may lose one. In a big crowd only the four largest
/// faces are read, and which four changes from shot to shot, so a single
/// match is enough ([partialSample]).
int clothingMissesAllowed(int people, bool partialSample) =>
    partialSample ? math.max(0, people - 1) : (people >= 3 ? 1 : 0);

/// How many of the people in the photo with fewer people have a match in the
/// other photo's clothing within [limit]: (matched, total).
(int, int) clothingMatchCount(
  List<List<double>> a,
  List<List<double>> b,
  double limit,
) {
  final fewer = a.length <= b.length ? a : b;
  final more = a.length <= b.length ? b : a;
  final used = <int>{};
  var matched = 0;
  for (final person in fewer) {
    var best = -1;
    var bestDistance = double.infinity;
    for (var i = 0; i < more.length; i++) {
      if (used.contains(i)) continue;
      final distance = histogramDistance(person, more[i]);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = i;
      }
    }
    if (best >= 0 && bestDistance <= limit) {
      matched++;
      used.add(best);
    }
  }
  return (matched, fewer.length);
}

bool clothingConflict(
  List<List<double>>? a,
  List<List<double>>? b,
  double limit, {
  bool partialSample = false,
  bool strict = false,
}) {
  if (a == null || b == null || a.isEmpty || b.isEmpty || limit >= 1.0) {
    return false;
  }
  final fewer = a.length <= b.length ? a : b;
  final more = a.length <= b.length ? b : a;
  final used = <int>{};
  final allowedMisses = strict
      ? (fewer.length >= 4 ? 1 : 0)
      : clothingMissesAllowed(fewer.length, partialSample);
  var misses = 0;
  for (final person in fewer) {
    var best = -1;
    var bestDistance = double.infinity;
    for (var i = 0; i < more.length; i++) {
      if (used.contains(i)) continue;
      final distance = histogramDistance(person, more[i]);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = i;
      }
    }
    if (best < 0 || bestDistance > limit) {
      // Clothing boxes overlap in a crowded photo, so with four or more
      // people one person may fail to match. Three people must all match,
      // or a trio would join a different group at the same place.
      misses++;
      if (misses > allowedMisses) return true;
      continue;
    }
    used.add(best);
  }
  return false;
}

/// Faces smaller than this share of the picture give noisy clothing colours
/// (a shared or compressed photo, or people far from the camera).
const _smallFaceArea = 0.02;

/// The clothing test for two photos, allowing for how far the colours can be
/// trusted: with small faces the limit is relaxed, in a crowd (five or more
/// faces, of which only four are read) one match is enough, and a group of
/// three or more may lose one person. A pair is still held to a full match.
bool peopleClothingConflict(
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit, {
  bool strict = false,
}) {
  final peopleA = a.people;
  final peopleB = b.people;
  if (peopleA == null || peopleB == null) return false;
  if (strict) {
    return clothingConflict(peopleA, peopleB, limit, strict: true);
  }
  return clothingConflict(
    peopleA,
    peopleB,
    clothingLimitFor(a, b, limit),
    partialSample: isPartlyReadCrowd(a, b),
  );
}

/// [limit] relaxed when both photos have only small faces, whose clothing
/// colours are noisy.
double clothingLimitFor(
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit,
) {
  final areaA = a.largestFaceArea;
  final areaB = b.largestFaceArea;
  final small =
      areaA != null &&
      areaB != null &&
      areaA < _smallFaceArea &&
      areaB < _smallFaceArea;
  return limit >= 1.0 || !small ? limit : math.min(0.99, limit * 1.4);
}

/// Whether the pair is a crowd (five or more faces) of which only some of the
/// people were read.
bool isPartlyReadCrowd(SimilarityCandidate a, SimilarityCandidate b) {
  final peopleA = a.people;
  final peopleB = b.people;
  if (peopleA == null || peopleB == null) return false;
  final facesA = a.faceCount ?? 0;
  final facesB = b.faceCount ?? 0;
  return math.max(facesA, facesB) >= 5 &&
      (facesA > peopleA.length || facesB > peopleB.length);
}

/// Content-only grouping (see [SimilarityThresholds.content]): every pair is
/// compared, with no time window, so a copied-in photo can match one taken
/// years earlier. Quadratic in the number of photos, which is fine for a
/// phone folder of a few thousand.
/// How much tighter the clothing test is with "same people only".
const _samePeopleLimitScale = 0.65;

/// Best shots: two photos with a trustworthy camera time further apart than
/// this are not linked on clothing colours alone (see [pairMiss]).
const peopleTierMaxGapMs = 6 * 60 * 60 * 1000;

/// The clothing limit a scan actually uses (Best shots "Same people only" is
/// tighter than the level's own limit), for the scan details.
double subjectLimitOf(SimilarityThresholds thresholds) =>
    thresholds.maxSubjectDistance *
    (thresholds.requireSamePeople ? _samePeopleLimitScale : 1.0);

/// Splits [group] into parts where every pair of members is compatible, so a
/// chain of look-alikes cannot join different people. Members with the most
/// direct links seed the parts, which keeps the biggest consistent set whole.
/// Hash bits and colour-layout difference under which two photos count as the
/// same frame (a burst or the same shot twice) when a group is partitioned.
/// Faces from which Best moments treats a photo as a crowd: the clothing read
/// says too little about who is in it to part two alike photos.
const _crowdFaces = 6;

const _sameFrameHash = 4;
const _sameFrameLayout = 0.05;

List<List<int>> _partitionByCompatibility(
  List<int> group,
  List<Set<int>> links,
  bool Function(int, int) compatible, {
  bool Function(int, int)? sameFrame,
}) {
  if (group.length < 3) {
    return group.length == 2 && !compatible(group[0], group[1])
        ? [
            [group[0]],
            [group[1]],
          ]
        : [group];
  }
  // Photos of the same frame form one unit that is placed as a whole: a unit
  // joins a part when it is compatible with every other unit in it through at
  // least one of its photos. Without [sameFrame] every unit is one photo.
  final parent = {for (final member in group) member: member};
  int find(int member) {
    while (parent[member] != member) {
      parent[member] = parent[parent[member]!]!;
      member = parent[member]!;
    }
    return member;
  }

  if (sameFrame != null) {
    for (var a = 0; a < group.length; a++) {
      for (var b = a + 1; b < group.length; b++) {
        if (sameFrame(group[a], group[b])) {
          parent[find(group[b])] = find(group[a]);
        }
      }
    }
  }
  final byRoot = <int, List<int>>{};
  for (final member in group) {
    byRoot.putIfAbsent(find(member), () => []).add(member);
  }
  int mostLinks(List<int> unit) =>
      unit.map((member) => links[member].length).reduce(math.max);
  final units = byRoot.values.toList()
    ..sort((a, b) {
      final byLinks = mostLinks(b).compareTo(mostLinks(a));
      return byLinks != 0 ? byLinks : a.first.compareTo(b.first);
    });
  final parts = <List<List<int>>>[];
  for (final unit in units) {
    final home = parts.indexWhere(
      (part) => part.every(
        (other) => unit.any(
          (member) => other.any((o) => compatible(member, o)),
        ),
      ),
    );
    if (home >= 0) {
      parts[home].add(unit);
    } else {
      parts.add([unit]);
    }
  }
  return [
    for (final part in parts) [for (final unit in part) ...unit]..sort(),
  ];
}

/// Why two photos that are not directly alike may not share a group (the
/// same-people check of Best shots "Same people only" and of Best moments),
/// or null when they may. The scan uses it to part a chain of look-alikes; the
/// scan details use it to say why two moments stayed apart.
String? _splitReason(
  SimilarityCandidate a,
  SimilarityCandidate b,
  SimilarityThresholds thresholds, {
  bool mostlySameScene = false,
  bool ignoreClothing = false,
}) {
  final limit =
      thresholds.maxSubjectDistance *
      (thresholds.requireSamePeople ? _samePeopleLimitScale : 1.0);
  if ((thresholds.partitionSamePeople || thresholds.strictPeople) &&
      faceCountsConflict(
        a.faceCount,
        b.faceCount,
        thresholds.maxFaceCountDifference,
        exactUpTo: thresholds.exactFacesUpTo,
      ) &&
      !(thresholds.partitionSamePeople &&
          _tighterCropEveryoneMatches(a, b, limit))) {
    return 'One shows ${a.faceCount} people and the other ${b.faceCount}, '
        'which is too different a number of people for the same group.';
  }
  // Best moments only (build 70): a group of four or five people is not the
  // same group as a photo with two or more extra people (4 against 6). The
  // clothing of tiny faces is too weak a test to tell them apart, and the
  // crowd rule below only applies when both photos have six or more faces.
  // The same group photographed tighter still joins above
  // ([_tighterCropEveryoneMatches]) because the crop check runs first.
  if (thresholds.partitionSamePeople) {
    final fewer = math.min(a.faceCount ?? 0, b.faceCount ?? 0);
    final more = math.max(a.faceCount ?? 0, b.faceCount ?? 0);
    if (fewer >= 4 && fewer < _crowdFaces && more - fewer >= 2) {
      if (!_tighterCropEveryoneMatches(a, b, limit)) {
        return 'One shows ${a.faceCount} people and the other ${b.faceCount}, '
            'which is too different a group of people for the same moment.';
      }
    }
  }
  // Best moments only: in a crowd (six or more faces in both photos) only a few
  // people's clothing is read and which ones changes from shot to shot, so
  // two crowd photos that are alike in the picture are one moment even
  // when the people read do not overlap. Still the same scene: a birthday
  // party and a Diwali gathering are both crowds, but different moments.
  if (thresholds.partitionSamePeople &&
      (a.faceCount ?? 0) >= _crowdFaces &&
      (b.faceCount ?? 0) >= _crowdFaces) {
    return _sameScene(a, b, colour: _sameSceneColourCrowd)
        ? null
        : 'They look like different backgrounds (${pairNumbers(a, b)}).';
  }
  final peopleA = a.people;
  final peopleB = b.people;
  if (peopleA == null ||
      peopleB == null ||
      peopleA.isEmpty ||
      peopleB.isEmpty) {
    return 'The clothing of the people in one of them could not be read.';
  }
  // Best moments: two photos that are not directly alike must still show
  // the same scene. Clothing colours alone are a weak test (yellow matches
  // yellow), so without this a chain of look-alikes could put a couple at
  // one decoration with another pair at a different party.
  if (thresholds.partitionSamePeople &&
      !(mostlySameScene
          ? _sameScene(
              a,
              b,
              colour: _mostlySameColour,
              layout: _mostlySameLayout,
            )
          : _sameScene(a, b))) {
    return 'They look like different backgrounds (${pairNumbers(a, b)}).';
  }
  // One person photographed nearer or further away: the clothing colour below
  // the face changes with the zoom, so a caller that has a chain of alike
  // photos between the two may skip the clothing comparison.
  if (ignoreClothing) return null;
  final tight = _tightClothing(thresholds, a, b);
  final strictNow = thresholds.strictPeople || tight;
  // Joining two parts of one moment: a pair or trio in the same scene may be
  // a little over the clothing limit (0.30 instead of 0.25) when every other
  // check passes.
  final clothesLimit =
      mostlySameScene &&
          thresholds.partitionSamePeople &&
          math.max(a.faceCount ?? 0, b.faceCount ?? 0) <= 3
      ? limit * _joinClothingSlack
      : _strictZoomLimit(thresholds, a, b, limit);
  if (!peopleClothingConflict(a, b, clothesLimit, strict: strictNow)) {
    return null;
  }
  // Best moments: one person who moved or turned is not a different group.
  if (thresholds.partitionSamePeople &&
      thresholds.sceneOverridesClothing &&
      (_onlyOnePersonDiffers(
            a,
            b,
            clothesLimit,
            minPeople: 3,
            relax: !tight,
          ) ||
          _sameBackdropMostMatch(thresholds, a, b, clothesLimit))) {
    return null;
  }
  if (_sameOutfitHalfMatch(thresholds, a, b, clothesLimit)) return null;
  final usedLimit = strictNow ? clothesLimit : clothingLimitFor(a, b, clothesLimit);
  final (matched, total) = clothingMatchCount(peopleA, peopleB, usedLimit);
  return 'Only $matched of the $total people read in one photo match '
      'clothing in the other, so they may be different people '
      '(closest clothing differences ${_clothingNumbers(peopleA, peopleB)}; '
      'whole-group outfit difference ${_outfitNumber(peopleA, peopleB)}; '
      'limit ${usedLimit.toStringAsFixed(2)}).';
}

/// The colour difference between everyone's clothing taken together (each
/// photo's people averaged into one colour profile), for the scan details. It
/// does not depend on who stands where or whose clothes are hidden, so it
/// shows whether the same outfits are in both photos.
String _outfitNumber(List<List<double>> a, List<List<double>> b) {
  final distance = _outfitDistance(a, b);
  return distance == null ? 'n/a' : distance.toStringAsFixed(2);
}

double? _outfitDistance(List<List<double>> a, List<List<double>> b) {
  List<double> average(List<List<double>> people) {
    final out = List<double>.filled(people.first.length, 0);
    for (final person in people) {
      for (var i = 0; i < out.length && i < person.length; i++) {
        out[i] += person[i] / people.length;
      }
    }
    return out;
  }

  if (a.isEmpty || b.isEmpty || a.first.length != b.first.length) return null;
  return histogramDistance(average(a), average(b));
}

/// Best shots "Same people only", two or more people: when at least half of
/// them match one by one and everyone's clothing taken together (see
/// [_outfitDistance]) is within [_outfitShare] of the clothing limit, the
/// photos show the same outfits even though some people stand elsewhere or
/// have their clothes hidden, or a couple at two zooms. For a pair one person
/// must match and the two together must still read as the same outfit, so one
/// shared person plus a differently dressed one stays apart. The limit follows the clothing setting
/// (Strict 0.07, Balanced 0.10, Loose 0.18).
const _outfitShare = 0.55;

bool _sameOutfitHalfMatch(
  SimilarityThresholds thresholds,
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit,
) {
  if (!thresholds.strictPeople) return false;
  final peopleA = a.people;
  final peopleB = b.people;
  if (peopleA == null || peopleB == null) return false;
  final (matched, total) = clothingMatchCount(peopleA, peopleB, limit);
  if (total < 2 || matched * 2 < total) return false;
  final outfit = _outfitDistance(peopleA, peopleB);
  return outfit != null &&
      outfit <= thresholds.maxSubjectDistance * _outfitShare;
}

/// The closest clothing colour difference of each person in the photo with
/// fewer people, for the scan details ("0.31, 0.04").
String _clothingNumbers(List<List<double>> a, List<List<double>> b) {
  final fewer = a.length <= b.length ? a : b;
  final more = a.length <= b.length ? b : a;
  return [
    for (final person in fewer)
      more
          .map((other) => histogramDistance(person, other))
          .reduce(math.min)
          .toStringAsFixed(2),
  ].join(', ');
}

/// Best moments: joins two groups that the same-people check kept apart when
/// they are really one moment seen a little differently: some photo of one is
/// directly alike (same pose and background) a photo of the other, and every
/// pair across the two groups has the same number of people, matching clothing
/// and mostly the same background ([_splitReason] with the looser scene test).
List<List<int>> _mergeAlikeGroups(
  List<List<int>> groups,
  List<Set<int>> links,
  bool Function(int, int) compatible,
) {
  final memo = <int, bool>{};
  final size = links.length;
  bool ok(int i, int j) => memo.putIfAbsent(
    i < j ? i * size + j : j * size + i,
    () => compatible(i, j),
  );
  final result = [for (final group in groups) [...group]];
  var merged = true;
  while (merged) {
    merged = false;
    for (var x = 0; x < result.length && !merged; x++) {
      for (var y = x + 1; y < result.length && !merged; y++) {
        var linked = false;
        var allOk = true;
        for (final p in result[x]) {
          for (final q in result[y]) {
            if (links[p].contains(q)) linked = true;
            if (!ok(p, q)) {
              allOk = false;
              break;
            }
          }
          if (!allOk) break;
        }
        if (allOk && linked) {
          result[x] = [...result[x], ...result[y]]..sort();
          result.removeAt(y);
          merged = true;
        }
      }
    }
  }
  return result;
}

/// Why [a] and [b] are kept apart by the same-people check although they may
/// be directly alike (null when nothing keeps them apart). For the scan
/// details.
String? splitReason(
  SimilarityCandidate a,
  SimilarityCandidate b,
  SimilarityThresholds thresholds,
) {
  if (thresholds.partitionSamePeople) {
    a = a.asMainPeople();
    b = b.asMainPeople();
  }
  if (!(thresholds.requireSamePeople || thresholds.partitionSamePeople)) {
    return pairMissReason(a, b, thresholds);
  }
  if ((a.faceCount ?? 0) == 0 || (b.faceCount ?? 0) == 0) return null;
  if (pairMiss(a, b, thresholds) == null) return null;
  return _splitReason(a, b, thresholds);
}

List<SimilarityCluster> _clusterByContent(
  List<SimilarityCandidate> candidates,
  SimilarityThresholds thresholds,
) {
  final order = List<int>.generate(candidates.length, (index) => index)
    ..sort(
      (a, b) => candidates[a].tieBreaker.compareTo(candidates[b].tieBreaker),
    );
  final parent = List<int>.generate(order.length, (index) => index);
  int find(int index) {
    var root = index;
    while (parent[root] != root) {
      parent[root] = parent[parent[root]];
      root = parent[root];
    }
    return root;
  }

  // Whether two photos are directly alike (every guard and tier applies).
  bool linkedPair(int i, int j, [double relax = 1.0]) =>
      pairMiss(candidates[order[i]], candidates[order[j]], thresholds, relax) ==
      null;

  // Direct links are kept, not just their union, so a long chain of
  // look-alikes can be split afterwards.
  final links = List<Set<int>>.generate(order.length, (_) => <int>{});

  // Best moments, one person in both photos: the clothing colour under a face
  // drifts with the zoom (a close portrait against a wider one), so two photos
  // that are not directly alike still belong together when a third photo is
  // directly alike both and the background is the same.
  bool singlePersonChain(
    int i,
    int j,
    SimilarityCandidate a,
    SimilarityCandidate b,
    bool mostly,
  ) =>
      thresholds.partitionSamePeople &&
      a.faceCount == 1 &&
      b.faceCount == 1 &&
      links[i].any(links[j].contains) &&
      _splitReason(
            a,
            b,
            thresholds,
            mostlySameScene: mostly,
            ignoreClothing: true,
          ) ==
          null;
  for (var i = 1; i < order.length; i++) {
    for (var j = 0; j < i; j++) {
      if (!linkedPair(i, j)) continue;
      links[i].add(j);
      links[j].add(i);
      parent[find(i)] = find(j);
    }
  }

  final positions = <int, List<int>>{};
  for (var i = 0; i < order.length; i++) {
    positions.putIfAbsent(find(i), () => []).add(i);
  }
  var groups = <List<int>>[
    for (final component in positions.values)
      // With the pairwise same-people check (Best moments) the chain split is
      // not needed, and it would part two photos that match each other.
      if (thresholds.partitionSamePeople)
        component
      else
        ..._splitLooseChain(
          component,
          links,
          thresholds.splitShare,
          minLinks: thresholds.trustedGapMs > 0 || thresholds.splitShare < 0.5
              ? 3
              : 0,
        ),
  ];
  if (thresholds.attachRelax > 1) {
    groups = _joinNeighbours(
      groups,
      (i, j) => linkedPair(i, j, thresholds.attachRelax),
    );
  }
  if (thresholds.requireSamePeople || thresholds.partitionSamePeople) {
    // Links chain: A matches B and B matches C, so A and C end up together
    // even when they show different people. With "same people only" every
    // pair of photos with faces in a group must itself be a match.
    bool sameOrUnknown(int i, int j) {
      final a = candidates[order[i]];
      final b = candidates[order[j]];
      if ((a.faceCount ?? 0) == 0 || (b.faceCount ?? 0) == 0) return true;
      if (linkedPair(i, j)) return true;
      if (_splitReason(a, b, thresholds) == null) return true;
      return singlePersonChain(i, j, a, b, false);
    }

    // Near-identical frames (a burst, the same shot twice) travel together,
    // so a third photo that matches only one of them cannot part them.
    bool sameFrame(int i, int j) {
      final a = candidates[order[i]];
      final b = candidates[order[j]];
      final layoutA = a.colorLayout;
      final layoutB = b.colorLayout;
      if (layoutA == null || layoutB == null) return false;
      if (a.faceCount != b.faceCount) return false;
      return hammingDistance(a.visualHash, b.visualHash) <= _sameFrameHash &&
          layoutDistance(layoutA, layoutB) <= _sameFrameLayout &&
          linkedPair(i, j);
    }

    groups = [
      for (final group in groups)
        ..._partitionByCompatibility(
          group,
          links,
          sameOrUnknown,
          sameFrame: thresholds.partitionSamePeople ? sameFrame : null,
        ),
    ];
    if (thresholds.partitionSamePeople) {
      // The pair-by-pair check parts a moment on a single background or
      // crop difference. Join the parts again when they are one moment.
      bool mostlyCompatible(int i, int j) {
        final a = candidates[order[i]];
        final b = candidates[order[j]];
        if ((a.faceCount ?? 0) == 0 || (b.faceCount ?? 0) == 0) return true;
        if (linkedPair(i, j)) return true;
        if (_splitReason(a, b, thresholds, mostlySameScene: true) == null) {
          return true;
        }
        return singlePersonChain(i, j, a, b, true);
      }

      groups = _mergeAlikeGroups(groups, links, mostlyCompatible);
    }
  }
  return [
    for (final group in groups)
      if (group.length > 1)
        SimilarityCluster(
          members: [for (final position in group) order[position]],
          evidence: _contentEvidenceFor([
            for (final position in group) candidates[order[position]],
          ], thresholds),
        ),
  ];
}

/// Joins leftover photos and neighbouring [groups] when at least two photos
/// of one are alike (under the relaxed test [alike]) photos of the other, and
/// at least 30 % of the smaller group's size (three photos minimum for a group
/// of two or more). Two groups of six or more are never merged, and no merged
/// group exceeds 30 photos.
List<List<int>> _joinNeighbours(
  List<List<int>> groups,
  bool Function(int, int) alike,
) {
  final owner = <int, int>{};
  for (var g = 0; g < groups.length; g++) {
    for (final position in groups[g]) {
      owner[position] = g;
    }
  }
  final all = owner.keys.toList()..sort();
  final counts = <int, int>{};
  for (var a = 0; a < all.length; a++) {
    for (var b = a + 1; b < all.length; b++) {
      final ga = owner[all[a]]!;
      final gb = owner[all[b]]!;
      if (ga == gb) continue;
      if (!alike(all[b], all[a])) continue;
      final key = ga < gb ? ga * groups.length + gb : gb * groups.length + ga;
      counts[key] = (counts[key] ?? 0) + 1;
    }
  }
  final parent = List<int>.generate(groups.length, (g) => g);
  final size = [for (final group in groups) group.length];
  int find(int g) {
    while (parent[g] != g) {
      parent[g] = parent[parent[g]];
      g = parent[g];
    }
    return g;
  }

  final pairs = counts.entries.toList()
    ..sort((x, y) {
      final byCount = y.value.compareTo(x.value);
      return byCount != 0 ? byCount : x.key.compareTo(y.key);
    });
  for (final entry in pairs) {
    final ga = find(entry.key ~/ groups.length);
    final gb = find(entry.key % groups.length);
    if (ga == gb) continue;
    final smaller = math.min(groups[entry.key ~/ groups.length].length,
        groups[entry.key % groups.length].length);
    final larger = math.max(groups[entry.key ~/ groups.length].length,
        groups[entry.key % groups.length].length);
    final needed = smaller <= 1
        ? (larger <= 2 ? 1 : 2)
        : smaller <= 3
        ? 2
        : math.max(3, (smaller * 0.3).ceil());
    if (entry.value < needed) continue;
    // Two established scenes are not merged; only small leftovers join.
    if (size[ga] >= 6 && size[gb] >= 6) continue;
    if (size[ga] + size[gb] > 30) continue;
    parent[gb] = ga;
    size[ga] += size[gb];
  }
  final merged = <int, List<int>>{};
  for (var g = 0; g < groups.length; g++) {
    merged.putIfAbsent(find(g), () => []).addAll(groups[g]);
  }
  return [for (final group in merged.values) group..sort()];
}

/// Single links can chain a whole beach day together: A looks like B, B like
/// C, and so on, though A and Z share only the place. A photo stays in a
/// group only when it is directly alike at least half of the photos already
/// in it, so a group is a set of mutually similar shots (same people, same
/// pose, same spot) rather than a chain.
///
/// With [minLinks] above 0, a photo directly alike that many photos of the
/// group also stays, however big the group: in a big moment (a family photo
/// shot 14 times) a few shots with people in other places link to only a few
/// of the rest, and must not be split off as a second moment.
List<List<int>> _splitLooseChain(
  List<int> component,
  List<Set<int>> links,
  double minShare, {
  int minLinks = 0,
}) {
  if (component.length < 4) return [component];
  final remaining = [...component]
    ..sort((a, b) {
      final byDegree = links[b].length.compareTo(links[a].length);
      return byDegree != 0 ? byDegree : a.compareTo(b);
    });
  final groups = <List<int>>[];
  while (remaining.isNotEmpty) {
    final group = <int>[remaining.removeAt(0)];
    while (true) {
      int? best;
      var bestShare = 0.0;
      for (final candidate in remaining) {
        final shared = group.where(links[candidate].contains).length;
        final share = shared / group.length;
        final enough =
            share >= minShare || (minLinks > 0 && shared >= minLinks);
        if (enough && share > bestShare) {
          best = candidate;
          bestShare = share;
        }
      }
      if (best == null) break;
      group.add(best);
      remaining.remove(best);
    }
    groups.add(group..sort());
  }
  return groups;
}

SimilarityEvidence _contentEvidenceFor(
  List<SimilarityCandidate> members,
  SimilarityThresholds thresholds,
) {
  var maxDistance = 0;
  double? maxLayout;
  if (members.length > thresholds.maxClusterForDiameter) {
    maxDistance = 64;
  } else {
    for (var i = 0; i < members.length; i++) {
      for (var j = i + 1; j < members.length; j++) {
        final distance = hammingDistance(
          members[i].visualHash,
          members[j].visualHash,
        );
        if (distance > maxDistance) maxDistance = distance;
        final a = members[i].colorLayout;
        final b = members[j].colorLayout;
        if (a != null && b != null) {
          final layout = layoutDistance(a, b);
          if (maxLayout == null || layout > maxLayout) maxLayout = layout;
        }
      }
    }
  }
  final layout = maxLayout;
  SimilarityConfidence confidence;
  if (maxDistance > thresholds.mediumDistance ||
      (layout != null && layout > thresholds.mediumLayoutDistance)) {
    confidence = SimilarityConfidence.low;
  } else if (maxDistance <= thresholds.highDistance &&
      layout != null &&
      layout <= thresholds.highLayoutDistance) {
    confidence = SimilarityConfidence.high;
  } else {
    confidence = SimilarityConfidence.medium;
  }
  // Never rate a document group High: similar-looking pages are not safe to
  // clean up in bulk.
  if (confidence == SimilarityConfidence.high &&
      members.any((member) => member.isDocument)) {
    confidence = SimilarityConfidence.medium;
  }
  return SimilarityEvidence(
    confidence: confidence,
    maxDistance: maxDistance,
    spanMs: null,
    captureSource: CaptureSource.unknown,
    size: members.length,
    maxLayoutDistance: maxLayout,
    byContent: true,
  );
}

SimilarityEvidence _evidenceFor(
  List<SimilarityCandidate> members,
  SimilarityThresholds thresholds,
) {
  var maxDistance = 0;
  double? maxColor;
  if (members.length > thresholds.maxClusterForDiameter) {
    maxDistance = 64;
  } else {
    for (var i = 0; i < members.length; i++) {
      for (var j = i + 1; j < members.length; j++) {
        final distance = hammingDistance(
          members[i].visualHash,
          members[j].visualHash,
        );
        if (distance > maxDistance) maxDistance = distance;
        final a = members[i].colorHistogram;
        final b = members[j].colorHistogram;
        if (a != null && b != null) {
          final color = histogramDistance(a, b);
          if (maxColor == null || color > maxColor) maxColor = color;
        }
      }
    }
  }

  final source = members.first.captureSource;
  int? spanMs;
  if (source != CaptureSource.unknown) {
    var earliest = members.first.capturedAt;
    var latest = earliest;
    for (final member in members) {
      if (member.capturedAt < earliest) earliest = member.capturedAt;
      if (member.capturedAt > latest) latest = member.capturedAt;
    }
    spanMs = latest - earliest;
  }

  final span = spanMs;
  final SimilarityConfidence confidence;
  // A quick burst whose colours match is the same scene even if the camera
  // moved enough to change the structure hash.
  final quickSameScene =
      span != null &&
      span <= thresholds.highSpanMs &&
      maxColor != null &&
      maxColor <= SimilarityEvidence.sameSceneColor;
  if (span == null ||
      (maxDistance > thresholds.mediumDistance && !quickSameScene) ||
      span > thresholds.windowMs) {
    confidence = SimilarityConfidence.low;
  } else if (maxDistance <= thresholds.highDistance &&
      span <= thresholds.highSpanMs &&
      source == CaptureSource.exif) {
    confidence = SimilarityConfidence.high;
  } else {
    confidence = SimilarityConfidence.medium;
  }

  return SimilarityEvidence(
    confidence: confidence,
    maxDistance: maxDistance,
    spanMs: spanMs,
    captureSource: source,
    size: members.length,
    isSession: thresholds.isSession,
    maxColorDistance: maxColor,
  );
}

/// Pairwise precision and recall of a grouping against labelled truth.
///
/// A "pair" is two photos placed in the same group. Precision is the share of
/// predicted pairs that are truly the same scene; recall is the share of true
/// pairs that were found.
class PairMetrics {
  const PairMetrics({
    required this.truePositives,
    required this.falsePositives,
    required this.falseNegatives,
  });

  final int truePositives;
  final int falsePositives;
  final int falseNegatives;

  double get precision {
    final predicted = truePositives + falsePositives;
    return predicted == 0 ? 1 : truePositives / predicted;
  }

  double get recall {
    final actual = truePositives + falseNegatives;
    return actual == 0 ? 1 : truePositives / actual;
  }

  double get f1 {
    final p = precision;
    final r = recall;
    return p + r == 0 ? 0 : 2 * p * r / (p + r);
  }
}

/// Compares [predicted] groups of photo ids with [truth], a map from photo id
/// to its labelled scene. Photos sharing a label are the same scene; photos
/// with a label nobody else shares are singletons.
///
/// Throws [ArgumentError] if a predicted group contains an id missing from
/// [truth], which usually means the labels file and the scan disagree.
PairMetrics evaluateGrouping({
  required Map<String, String> truth,
  required Iterable<Iterable<String>> predicted,
}) {
  String key(String a, String b) =>
      a.compareTo(b) <= 0 ? '$a\u0000$b' : '$b\u0000$a';

  Set<String> pairsOf(Iterable<String> ids) {
    final list = ids.toList();
    return {
      for (var i = 0; i < list.length; i++)
        for (var j = i + 1; j < list.length; j++) key(list[i], list[j]),
    };
  }

  final byLabel = <String, List<String>>{};
  truth.forEach((id, label) => byLabel.putIfAbsent(label, () => []).add(id));
  final truthPairs = <String>{};
  for (final ids in byLabel.values) {
    truthPairs.addAll(pairsOf(ids));
  }

  final predictedPairs = <String>{};
  for (final group in predicted) {
    final ids = group.toList();
    for (final id in ids) {
      if (!truth.containsKey(id)) {
        throw ArgumentError.value(id, 'predicted', 'has no label in truth');
      }
    }
    predictedPairs.addAll(pairsOf(ids));
  }

  final hits = predictedPairs.intersection(truthPairs).length;
  return PairMetrics(
    truePositives: hits,
    falsePositives: predictedPairs.length - hits,
    falseNegatives: truthPairs.length - hits,
  );
}

/// The first check that stops two photos from being directly alike.
enum PairMiss {
  timeApart,
  placeApart,
  faceCount,
  composition,
  personVsNone,
  document,
  noClothing,
  framing,
  clothing,
  notCloseEnough,
}

/// True when two photos show the same number of people (two or more) and
/// all but one of them match in clothing. With a nearly identical frame this
/// is one person who moved, turned or was half hidden, not a different group.
/// Best moments, photos of up to five faces: the plain clothing test with no
/// extra room for small faces, the one Best shots uses with "Same people
/// only". Colours of a woman in a red saree and a girl in pink are close, so
/// the relaxed test let a different pair (or a group with a few different
/// people) through. Crowds keep the relaxed test: only a few of their people
/// are read.
bool _tightClothing(
  SimilarityThresholds thresholds,
  SimilarityCandidate a,
  SimilarityCandidate b,
) =>
    thresholds.partitionSamePeople &&
    math.max(a.faceCount ?? 0, b.faceCount ?? 0) <= 5;

bool _onlyOnePersonDiffers(
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit, {
  int minPeople = 2,
  bool relax = true,
}) {
  final peopleA = a.people;
  final peopleB = b.people;
  if (peopleA == null || peopleB == null) return false;
  if ((a.faceCount ?? peopleA.length) != (b.faceCount ?? peopleB.length)) {
    return false;
  }
  final (matched, total) = clothingMatchCount(
    peopleA,
    peopleB,
    relax ? clothingLimitFor(a, b, limit) : limit,
  );
  return total >= minPeople && matched >= total - 1;
}

/// Best moments: the two photos differ by exactly one face (someone stepped
/// in or out, or a tighter crop cut one person) and both show at least two
/// people. [pairMiss] has already checked their clothing by then, with the
/// usual allowance for one person who moved or was hidden, so this only lifts
/// the "same number of faces" condition of the colour-based link.
bool _oneMoreFaceEveryoneMatches(
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit,
) {
  final facesA = a.faceCount;
  final facesB = b.faceCount;
  if (facesA == null || facesB == null) return false;
  if ((facesA - facesB).abs() != 1) return false;
  if (math.min(facesA, facesB) < 2) return false;
  final peopleA = a.people;
  final peopleB = b.people;
  return peopleA != null &&
      peopleB != null &&
      peopleA.isNotEmpty &&
      peopleB.isNotEmpty;
}

/// Best moments, same-people check inside one moment: a photo with two faces
/// fewer than another (a tighter crop of the same scene, where the faces at
/// the edge fall outside the frame) is still the same group when it shows at
/// least three people and every one of them matches someone's clothing in the
/// wider photo.
bool _tighterCropEveryoneMatches(
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit,
) {
  final facesA = a.faceCount;
  final facesB = b.faceCount;
  final peopleA = a.people;
  final peopleB = b.people;
  if (facesA == null ||
      facesB == null ||
      peopleA == null ||
      peopleB == null ||
      peopleA.isEmpty ||
      peopleB.isEmpty) {
    return false;
  }
  if ((facesA - facesB).abs() != 2 || math.min(facesA, facesB) < 3) {
    return false;
  }
  final (matched, total) = clothingMatchCount(
    peopleA,
    peopleB,
    clothingLimitFor(a, b, limit),
  );
  return total >= 3 && matched == total;
}

/// Colour and layout difference up to which two photos that are not directly
/// alike still count as the same scene (Best moments, same-people check).
///
/// The colour limit equals the one a direct colour link allows (0.10): the
/// same people against a different background (a counter of lamps, then a
/// window) differ by 0.09 to 0.14 in the scan details, the same scene by 0.08
/// or less. Crowds, whose clothing says little, get a little more room.
const _sameSceneColour = 0.10;
const _sameSceneColourCrowd = 0.13;
const _sameSceneLayout = 0.22;

/// Looser limits for [_mergeAlikeGroups]: "mostly the same background". A
/// tighter or wider crop of one scene differs by up to 0.15 in colour and 0.16
/// in layout; a clearly different place by 0.21 and 0.24 or more.
const _mostlySameColour = 0.16;
const _mostlySameLayout = 0.18;

/// Best moments, two to five people with the same number in both photos and
/// everyone matching in clothing: the colour link allows 0.12 instead of 0.10
/// when the colour layout is as close as 0.10 (the same scene, a slightly
/// different crop). A different background differs by 0.15 or more in layout.
const _nearSceneColour = 0.12;

/// Best shots "Same people only": the same people read a little differently in
/// a wide shot and a closer one (the crop, a raised arm, the light), by up to
/// 0.06 to 0.16 in the scan details. When two photos show the same number of
/// people (two or more), one face is at least 1.5 times the other's area, and
/// the background is the same (colour 0.10, layout 0.12), the clothing limit
/// is 1.4 times the plain one. A different group of people against the same
/// backdrop still has to match everyone within that.
const _strictZoomRatio = 1.5;
const _strictZoomSlack = 1.4;
const _strictZoomColour = 0.10;
const _strictZoomLayout = 0.12;

double _strictZoomLimit(
  SimilarityThresholds thresholds,
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit,
) {
  if (!thresholds.strictPeople) return limit;
  final faces = a.faceCount;
  if (faces == null || faces < 2 || faces != b.faceCount) return limit;
  final areaA = a.largestFaceArea;
  final areaB = b.largestFaceArea;
  final layoutA = a.colorLayout;
  final layoutB = b.colorLayout;
  final histA = a.colorHistogram;
  final histB = b.colorHistogram;
  if (areaA == null ||
      areaB == null ||
      areaA <= 0 ||
      areaB <= 0 ||
      layoutA == null ||
      layoutB == null ||
      histA == null ||
      histB == null) {
    return limit;
  }
  if (math.max(areaA, areaB) < _strictZoomRatio * math.min(areaA, areaB) ||
      layoutDistance(layoutA, layoutB) > _strictZoomLayout ||
      histogramDistance(histA, histB) > _strictZoomColour) {
    return limit;
  }
  return math.min(0.99, limit * _strictZoomSlack);
}

/// Best moments, a wide shot against a close-up of the same two or three
/// people (one face at least four times the other's area): the colour limit
/// is 0.16 instead of 0.10 and clothing may differ by 0.35 instead of 0.25.
const _bigZoomRatio = 4.0;
const _bigZoomColour = 0.16;
const _bigZoomClothingSlack = 1.4;
const _nearSceneLayout = 0.10;

/// Best moments, four or five people in nearly the same frame (shape difference
/// up to 26, layout 0.10, colour 0.08): a balloon or a raised arm hides some
/// clothing, so half of the people matching is enough. A different family at
/// the same backdrop differs in the picture or in most of the clothing.
const _backdropHash = 26;
const _backdropLayout = 0.10;
const _backdropColour = 0.08;

/// Best moments, joining two groups: clothing may differ by this much more
/// than the plain limit (a pair or trio, same scene, every other check passes).
const _joinClothingSlack = 1.2;

bool _sameBackdropMostMatch(
  SimilarityThresholds thresholds,
  SimilarityCandidate a,
  SimilarityCandidate b,
  double limit,
) {
  if (!thresholds.partitionSamePeople || !thresholds.sceneOverridesClothing) {
    return false;
  }
  final peopleA = a.people;
  final peopleB = b.people;
  final layoutA = a.colorLayout;
  final layoutB = b.colorLayout;
  final histA = a.colorHistogram;
  final histB = b.colorHistogram;
  if (peopleA == null ||
      peopleB == null ||
      layoutA == null ||
      layoutB == null ||
      histA == null ||
      histB == null) {
    return false;
  }
  final faces = a.faceCount;
  if (faces == null || faces != b.faceCount || faces < 4 || faces > 5) {
    return false;
  }
  if (hammingDistance(a.visualHash, b.visualHash) > _backdropHash ||
      layoutDistance(layoutA, layoutB) > _backdropLayout ||
      histogramDistance(histA, histB) > _backdropColour) {
    return false;
  }
  final (matched, total) = clothingMatchCount(peopleA, peopleB, limit);
  return total >= 4 && matched * 2 >= total;
}

bool _sameScene(
  SimilarityCandidate a,
  SimilarityCandidate b, {
  double colour = _sameSceneColour,
  double layout = _sameSceneLayout,
}) {
  final histA = a.colorHistogram;
  final histB = b.colorHistogram;
  if (histA != null &&
      histB != null &&
      histogramDistance(histA, histB) > colour) {
    return false;
  }
  final layoutA = a.colorLayout;
  final layoutB = b.colorLayout;
  return layoutA == null ||
      layoutB == null ||
      layoutDistance(layoutA, layoutB) <= layout;
}

/// "shape difference 12, layout 0.05, colour 0.02": how far apart two photos
/// are on the picture checks, for the scan details.
String pairNumbers(SimilarityCandidate a, SimilarityCandidate b) {
  final layoutA = a.colorLayout;
  final layoutB = b.colorLayout;
  final histA = a.colorHistogram;
  final histB = b.colorHistogram;
  return [
    'shape difference ${hammingDistance(a.visualHash, b.visualHash)}',
    if (layoutA != null && layoutB != null)
      'layout ${layoutDistance(layoutA, layoutB).toStringAsFixed(2)}',
    if (histA != null && histB != null)
      'colour ${histogramDistance(histA, histB).toStringAsFixed(2)}',
  ].join(', ');
}

/// Whether [earlier] and [current] are directly alike under [thresholds]:
/// null when they are, otherwise the first check that failed. Grouping and
/// the "why not grouped" notes both use this, so a note can never disagree
/// with what the scan did. [relax] above 1 is the looser pass that attaches
/// leftover photos to a group.
PairMiss? pairMiss(
  SimilarityCandidate earlier,
  SimilarityCandidate current,
  SimilarityThresholds thresholds, [
  double relax = 1.0,
]) {
  if (thresholds.partitionSamePeople) {
    earlier = earlier.asMainPeople();
    current = current.asMainPeople();
  }
  // Photos known to be taken far apart are different moments, however alike
  // they look.
  if (thresholds.maxLinkGapMs > 0 &&
      earlier.captureSource == CaptureSource.exif &&
      current.captureSource == CaptureSource.exif &&
      (current.capturedAt - earlier.capturedAt).abs() >
          thresholds.maxLinkGapMs) {
    return PairMiss.timeApart;
  }
  // Photos known to be taken in different places are different moments.
  if (thresholds.maxPlaceMeters > 0 &&
      earlier.latitude != null &&
      earlier.longitude != null &&
      current.latitude != null &&
      current.longitude != null &&
      distanceMeters(
            earlier.latitude!,
            earlier.longitude!,
            current.latitude!,
            current.longitude!,
          ) >
          thresholds.maxPlaceMeters) {
    return PairMiss.placeApart;
  }
  final earlierFaces = earlier.faceCount;
  final currentFaces = current.faceCount;
  // The loosest tier (colours only) also wants the same number of people.
  final sameFaces =
      earlierFaces == null ||
      currentFaces == null ||
      earlierFaces == currentFaces;
  if (faceCountsConflict(
    earlierFaces,
    currentFaces,
    thresholds.maxFaceCountDifference,
    exactUpTo: thresholds.exactFacesUpTo,
  )) {
    return PairMiss.faceCount;
  }
  if (thresholds.splitComposition &&
      compositionsConflict(earlierFaces, currentFaces)) {
    return PairMiss.composition;
  }
  // A person in one photo and nobody in the other is a different picture.
  if (thresholds.requireSamePeople &&
      earlierFaces != null &&
      currentFaces != null &&
      (earlierFaces == 0) != (currentFaces == 0)) {
    return PairMiss.personVsNone;
  }
  final distance = hammingDistance(earlier.visualHash, current.visualHash);
  if (earlier.isDocument || current.isDocument) {
    // Pages of text look alike at low resolution, so a document links only
    // to a near-identical copy of itself.
    final detailA = earlier.documentDetail;
    final detailB = current.documentDetail;
    if (earlier.isDocument &&
        current.isDocument &&
        detailA != null &&
        detailB != null &&
        distance <= thresholds.documentHashDistance &&
        layoutDistance(detailA, detailB) <= thresholds.documentDetailDistance) {
      return null;
    }
    return PairMiss.document;
  }
  // One photo has a face but no clothing colours (blurred, or the clothes
  // blend into the scene) while the other has them: with only the background
  // to go on, a different person in the same room would match, so such a pair
  // must be a near-identical shot.
  if (thresholds.maxSubjectDistance < 1.0) {
    bool noClothes(SimilarityCandidate c) =>
        (c.faceCount ?? 0) > 0 && !(c.people?.isNotEmpty ?? false);
    // With "same people only" a pair that has faces but no clothing to
    // compare on either side is held to the same near-identical test.
    final lacksEvidence = thresholds.requireSamePeople
        ? noClothes(earlier) || noClothes(current)
        : noClothes(earlier) != noClothes(current);
    if (lacksEvidence) {
      final la = earlier.colorLayout;
      final lb = current.colorLayout;
      final near =
          distance <= thresholds.noLayoutHashDistance &&
          (la == null || lb == null || layoutDistance(la, lb) <= 0.05);
      return near ? null : PairMiss.noClothing;
    }
  }
  // A trustworthy camera time (never a file date) can confirm a match that the
  // pictures alone only suggest, however the structure changed.
  final trusted =
      thresholds.trustedGapMs > 0 &&
      earlier.captureSource == CaptureSource.exif &&
      current.captureSource == CaptureSource.exif &&
      (current.capturedAt - earlier.capturedAt).abs() <=
          thresholds.trustedGapMs;
  final hashGate =
      (math.max(
                thresholds.shiftHashDistance,
                thresholds.histLinkDistance > 0
                    ? thresholds.histHashDistance
                    : 0,
              ) *
              (relax > 1 ? 1.25 : 1.0))
          .round();
  final peopleTier =
      thresholds.peopleHistDistance > 0 &&
      thresholds.maxSubjectDistance < 1.0 &&
      (earlier.people?.isNotEmpty ?? false) &&
      (current.people?.isNotEmpty ?? false);
  // Best moments: the same two or three people photographed again from nearer
  // or further away (one face at least twice the size of the other's), every
  // one of them matching in clothing. The structure changes with the zoom,
  // the colours do not.
  final faceAreaA = earlier.largestFaceArea;
  final faceAreaB = current.largestFaceArea;
  final zoomTier =
      thresholds.partitionSamePeople &&
      earlierFaces != null &&
      earlierFaces == currentFaces &&
      earlierFaces >= 2 &&
      earlierFaces <= 3 &&
      (earlier.people?.isNotEmpty ?? false) &&
      (current.people?.isNotEmpty ?? false) &&
      faceAreaA != null &&
      faceAreaB != null &&
      faceAreaA > 0 &&
      faceAreaB > 0 &&
      math.max(faceAreaA, faceAreaB) >= 2 * math.min(faceAreaA, faceAreaB);
  // A much bigger zoom (one face at least four times the other's area, a wide
  // shot against a close-up): the background crop and the clothing below the
  // face change a lot, so both get more room.
  final bigZoom =
      zoomTier &&
      math.max(faceAreaA, faceAreaB) >=
          _bigZoomRatio * math.min(faceAreaA, faceAreaB);
  if (distance > hashGate && !trusted && !peopleTier && !zoomTier) {
    return PairMiss.framing;
  }
  // Same people in the same clothes: everyone in the photo with fewer people
  // must have a match in the other one. Photos taken minutes apart at the same
  // place get more slack: people swap places, turn around or hold something
  // that covers their clothes.
  final subjectLimit = trusted
      ? math.min(1.0, thresholds.maxSubjectDistance * 1.6)
      : thresholds.maxSubjectDistance *
            (thresholds.requireSamePeople ? _samePeopleLimitScale : 1.0);
  var oneMissAllowed = false;
  final clothesLimit = bigZoom
      ? math.min(0.99, subjectLimit * _bigZoomClothingSlack)
      : _strictZoomLimit(thresholds, earlier, current, subjectLimit);
  if (peopleClothingConflict(
    earlier,
    current,
    clothesLimit,
    strict:
        thresholds.strictPeople || _tightClothing(thresholds, earlier, current),
  )) {
    if (!thresholds.sceneOverridesClothing ||
        !(_onlyOnePersonDiffers(
              earlier,
              current,
              subjectLimit,
              minPeople: thresholds.strictPeople || thresholds.partitionSamePeople ? 3 : 2,
              relax: !_tightClothing(thresholds, earlier, current),
            ) ||
            _sameBackdropMostMatch(
              thresholds,
              earlier,
              current,
              subjectLimit,
            ))) {
      if (!_sameOutfitHalfMatch(thresholds, earlier, current, subjectLimit)) {
        return PairMiss.clothing;
      }
    }
    oneMissAllowed = true;
  }
  final a = earlier.colorLayout;
  final b = current.colorLayout;
  var linked = false;
  if (a == null || b == null) {
    linked = distance <= thresholds.noLayoutHashDistance;
  } else {
    final layout = layoutDistance(a, b);
    linked =
        (distance <= thresholds.maxLinkDistance &&
            layout <= thresholds.layoutLinkDistance * relax) ||
        (distance <= thresholds.shiftHashDistance &&
            layout <= thresholds.shiftLayoutDistance * relax);
    // People moved or the camera zoomed: structure changed, colours did not.
    final histA = earlier.colorHistogram;
    final histB = current.colorHistogram;
    if (!linked &&
        thresholds.histLinkDistance > 0 &&
        histA != null &&
        histB != null &&
        distance <=
            (thresholds.histHashDistance * (relax > 1 ? 1.25 : 1.0)) &&
        (sameFaces ||
            (thresholds.partitionSamePeople &&
                _oneMoreFaceEveryoneMatches(earlier, current, subjectLimit))) &&
        layout <= thresholds.histLayoutDistance * relax &&
        histogramDistance(histA, histB) <= thresholds.histLinkDistance * relax) {
      linked = true;
    }
  }
  if (!linked && trusted && !oneMissAllowed) {
    final histA = earlier.colorHistogram;
    final histB = current.colorHistogram;
    linked =
        histA != null &&
        histB != null &&
        a != null &&
        b != null &&
        histogramDistance(histA, histB) <= thresholds.trustedColorDistance &&
        layoutDistance(a, b) <= thresholds.trustedLayoutDistance;
  }
  if (!linked && peopleTier && !oneMissAllowed) {
    // The same people in the same clothes against a similar background: pose
    // and framing do not matter.
    final histA = earlier.colorHistogram;
    final histB = current.colorHistogram;
    final byPeople =
        histA != null &&
        histB != null &&
        histogramDistance(histA, histB) <= thresholds.peopleHistDistance * relax &&
        (a == null || b == null || layoutDistance(a, b) <= 0.30);
    // Best shots: this link ignores the picture's structure, so a camera time
    // that is far apart (different days) outweighs it: similar clothes on
    // another day are not the same shot. Best moments has its own time window.
    final farApart =
        !thresholds.partitionSamePeople &&
        earlier.captureSource == CaptureSource.exif &&
        current.captureSource == CaptureSource.exif &&
        (current.capturedAt - earlier.capturedAt).abs() > peopleTierMaxGapMs;
    if (byPeople && farApart) return PairMiss.timeApart;
    linked = byPeople;
  }
  if (!linked && zoomTier && !oneMissAllowed) {
    final histA = earlier.colorHistogram;
    final histB = current.colorHistogram;
    linked =
        histA != null &&
        histB != null &&
        histogramDistance(histA, histB) <=
            (bigZoom ? _bigZoomColour : 0.10) * relax &&
        (a == null || b == null || layoutDistance(a, b) <= 0.30);
  }
  if (!linked &&
      !oneMissAllowed &&
      thresholds.partitionSamePeople &&
      sameFaces &&
      earlierFaces != null &&
      earlierFaces >= 2 &&
      earlierFaces <= 5 &&
      (earlier.people?.isNotEmpty ?? false) &&
      (current.people?.isNotEmpty ?? false) &&
      a != null &&
      b != null &&
      distance <= thresholds.histHashDistance) {
    final histA = earlier.colorHistogram;
    final histB = current.colorHistogram;
    linked =
        histA != null &&
        histB != null &&
        layoutDistance(a, b) <= _nearSceneLayout &&
        histogramDistance(histA, histB) <= _nearSceneColour * relax;
  }
  return linked ? null : PairMiss.notCloseEnough;
}

/// A plain-language reason why [a] and [b] were not grouped as the same shot
/// under [thresholds], or null when they pass every check (so the group they
/// would form was split by another photo).
///
/// This only explains; it never changes how photos are grouped. It reports the
/// check [pairMiss] failed, the same one the grouping used.
String? pairMissReason(
  SimilarityCandidate a,
  SimilarityCandidate b,
  SimilarityThresholds thresholds,
) {
  if (thresholds.partitionSamePeople) {
    a = a.asMainPeople();
    b = b.asMainPeople();
  }
  final miss = pairMiss(a, b, thresholds);
  switch (miss) {
    case null:
      return null;
    case PairMiss.timeApart:
      final minutes = ((a.capturedAt - b.capturedAt).abs() / 60000).round();
      if (minutes >= 2 * 24 * 60) {
        return 'They were taken about ${(minutes / (24 * 60)).round()} days '
            'apart.';
      }
      if (minutes >= 120) {
        return 'They were taken about ${(minutes / 60).round()} hours apart.';
      }
      return minutes >= 1
          ? 'They were taken about $minutes minutes apart.'
          : 'They were taken too far apart in time.';
    case PairMiss.placeApart:
      return 'They were taken in different places.';
    case PairMiss.faceCount:
      return 'One shows ${a.faceCount} people and the other ${b.faceCount}, '
          'which is too different a number of faces.';
    case PairMiss.composition:
      return 'One is a different kind of people photo (one person, a pair or '
          'a group) than the other.';
    case PairMiss.personVsNone:
      return 'One shows people and the other shows nobody.';
    case PairMiss.document:
      return 'One looks like a document, which only matches a near-identical '
          'copy.';
    case PairMiss.noClothing:
      return 'The clothing of the people in one of them could not be read, so '
          'only a near-identical shot would match.';
    case PairMiss.framing:
      final distance = hammingDistance(a.visualHash, b.visualHash);
      return 'The framing and layout differ too much (difference $distance).';
    case PairMiss.clothing:
      final peopleA = a.people;
      final peopleB = b.people;
      if (peopleA == null || peopleB == null) {
        return 'Someone in one photo has no match in clothing in the other.';
      }
      final baseLimit = _strictZoomLimit(
        thresholds,
        a,
        b,
        thresholds.maxSubjectDistance *
            (thresholds.requireSamePeople ? _samePeopleLimitScale : 1.0),
      );
      final strictNow =
          thresholds.strictPeople || _tightClothing(thresholds, a, b);
      final limit = strictNow ? baseLimit : clothingLimitFor(a, b, baseLimit);
      final (matched, total) = clothingMatchCount(peopleA, peopleB, limit);
      final needed =
          total -
          (strictNow
              ? (total >= 4 ? 1 : 0)
              : clothingMissesAllowed(total, isPartlyReadCrowd(a, b)));
      return 'Only $matched of the $total people read in one photo match '
          'clothing in the other (at least $needed needed), so they may be '
          'different people '
          '(closest clothing differences ${_clothingNumbers(peopleA, peopleB)}; '
          'whole-group outfit difference ${_outfitNumber(peopleA, peopleB)}; '
          'limit ${limit.toStringAsFixed(2)}).';
    case PairMiss.notCloseEnough:
      final bits = hammingDistance(a.visualHash, b.visualHash);
      final layoutA = a.colorLayout;
      final layoutB = b.colorLayout;
      final histA = a.colorHistogram;
      final histB = b.colorHistogram;
      final numbers = <String>[
        'shape difference $bits',
        if (layoutA != null && layoutB != null)
          'layout ${layoutDistance(layoutA, layoutB).toStringAsFixed(2)}',
        if (histA != null && histB != null)
          'colour ${histogramDistance(histA, histB).toStringAsFixed(2)}',
      ];
      return 'Their colours and layout were not close enough overall '
          '(${numbers.join(', ')}).';
  }
}
