import 'dart:io' show Directory, File, Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart' show PlatformException;
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:google_mlkit_image_labeling/google_mlkit_image_labeling.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart'
    show getTemporaryDirectory;
import 'package:photo_manager/photo_manager.dart'
    show
        AndroidPermission,
        AssetEntity,
        AssetPathEntity,
        FilterOptionGroup,
        OrderOption,
        OrderOptionType,
        PermissionRequestOption,
        PermissionState,
        PhotoManager,
        RequestType,
        ThumbnailSize;
import 'package:saf/saf.dart';

import 'package:pictoiq_mobile/core/config/app_limits.dart';
import 'package:pictoiq_mobile/core/config/feature_flags.dart';
import 'package:pictoiq_mobile/core/media/image_processing.dart';
import 'package:pictoiq_mobile/shared/photo_content.dart';
import 'package:pictoiq_mobile/shared/sensitive_content.dart'
    show sensitiveThreshold;
import 'package:pictoiq_mobile/shared/shot_ranking.dart';
import 'package:pictoiq_mobile/shared/similarity_grouping.dart';
import 'package:pictoiq_mobile/shared/sunglasses.dart';

class _ShotAnalysis {
  const _ShotAnalysis({
    required this.visualHash,
    required this.captureTime,
    required this.signals,
    required this.megapixels,
    required this.preview,
    required this.faceBitmap,
    required this.faceWidth,
    required this.faceHeight,
    required this.colorHistogram,
    required this.colorLayout,
    required this.isDocument,
    required this.documentDetail,
    this.location,
  });

  /// (latitude, longitude) from EXIF, when present.
  final (double, double)? location;

  final int visualHash;
  final (int, int) captureTime;
  final ImageSignals signals;
  final double megapixels;
  final Uint8List preview;

  /// Raw RGBA pixels (width x height x 4 bytes) handed to face detection;
  /// null when face signals are turned off or the pixels could not be built.
  final Uint8List? faceBitmap;
  final int faceWidth;
  final int faceHeight;

  /// Colour profile used to link quick shots whose framing differs.
  final List<double> colorHistogram;

  /// Where the colours are, used to tell scenes apart by their background.
  final List<double> colorLayout;

  /// Looks like a page of text or similar (see [looksLikeDocument]).
  final bool isDocument;
  final List<double>? documentDetail;
}

/// True for files a phone saved as a screenshot or screen recording frame,
/// recognised by their name or folder (for example `Screenshot_2026-11-12.jpg`
/// or `Pictures/Screenshots/`). These are treated like documents: left out of
/// best shot results when that setting is on.
bool looksLikeScreenshotFile(String name, String relativePath) =>
    _screenshotName.hasMatch(name) || _screenshotName.hasMatch(relativePath);

final RegExp _screenshotName = RegExp(
  r'screen[ _-]?shot|screen[ _-]?cap|screen[ _-]?record',
  caseSensitive: false,
);

class FolderScanPhoto {
  const FolderScanPhoto({
    required this.uri,
    required this.name,
    required this.relativePath,
    required this.size,
    required this.modifiedAt,
    required this.sha256,
    required this.visualHash,
    required this.qualityScore,
    required this.qualityNotes,
    required this.previewBytes,
    this.capturedAt = 0,
    this.captureSource = captureSourceUnknown,
    this.features,
    this.colorHistogram,
    this.colorLayout,
    this.isDocument = false,
    this.documentDetail,
    this.latitude,
    this.longitude,
    this.isFavorite = false,
  });

  /// True when the person marked this photo as a favourite in their gallery.
  /// A favourite is always kept, never offered for removal.
  final bool isFavorite;

  /// Where the photo was taken (degrees) when its EXIF says so.
  final double? latitude;
  final double? longitude;

  /// Where [capturedAt] came from. Times from different sources are never
  /// compared with each other, because EXIF stores local wall-clock time while
  /// the file's modified time is a real instant.
  static const captureSourceUnknown = CaptureSource.unknown;
  static const captureSourceExif = CaptureSource.exif;
  static const captureSourceModified = CaptureSource.modified;

  final String uri;
  final String name;
  final String relativePath;
  final int size;
  final int modifiedAt;
  final String? sha256;
  final int visualHash;
  final int qualityScore;
  final List<String> qualityNotes;
  final Uint8List? previewBytes;

  /// Capture time in milliseconds, or 0 when unknown.
  final int capturedAt;
  final int captureSource;

  /// Measurements the best-shot ranking works from. Null for exact-duplicate
  /// scans, which do not analyse pixels.
  final ShotFeatures? features;

  /// Colour profile for grouping quick shots; null for exact-duplicate scans.
  final List<double>? colorHistogram;

  /// Colour arrangement for grouping by content; null for exact scans.
  final List<double>? colorLayout;

  /// Document-like image; faces found later can override this.
  final bool isDocument;
  final List<double>? documentDetail;

  /// True for a document-like image with no faces in it, or for any file that
  /// is named or stored like a screenshot (a screenshot of a chat or post can
  /// show a face, but it is still a screenshot, not a photo).
  bool get isDocumentLike =>
      looksLikeScreenshotFile(name, relativePath) ||
      (isDocument && !(features?.faces?.hasProminentFace ?? false));

  FolderScanPhoto withPreviewBytes(Uint8List? bytes) => FolderScanPhoto(
    uri: uri,
    name: name,
    relativePath: relativePath,
    size: size,
    modifiedAt: modifiedAt,
    sha256: sha256,
    visualHash: visualHash,
    qualityScore: qualityScore,
    qualityNotes: qualityNotes,
    previewBytes: bytes,
    capturedAt: capturedAt,
    captureSource: captureSource,
    features: features,
    colorHistogram: colorHistogram,
    colorLayout: colorLayout,
    isDocument: isDocument,
    documentDetail: documentDetail,
    latitude: latitude,
    longitude: longitude,
    isFavorite: isFavorite,
  );

  /// Copy carrying the group-relative score and reasons from [rankShots].
  FolderScanPhoto withQuality({
    required int score,
    required List<String> notes,
  }) => FolderScanPhoto(
    uri: uri,
    name: name,
    relativePath: relativePath,
    size: size,
    modifiedAt: modifiedAt,
    sha256: sha256,
    visualHash: visualHash,
    qualityScore: score,
    qualityNotes: notes,
    previewBytes: previewBytes,
    capturedAt: capturedAt,
    captureSource: captureSource,
    features: features,
    colorHistogram: colorHistogram,
    colorLayout: colorLayout,
    isDocument: isDocument,
    documentDetail: documentDetail,
    latitude: latitude,
    longitude: longitude,
    isFavorite: isFavorite,
  );

  DateTime? get modifiedDate =>
      modifiedAt <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(modifiedAt);
}

enum FolderDateRange {
  today('Today'),
  week('Last 7 days'),
  month('Last 30 days'),
  currentFolder('Current folder'),
  custom('Custom range');

  const FolderDateRange(this.label);

  final String label;
}

class FolderSelection {
  const FolderSelection({
    required this.uri,
    required this.name,
    this.albumId,
    this.count,
  });

  final String uri;
  final String name;
  final String? albumId;
  final int? count;
}

class FolderDuplicateGroup {
  FolderDuplicateGroup({
    required this.id,
    required List<FolderScanPhoto> photos,
    this.evidence,
    this.ranking,
  }) : photos = List.unmodifiable(photos);

  final String id;
  final List<FolderScanPhoto> photos;

  /// How sure PictoIQ is that these are the same scene, and why. Null for
  /// exact-duplicate groups, which are byte-for-byte identical.
  final SimilarityEvidence? evidence;

  /// Why the photos are ordered as they are. Null for exact-duplicate groups.
  final GroupRanking? ranking;

  List<FolderScanPhoto> get oldestFirst {
    final sorted = [...photos];
    sorted.sort((left, right) {
      final leftDate = left.modifiedAt > 0
          ? left.modifiedAt
          : 0x7fffffffffffffff;
      final rightDate = right.modifiedAt > 0
          ? right.modifiedAt
          : 0x7fffffffffffffff;
      final byDate = leftDate.compareTo(rightDate);
      if (byDate != 0) return byDate;
      return left.relativePath.compareTo(right.relativePath);
    });
    return sorted;
  }

  /// This group without the photos in [removed], re-ranked from what is left.
  /// Null when fewer than two photos remain, so it is no longer a group.
  FolderDuplicateGroup? without(Set<String> removed) {
    final left = [
      for (final photo in photos)
        if (!removed.contains(photo.uri)) photo,
    ];
    // A group of one (a lone good photo) stays; a group that is reduced to
    // fewer than two photos is no longer a group.
    if (left.isEmpty || (left.length < 2 && photos.length > 1)) return null;
    if (left.length == photos.length) return this;
    final evidence = this.evidence;
    if (evidence == null) return FolderDuplicateGroup(id: id, photos: left);
    return rankedGroup(left, evidence, id: id);
  }

  FolderScanPhoto get original => oldestFirst.first;
  List<FolderScanPhoto> get newerCopies => oldestFirst.skip(1).toList();
  List<FolderScanPhoto> get bestFirst {
    final ranked = ranking;
    if (ranked != null) {
      final byId = {for (final photo in photos) photo.uri: photo};
      final ordered = [
        for (final shot in ranked.shots)
          if (byId[shot.id] != null) byId[shot.id]!,
      ];
      if (ordered.length == photos.length) return ordered;
    }
    final sorted = [...photos];
    sorted.sort((a, b) {
      final byQuality = b.qualityScore.compareTo(a.qualityScore);
      return byQuality != 0
          ? byQuality
          : a.relativePath.compareTo(b.relativePath);
    });
    return sorted;
  }

  FolderScanPhoto get recommended => bestFirst.first;
  List<FolderScanPhoto> get otherShots => bestFirst.skip(1).toList();
}

class FolderScanResult {
  const FolderScanResult({
    required this.folderUri,
    required this.folderName,
    required this.imagesScanned,
    required this.duplicateGroups,
    required this.bestShotsScan,
    required this.dateRange,
    this.rangeStart,
    this.rangeEnd,
    this.imagesSkipped = 0,
    this.imageFilesFound = 0,
    this.imagesOutsideDateRange = 0,
    this.imagesOverLimit = 0,
    this.scannedPhotos = const [],
    this.skippedNames = const [],
    this.documentsLeftOut = 0,
  });

  final String folderUri;
  final String folderName;
  final int imagesScanned;
  final List<FolderDuplicateGroup> duplicateGroups;
  final bool bestShotsScan;
  final FolderDateRange dateRange;

  /// The first and last day the scan covered (null for "Current folder").
  final DateTime? rangeStart;
  final DateTime? rangeEnd;

  /// The date range in words for result screens, for example
  /// "Last 7 days (25 Oct 2026 – 1 Nov 2026)" or "All dates".
  String get rangeDescription {
    if (dateRange == FolderDateRange.currentFolder) return 'All dates';
    String day(DateTime d) {
      const months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      return '${d.day} ${months[d.month - 1]} ${d.year}';
    }

    final from = rangeStart;
    final to = rangeEnd;
    final dates = from != null && to != null
        ? '${day(from)} – ${day(to)}'
        : from != null
        ? 'from ${day(from)}'
        : to != null
        ? 'up to ${day(to)}'
        : null;
    if (dateRange == FolderDateRange.custom) return dates ?? 'Custom range';
    return dates == null ? dateRange.label : '${dateRange.label} ($dates)';
  }

  /// Images that could not be read or decoded (for example HEIC files) and
  /// were left out of the scan, so they can never be offered for deletion.
  final int imagesSkipped;

  /// Image files seen in the folder before the date filter was applied.
  final int imageFilesFound;

  /// Image files left out because they are older than the chosen date range.
  final int imagesOutsideDateRange;

  /// Photos not scanned because the folder had more than the most one scan
  /// looks at (see `AppLimits.scanMaxPhotos`); the newest are scanned.
  final int imagesOverLimit;

  /// Date of the oldest photo that was scanned, or null when none had a date.
  /// When some photos were not scanned, this is how far back the scan reached.
  DateTime? get oldestScannedDate {
    DateTime? oldest;
    for (final photo in scannedPhotos) {
      final date = photo.modifiedDate;
      if (date != null && (oldest == null || date.isBefore(oldest))) {
        oldest = date;
      }
    }
    return oldest;
  }

  /// Every photo that was read and analysed, grouped or not, so the user can
  /// check what the scan actually looked at.
  final List<FolderScanPhoto> scannedPhotos;

  /// Paths of files that could not be read or decoded.
  final List<String> skippedNames;

  /// Document-like images left out of grouping (see [DocumentMode]).
  final int documentsLeftOut;

  /// This result after the photos in [removed] were deleted: groups shrink
  /// or disappear and similar-photo groups are re-ranked, without scanning the
  /// folder again.
  FolderScanResult withoutPhotos(Set<String> removed) {
    if (removed.isEmpty) return this;
    final groups = <FolderDuplicateGroup>[];
    var removedCount = 0;
    for (final group in duplicateGroups) {
      removedCount += group.photos.where((p) => removed.contains(p.uri)).length;
      final updated = group.without(removed);
      if (updated != null) groups.add(updated);
    }
    return FolderScanResult(
      folderUri: folderUri,
      folderName: folderName,
      imagesScanned: math.max(0, imagesScanned - removedCount),
      duplicateGroups: List.unmodifiable(groups),
      bestShotsScan: bestShotsScan,
      dateRange: dateRange,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      imagesSkipped: imagesSkipped,
      imageFilesFound: imageFilesFound,
      imagesOutsideDateRange: imagesOutsideDateRange,
      imagesOverLimit: imagesOverLimit,
      scannedPhotos: List.unmodifiable([
        for (final photo in scannedPhotos)
          if (!removed.contains(photo.uri)) photo,
      ]),
      skippedNames: skippedNames,
      documentsLeftOut: documentsLeftOut,
    );
  }

  /// This result with [uri] taken out of the group [groupId] (the person said
  /// it is not the same scene). Nothing is deleted; the photo just stops being
  /// offered for removal with that group, and the group is re-ranked.
  FolderScanResult withoutFromGroup(String groupId, String uri) {
    final groups = <FolderDuplicateGroup>[];
    for (final group in duplicateGroups) {
      if (group.id != groupId) {
        groups.add(group);
        continue;
      }
      final updated = group.without({uri});
      if (updated != null) groups.add(updated);
    }
    return FolderScanResult(
      folderUri: folderUri,
      folderName: folderName,
      imagesScanned: imagesScanned,
      duplicateGroups: List.unmodifiable(groups),
      bestShotsScan: bestShotsScan,
      dateRange: dateRange,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      imagesSkipped: imagesSkipped,
      imageFilesFound: imageFilesFound,
      imagesOutsideDateRange: imagesOutsideDateRange,
      imagesOverLimit: imagesOverLimit,
      scannedPhotos: scannedPhotos,
      skippedNames: skippedNames,
      documentsLeftOut: documentsLeftOut,
    );
  }

  /// This result with the photos in [uris] taken out of their groups (not
  /// deleted). Groups left with fewer than two photos disappear.
  FolderScanResult withoutFromGroups(Set<String> uris) {
    if (uris.isEmpty) return this;
    final groups = <FolderDuplicateGroup>[];
    for (final group in duplicateGroups) {
      final updated = group.without(uris);
      if (updated != null) groups.add(updated);
    }
    return FolderScanResult(
      folderUri: folderUri,
      folderName: folderName,
      imagesScanned: imagesScanned,
      duplicateGroups: List.unmodifiable(groups),
      bestShotsScan: bestShotsScan,
      dateRange: dateRange,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      imagesSkipped: imagesSkipped,
      imageFilesFound: imageFilesFound,
      imagesOutsideDateRange: imagesOutsideDateRange,
      imagesOverLimit: imagesOverLimit,
      scannedPhotos: scannedPhotos,
      skippedNames: skippedNames,
      documentsLeftOut: documentsLeftOut,
    );
  }

  /// This result without the groups in [groupIds] (set aside, not deleted).
  FolderScanResult withoutGroups(Set<String> groupIds) {
    if (groupIds.isEmpty) return this;
    return FolderScanResult(
      folderUri: folderUri,
      folderName: folderName,
      imagesScanned: imagesScanned,
      duplicateGroups: List.unmodifiable([
        for (final group in duplicateGroups)
          if (!groupIds.contains(group.id)) group,
      ]),
      bestShotsScan: bestShotsScan,
      dateRange: dateRange,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      imagesSkipped: imagesSkipped,
      imageFilesFound: imageFilesFound,
      imagesOutsideDateRange: imagesOutsideDateRange,
      imagesOverLimit: imagesOverLimit,
      scannedPhotos: scannedPhotos,
      skippedNames: skippedNames,
      documentsLeftOut: documentsLeftOut,
    );
  }

  /// This result with the whole group [groupId] set aside (skipped). Nothing
  /// is deleted; the group just stops being offered.
  FolderScanResult withoutGroup(String groupId) => FolderScanResult(
    folderUri: folderUri,
    folderName: folderName,
    imagesScanned: imagesScanned,
    duplicateGroups: List.unmodifiable([
      for (final group in duplicateGroups)
        if (group.id != groupId) group,
    ]),
    bestShotsScan: bestShotsScan,
    dateRange: dateRange,
    rangeStart: rangeStart,
    rangeEnd: rangeEnd,
    imagesSkipped: imagesSkipped,
    imageFilesFound: imageFilesFound,
    imagesOutsideDateRange: imagesOutsideDateRange,
    imagesOverLimit: imagesOverLimit,
    scannedPhotos: scannedPhotos,
    skippedNames: skippedNames,
    documentsLeftOut: documentsLeftOut,
  );

  int get duplicateFileCount =>
      duplicateGroups.fold(0, (count, group) => count + group.photos.length);

  List<FolderScanPhoto> get removablePhotos => duplicateGroups
      .expand((group) => bestShotsScan ? group.otherShots : group.newerCopies)
      .toList(growable: false);

  int get reclaimableBytes =>
      removablePhotos.fold(0, (total, photo) => total + photo.size);
}

/// Thrown by [FolderDuplicateScanner.scanUri] when the caller asked to stop.
class ScanCancelled implements Exception {
  const ScanCancelled();

  @override
  String toString() => 'Scan cancelled';
}

Future<Uint8List?> _largePreviewInIsolate(Uint8List bytes) => Isolate.run(() {
  // Sharp enough to zoom into: 3072 pixels on the long side (was 2048).
  final decoded = decodeAnalysisImage(bytes, edge: 3072);
  return decoded == null
      ? null
      : encodePreview(decoded, edge: 3072, quality: 92);
});

/// A photo album from the phone's media library (Camera, Screenshots, ...).
class MediaAlbum {
  const MediaAlbum({required this.id, required this.name, required this.count});

  final String id;
  final String name;
  final int count;

  /// The [FolderSelection] that scans this album.
  FolderSelection get selection => FolderSelection(
    uri: '${FolderDuplicateScanner.albumPrefix}$id',
    name: name,
    albumId: id,
    count: count,
  );
}

/// One file found while listing a folder or album, before any filtering.
class _SourceFile {
  const _SourceFile({
    required this.uri,
    required this.name,
    required this.relativePath,
    required this.length,
    required this.lastModified,
    required this.dateMs,
    this.isCandidate = true,
    this.isFavorite = false,
  });

  /// Marked as a favourite in the phone's gallery (media library only).
  final bool isFavorite;

  final String uri;
  final String name;
  final String relativePath;
  final int length;
  final int lastModified;

  /// The date the date-range filter uses (date taken for the media library,
  /// modified time for folders).
  final int dateMs;

  /// False for directories, thumbnails and non-image files.
  final bool isCandidate;
}

/// The most recent modified time in [group], for newest-first ordering.
int _newestModified(FolderDuplicateGroup group) => group.photos.fold(
  0,
  (newest, photo) => photo.modifiedAt > newest ? photo.modifiedAt : newest,
);

/// Runs [_analyzeShot] in a background isolate. A top-level function keeps
/// the closure's captured state to just these arguments; a closure built
/// inside the scan loop would drag the scan's callbacks and results into the
/// message, which an isolate cannot receive.
Future<_ShotAnalysis?> _analyzeInIsolate(
  Uint8List bytes,
  int modifiedAt,
  String name,
  bool useFaceSignals,
) => Isolate.run(
  () => FolderDuplicateScanner._analyzeShot(
    bytes,
    modifiedAt,
    name,
    useFaceSignals,
  ),
);

class FolderDuplicateScanner {
  FolderDuplicateScanner({
    Saf? saf,
    this.thresholds = SimilarityThresholds.content,
  }) : _saf = saf ?? Saf();

  final Saf _saf;

  /// A [FolderSelection.uri] that starts with this is a media-library album.
  static const albumPrefix = 'album:';

  /// A photo uri that starts with this lives in the media library.
  static const mediaPrefix = 'media:';

  /// Asks for access to the phone's photos. True when granted (full or the
  /// photos the user chose to share).
  ///
  /// When videos are switched off for the build (see [FeatureFlags]) only
  /// photo access is requested, so a photo-only app never asks for videos.
  /// What Android last said about photo access and how many albums it then
  /// listed. Shown on the album picker to help find permission problems.
  String accessDetail = '';

  Future<bool> requestMediaAccess() async {
    final state = await PhotoManager.requestPermissionExtend(
      requestOption: PermissionRequestOption(
        androidPermission: AndroidPermission(
          type: FeatureFlags.current.videoEnabled
              ? RequestType.common
              : RequestType.image,
          mediaLocation: false,
        ),
      ),
    );
    accessDetail = 'Android reports: ${state.name}.';
    return state == PermissionState.authorized ||
        state == PermissionState.limited;
  }

  Future<List<AssetPathEntity>>? _albumPathsCache;

  /// Albums are looked up once per screen visit (see [listAlbums]), then
  /// reused for covers and scans.
  Future<List<AssetPathEntity>> _albumPaths({bool refresh = false}) {
    if (refresh || _albumPathsCache == null) {
      _albumPathsCache = PhotoManager.getAssetPathList(
        type: RequestType.image,
        hasAll: true,
        // Newest photos first, stated outright rather than left to the
        // device's default order.
        filterOption: FilterOptionGroup(
          orders: [OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
    }
    return _albumPathsCache!;
  }

  /// Every album with at least one photo: "All photos" first, then the
  /// biggest albums.
  Future<List<MediaAlbum>> listAlbums() async {
    final albums = <MediaAlbum>[];
    final all = <MediaAlbum>[];
    for (final path in await _albumPaths(refresh: true)) {
      final count = await path.assetCountAsync;
      if (count == 0) continue;
      final album = MediaAlbum(
        id: path.id,
        name: path.isAll ? 'All photos' : path.name,
        count: count,
      );
      (path.isAll ? all : albums).add(album);
    }
    albums.sort((a, b) => b.count.compareTo(a.count));
    accessDetail =
        '$accessDetail Photo albums found: ${all.length + albums.length}.';
    return [...all, ...albums];
  }

  Future<AssetPathEntity?> _albumPath(String id, {bool refresh = false}) async {
    for (final path in await _albumPaths(refresh: refresh)) {
      if (path.id == id) return path;
    }
    return null;
  }

  /// Photos [start] up to [end] (newest first) of the album [id].
  Future<List<AssetEntity>> albumAssets(String id, int start, int end) async {
    final path = await _albumPath(id);
    if (path == null) return const [];
    return path.getAssetListRange(start: start, end: end);
  }

  /// Small pictures for photos [start] up to [end] of album [id].
  Future<List<Uint8List?>> albumThumbnails(String id, int start, int end) async {
    final assets = await albumAssets(id, start, end);
    return Future.wait([
      for (final asset in assets)
        asset.thumbnailDataWithSize(const ThumbnailSize.square(240)),
    ]);
  }

  /// The photo at [index] of album [id], for the enlarged view.
  Future<Uint8List?> albumPhoto(String id, int index) async {
    final assets = await albumAssets(id, index, index + 1);
    if (assets.isEmpty) return null;
    final bytes = await assets.first.originBytes;
    if (bytes == null || bytes.length > maxEncodedImageBytes) return null;
    return bytes;
  }

  /// A small cover picture for an album: its newest photo.
  Future<Uint8List?> albumCover(String id) async {
    final assets = await albumAssets(id, 0, 1);
    if (assets.isEmpty) return null;
    return assets.first.thumbnailDataWithSize(const ThumbnailSize.square(320));
  }

  Stream<_SourceFile> _listSaf(String folderUri) async* {
    await for (final entry in _saf.walk(folderUri)) {
      final file = entry.file;
      yield _SourceFile(
        uri: file.uri,
        name: file.name,
        relativePath: entry.relativePath,
        length: file.length,
        lastModified: file.lastModified,
        dateMs: file.lastModified,
        isCandidate:
            !file.isDir &&
            !_isSystemThumbnail(entry.relativePath) &&
            _isImage(file.name, file.mimeType),
      );
    }
  }

  Stream<_SourceFile> _listAlbum(String albumUri) async* {
    // Look the album up again for every scan: the list kept from when the
    // screen opened would not include a photo taken since (build 66).
    final path = await _albumPath(
      albumUri.substring(albumPrefix.length),
      refresh: true,
    );
    if (path == null) return;
    final count = await path.assetCountAsync;
    const page = 300;
    for (var start = 0; start < count; start += page) {
      final assets = await path.getAssetListRange(
        start: start,
        end: math.min(start + page, count),
      );
      for (final asset in assets) {
        final title = asset.title ?? await asset.titleAsync;
        yield _SourceFile(
          uri: '$mediaPrefix${asset.id}',
          name: title,
          relativePath: '${asset.relativePath ?? ''}$title',
          length: 0,
          lastModified: asset.modifiedDateTime.millisecondsSinceEpoch,
          dateMs: asset.createDateTime.millisecondsSinceEpoch,
          isFavorite: asset.isFavorite,
        );
      }
    }
  }

  /// The whole encoded file, from the media library or a picked folder.
  Future<Uint8List> _readAll(String uri) async {
    if (uri.startsWith(mediaPrefix)) {
      final asset = await AssetEntity.fromId(uri.substring(mediaPrefix.length));
      final bytes = await asset?.originBytes;
      if (bytes == null) throw const FormatException('Photo is unavailable.');
      if (bytes.length > maxEncodedImageBytes) {
        throw const FormatException('Image exceeds the 64 MiB analysis limit.');
      }
      return bytes;
    }
    return collectImageBytes(await _saf.readFileStream(uri));
  }

  /// A JPEG copy (longest side 1024) made by Android's own decoder, for photos
  /// the built-in decoder cannot open. Null when Android cannot make one.
  Future<Uint8List?> _androidCopy(String uri) async {
    try {
      final asset = await AssetEntity.fromId(uri.substring(mediaPrefix.length));
      return await asset?.thumbnailDataWithSize(
        const ThumbnailSize(1024, 1024),
        quality: 90,
      );
    } catch (error) {
      debugPrint('Android copy failed: ${error.runtimeType}');
      return null;
    }
  }

  /// Limits for grouping similar photos and rating the confidence of a group.
  final SimilarityThresholds thresholds;

  /// The latest reason a face or label check failed (for the explanation).
  String? _lastFaceError;
  String? _lastLabelError;

  /// ML Kit calls run one at a time. Decoding still runs in parallel, but
  /// several native detector calls at once are not needed and can fail.
  Future<void> _mlTail = Future<void>.value();
  Future<T> _serialMl<T>(Future<T> Function() job) {
    final run = _mlTail.then((_) => job());
    _mlTail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  final FaceDetector _faceDetector = FaceDetector(
    options: FaceDetectorOptions(
      enableClassification: true,
      enableLandmarks: true,
      performanceMode: FaceDetectorMode.accurate,
    ),
  );

  static const _imageExtensions = {
    '.avif',
    '.bmp',
    '.dng',
    '.gif',
    '.heic',
    '.heif',
    '.jfif',
    '.jpe',
    '.jpeg',
    '.jpg',
    '.png',
    '.tif',
    '.tiff',
    '.webp',
  };

  Future<FolderSelection?> pickFolder() async {
    final folder = await _saf.pickDirectory(
      writePermission: true,
      persistablePermission: true,
    );
    if (folder == null) return null;
    return FolderSelection(uri: folder.uri, name: folder.name);
  }

  Future<FolderScanResult?> pickAndScan({
    FolderDateRange dateRange = FolderDateRange.currentFolder,
    void Function(int imagesScanned)? onProgress,
  }) async {
    final folder = await _saf.pickDirectory(
      writePermission: true,
      persistablePermission: true,
    );
    if (folder == null) return null;
    return scanUri(
      folder.uri,
      folderName: folder.name,
      dateRange: dateRange,
      onProgress: onProgress,
    );
  }

  Future<FolderScanResult?> pickAndScanBestShots({
    FolderDateRange dateRange = FolderDateRange.currentFolder,
    void Function(int imagesScanned)? onProgress,
  }) async {
    final folder = await _saf.pickDirectory(
      writePermission: true,
      persistablePermission: true,
    );
    if (folder == null) return null;
    return scanUri(
      folder.uri,
      folderName: folder.name,
      bestShotsScan: true,
      dateRange: dateRange,
      onProgress: onProgress,
    );
  }

  Future<FolderScanResult> scanUri(
    String folderUri, {
    required String folderName,
    bool bestShotsScan = false,
    bool useFaceSignals = true,

    /// False for the clutter scan, which only needs each photo's
    /// measurements and skips grouping the photos.
    bool groupShots = true,

    /// Whether a clearly good photo with nothing similar to it is listed as a
    /// group of its own (Best moments does; Best shots does not).
    bool includeLoneShots = true,
    bool groupSessions = false,
    SimilarityThresholds? thresholds,
    DocumentMode documentMode = DocumentMode.leaveOut,
    ContentFilter contentFilter = ContentFilter.everything,
    FolderDateRange dateRange = FolderDateRange.currentFolder,
    DateTime? rangeFrom,
    DateTime? rangeTo,
    int? concurrency,
    int maxPhotos = AppLimits.scanMaxPhotos,
    void Function(int found, int checked)? onListed,
    void Function(int total)? onTotal,
    void Function(int imagesScanned)? onProgress,
    bool Function()? shouldCancel,

    /// Scores a photo's preview from 0 (fine) to 1 (sensitive). When given,
    /// every analysed photo is checked as it is scanned. Sensitive photos are
    /// then kept in the results (the app locks and blurs them) instead of
    /// being dropped by the people or scenery filter.
    Future<double?> Function(Uint8List preview)? sensitiveScorer,

    /// Receives each score, so the app can reuse it when sharing.
    Map<String, double>? sensitiveScores,
  }) async {
    final sensitiveUris = <String>{};
    final images = <FolderScanPhoto>[];
    var imagesScanned = 0;
    var imagesSkipped = 0;
    var imageFilesFound = 0;
    var imagesOutsideDateRange = 0;
    var imagesOverLimit = 0;
    final skippedNames = <String>[];
    Object? firstError;
    final now = DateTime.now();
    // Photos modified before [lower] or from [upper] on are left out.
    final DateTime? lower;
    final DateTime? upper;
    switch (dateRange) {
      case FolderDateRange.today:
        lower = DateTime(now.year, now.month, now.day);
        upper = null;
      case FolderDateRange.week:
        lower = now.subtract(const Duration(days: 7));
        upper = null;
      case FolderDateRange.month:
        lower = now.subtract(const Duration(days: 30));
        upper = null;
      case FolderDateRange.custom:
        lower = rangeFrom == null
            ? null
            : DateTime(rangeFrom.year, rangeFrom.month, rangeFrom.day);
        // The end day is included, so the limit is the start of the next day.
        upper = rangeTo == null
            ? null
            : DateTime(rangeTo.year, rangeTo.month, rangeTo.day + 1);
      case FolderDateRange.currentFolder:
        lower = null;
        upper = null;
    }
    // The last day shown with the results: today for the quick ranges.
    final DateTime? shownEnd = switch (dateRange) {
      FolderDateRange.currentFolder => null,
      FolderDateRange.custom =>
        rangeTo == null
            ? null
            : DateTime(rangeTo.year, rangeTo.month, rangeTo.day),
      _ => DateTime(now.year, now.month, now.day),
    };

    // List the folder first (cheap), so the total is known and the slow part,
    // reading and analysing each photo, can run several at a time.
    final pending =
        <({
          String uri,
          String name,
          String relativePath,
          int length,
          int lastModified,
          bool isFavorite,
        })>[];
    var checked = 0;
    final source = folderUri.startsWith(albumPrefix)
        ? _listAlbum(folderUri)
        : _listSaf(folderUri);
    await for (final file in source) {
      if (shouldCancel?.call() ?? false) throw const ScanCancelled();
      checked += 1;
      // Report every file looked at (not just photos), so a folder full of
      // other files or out-of-range photos still shows movement.
      if (checked % 40 == 0) onListed?.call(pending.length, checked);
      if (!file.isCandidate) continue;
      imageFilesFound += 1;
      if (lower != null || upper != null) {
        final modified = file.dateMs <= 0
            ? null
            : DateTime.fromMillisecondsSinceEpoch(file.dateMs);
        if (modified == null ||
            (lower != null && modified.isBefore(lower)) ||
            (upper != null && !modified.isBefore(upper))) {
          imagesOutsideDateRange += 1;
          continue;
        }
      }
      pending.add((
        uri: file.uri,
        name: file.name,
        relativePath: file.relativePath,
        length: file.length,
        lastModified: file.lastModified,
        isFavorite: file.isFavorite,
      ));
    }
    // One scan looks at a limited number of photos: the newest.
    final limited = newestWithinLimit(
      pending,
      (file) => file.lastModified,
      maxPhotos,
    );
    imagesOverLimit = pending.length - limited.length;
    if (imagesOverLimit > 0) {
      pending
        ..clear()
        ..addAll(limited);
    }
    onListed?.call(pending.length, checked);
    onTotal?.call(pending.length);

    Future<void> processOne(
      ({
        String uri,
        String name,
        String relativePath,
        int length,
        int lastModified,
        bool isFavorite,
      })
      file,
    ) async {
      final entry = file;
      try {
        String? digest;
        _ShotAnalysis? analysis;
        var size = file.length;
        String? decodeProblem;
        if (bestShotsScan) {
          try {
            final bytes = await _readAll(file.uri);
            if (file.uri.startsWith(mediaPrefix)) size = bytes.length;
            analysis = await _analyzeInIsolate(
              bytes,
              file.lastModified,
              file.name,
              useFaceSignals || contentFilter != ContentFilter.everything,
            );
            if (analysis == null) decodeProblem = 'format not readable';
          } catch (error) {
            decodeProblem = error.runtimeType.toString();
          }
          // Some phone photos (Samsung camera files in particular) cannot be
          // opened by the built-in decoder. Android's own decoder can, so ask
          // it for a 1024-pixel copy and analyse that instead. The copy has
          // no location, and the camera time comes from the file name.
          if (analysis == null && file.uri.startsWith(mediaPrefix)) {
            final copy = await _androidCopy(file.uri);
            if (copy != null) {
              try {
                analysis = await _analyzeInIsolate(
                  copy,
                  file.lastModified,
                  file.name,
                  useFaceSignals || contentFilter != ContentFilter.everything,
                );
              } catch (error) {
                decodeProblem = error.runtimeType.toString();
              }
            }
          }
        } else if (file.uri.startsWith(mediaPrefix)) {
          final bytes = await _readAll(file.uri);
          size = bytes.length;
          digest = sha256.convert(bytes).toString();
        } else {
          digest = (await sha256.bind(await _saf.readFileStream(file.uri)).first)
              .toString();
        }
        if (bestShotsScan && analysis == null) {
          // Formats neither decoder can read (RAW...) have no visual
          // fingerprint. Leave them out so they are never grouped together or
          // offered for deletion.
          imagesSkipped += 1;
          skippedNames.add(
            decodeProblem == null
                ? entry.relativePath
                : '${entry.relativePath} ($decodeProblem)',
          );
          onProgress?.call(imagesScanned + imagesSkipped);
          return;
        }
        final visualHash = analysis?.visualHash ?? 0;
        final (capturedAt, captureSource) = analysis == null
            ? (0, FolderScanPhoto.captureSourceUnknown)
            : analysis.captureTime;
        ShotFeatures? features;
        if (analysis != null) {
          final faceBitmap = analysis.faceBitmap;
          final faces = !useFaceSignals || faceBitmap == null
              ? null
              : await _detectFaces(
                  faceBitmap,
                  analysis.faceWidth,
                  analysis.faceHeight,
                );
          // Photos with faces are people photos already, so only the rest
          // need the (slower) labeller.
          final labels =
              contentFilter == ContentFilter.everything ||
                  faceBitmap == null ||
                  (faces?.hasProminentFace ?? false)
              ? null
              : await _labelContent(
                  faceBitmap,
                  analysis.faceWidth,
                  analysis.faceHeight,
                );
          final preview = analysis.preview;
          double? sensitiveScore;
          var sensitiveFailed = false;
          if (sensitiveScorer != null && !analysis.isDocument) {
            final score = await _serialMl(() => _safeScore(sensitiveScorer, preview));
            sensitiveScore = score;
            if (score == null) {
              sensitiveFailed = true;
            }
            if (score != null) {
              sensitiveScores?[file.uri] = score;
              if (score >= sensitiveThreshold) sensitiveUris.add(file.uri);
            }
          }
          final notes = <String>[
            if (sensitiveFailed)
              'The sensitive-content check did not run for this photo.',
            if (sensitiveScore != null)
              'Sensitive-content score ${sensitiveScore.toStringAsFixed(2)} '
                  '(locked from ${sensitiveThreshold.toStringAsFixed(2)}).',
            if (!useFaceSignals)
              'Faces were not checked: "Use faces and eyes when ranking" is off.'
            else if (faceBitmap == null)
              'Faces were not checked: no picture could be prepared for the check.'
            else if (faces == null)
              'The face check failed (${_lastFaceError ?? 'unknown error'}).',
            if (contentFilter == ContentFilter.everything)
              'Objects were not checked: the filter was All photos when this scan ran.'
            else if (faceBitmap == null)
              'Objects were not checked: no picture could be prepared for the check.'
            else if (faces?.hasProminentFace ?? false)
              'Objects were not checked: a clear face was found.'
            else if (labels == null)
              'The object check failed (${_lastLabelError ?? 'unknown error'}).',
          ];
          features = ShotFeatures(
            signals: analysis.signals,
            megapixels: analysis.megapixels,
            faces: faces,
            labels: labels,
            notes: notes,
          );
        }
        // Scores are relative to the rest of a group, so they are filled in
        // after grouping (see _groupSimilarShots).
        final photo = FolderScanPhoto(
          uri: file.uri,
          name: file.name,
          relativePath: entry.relativePath,
          size: size,
          modifiedAt: file.lastModified,
          sha256: digest,
          visualHash: visualHash,
          qualityScore: 0,
          qualityNotes: const [],
          previewBytes: analysis?.preview,
          capturedAt: capturedAt,
          captureSource: captureSource,
          features: features,
          colorHistogram: analysis?.colorHistogram,
          colorLayout: analysis?.colorLayout,
          isDocument:
              (analysis?.isDocument ?? false) ||
              looksLikeScreenshotFile(file.name, entry.relativePath),
          documentDetail: analysis?.documentDetail,
          latitude: analysis?.location?.$1,
          longitude: analysis?.location?.$2,
          isFavorite: file.isFavorite,
        );
        images.add(photo);
        imagesScanned += 1;
        onProgress?.call(imagesScanned + imagesSkipped);
      } catch (error) {
        debugPrint('Folder image processing failed: ${error.runtimeType}');
        // One unreadable or corrupt file must not abort the whole scan.
        firstError ??= error;
        imagesSkipped += 1;
        skippedNames.add(entry.relativePath);
        onProgress?.call(imagesScanned + imagesSkipped);
      }
    }

    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        if (shouldCancel?.call() ?? false) throw const ScanCancelled();
        final index = nextIndex++;
        if (index >= pending.length) return;
        await processOne(pending[index]);
      }
    }

    await Future.wait([
      for (var i = 0; i < math.max(1, concurrency ?? defaultScanConcurrency()); i++)
        worker(),
    ]);
    // Workers finish in any order; keep results stable.
    images.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    skippedNames.sort();

    // If nothing could be read because of errors (for example the folder
    // permission was revoked), surface the failure instead of an empty result.
    final scanError = firstError;
    if (imagesScanned == 0 && scanError != null) throw scanError;

    final duplicates = <FolderDuplicateGroup>[];
    if (bestShotsScan) {
      if (groupShots) {
        duplicates.addAll(
          _groupSimilarShots(
            images,
            thresholds ?? this.thresholds,
            documentMode,
            contentFilter,
            sensitiveUris,
            includeLoneShots: includeLoneShots,
          ),
        );
      }
      duplicates.sort((a, b) {
        final byDate = _newestModified(b).compareTo(_newestModified(a));
        return byDate != 0 ? byDate : a.id.compareTo(b.id);
      });
    } else {
      final exactGroups = <String, List<FolderScanPhoto>>{};
      for (final photo in images) {
        exactGroups.putIfAbsent(photo.sha256!, () => []).add(photo);
      }
      duplicates.addAll(
        exactGroups.entries
            .where((entry) => entry.value.length > 1)
            .map(
              (entry) =>
                  FolderDuplicateGroup(id: entry.key, photos: entry.value),
            ),
      );
      // Newest photos first.
      duplicates.sort((a, b) {
        final byDate = _newestModified(b).compareTo(_newestModified(a));
        return byDate != 0
            ? byDate
            : a.original.relativePath.compareTo(b.original.relativePath);
      });

      final groupsWithPreviews = <FolderDuplicateGroup>[];
      for (final group in duplicates) {
        final photosWithPreviews = <FolderScanPhoto>[];
        for (final photo in group.photos) {
          photosWithPreviews.add(
            photo.withPreviewBytes(await _previewFor(photo.uri)),
          );
        }
        groupsWithPreviews.add(
          FolderDuplicateGroup(
            id: group.id,
            photos: photosWithPreviews,
          ),
        );
      }
      duplicates
        ..clear()
        ..addAll(groupsWithPreviews);
    }

    return FolderScanResult(
      folderUri: folderUri,
      folderName: folderName,
      imagesScanned: imagesScanned,
      duplicateGroups: List.unmodifiable(duplicates),
      bestShotsScan: bestShotsScan,
      dateRange: dateRange,
      rangeStart: lower,
      rangeEnd: shownEnd,
      imagesSkipped: imagesSkipped,
      imageFilesFound: imageFilesFound,
      imagesOutsideDateRange: imagesOutsideDateRange,
      imagesOverLimit: imagesOverLimit,
      scannedPhotos: List.unmodifiable(images),
      skippedNames: List.unmodifiable(skippedNames),
      documentsLeftOut: !bestShotsScan
          ? 0
          : images
                .where(
                  (photo) =>
                      _leftOut(photo, documentMode, contentFilter, sensitiveUris),
                )
                .length,
    );
  }

  /// A preview of one file, for screens that show photos the scan did not
  /// keep a preview for. Null when the file cannot be read or decoded.
  Future<Uint8List?> loadPreview(String uri) => _previewFor(uri);

  Future<void> deleteFile(String uri) async {
    if ((await deleteFiles([uri])).isEmpty) {
      throw const FormatException('The photo could not be deleted.');
    }
  }

  /// Deletes [uris] and returns the ones that were deleted. Media-library
  /// photos go in one request, so Android asks for a single confirmation.
  Future<Set<String>> deleteFiles(List<String> uris) async {
    final deleted = <String>{};
    final media = {
      for (final uri in uris)
        if (uri.startsWith(mediaPrefix)) uri,
    };
    if (media.isNotEmpty) {
      try {
        final done = await PhotoManager.editor.deleteWithIds([
          for (final uri in media) uri.substring(mediaPrefix.length),
        ]);
        deleted.addAll(done.map((id) => '$mediaPrefix$id'));
      } catch (error) {
        debugPrint('Media delete failed: ${error.runtimeType}');
      }
    }
    for (final uri in uris) {
      if (media.contains(uri)) continue;
      try {
        await _saf.delete(uri);
        deleted.add(uri);
      } catch (_) {
        // Left out of the result; the caller reports it as not deleted.
      }
    }
    return deleted;
  }

  Future<Uint8List?> _previewFor(String uri) async {
    try {
      final bytes = await _readAll(uri);
      final preview = await Isolate.run(() {
        final decoded = decodeAnalysisImage(bytes);
        return decoded == null
            ? null
            : encodePreview(decoded, edge: 480, quality: 82);
      });
      if (preview != null) return preview;
    } catch (error) {
      debugPrint('Folder preview decode failed: $error');
    }
    // The Dart decoder could not read it (or it was too big); Android's own
    // decoder usually can, for photos in the media library.
    return _libraryThumbnail(uri, 480);
  }

  /// A thumbnail made by Android for a media-library photo, or null.
  Future<Uint8List?> _libraryThumbnail(String uri, int edge) async {
    if (!uri.startsWith(mediaPrefix)) return null;
    try {
      final asset = await AssetEntity.fromId(uri.substring(mediaPrefix.length));
      return await asset?.thumbnailDataWithSize(ThumbnailSize(edge, edge));
    } catch (error) {
      debugPrint('Library thumbnail unavailable: $error');
      return null;
    }
  }

  /// A sharper picture for the full-screen viewer: the original decoded down
  /// to about 2048 px on its longest side. Null when it cannot be read.
  Future<Uint8List?> loadLargePreview(String uri) async {
    try {
      final bytes = await _readAll(uri);
      final large = await _largePreviewInIsolate(bytes);
      if (large != null) return large;
    } catch (error) {
      debugPrint('Large preview decode failed: $error');
    }
    return _libraryThumbnail(uri, 1600);
  }

  /// Copies the original files of [photos] into a temporary folder so they
  /// can be handed to Android's share sheet (WhatsApp status, Instagram,
  /// Facebook and so on). Photos that cannot be read are skipped. The photos
  /// themselves are never changed or deleted.
  Future<List<String>> prepareForSharing(List<FolderScanPhoto> photos) async {
    final root = await getTemporaryDirectory();
    final folder = Directory(p.join(root.path, 'pictoiq_share'));
    try {
      if (await folder.exists()) await folder.delete(recursive: true);
    } catch (error) {
      debugPrint('Could not clear the share folder: $error');
    }
    await folder.create(recursive: true);
    final paths = <String>[];
    for (var i = 0; i < photos.length; i++) {
      try {
        final bytes = await _readAll(photos[i].uri);
        final name = photos[i].name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final file = File(p.join(folder.path, '${i + 1}_$name'));
        await file.writeAsBytes(bytes, flush: true);
        paths.add(file.path);
      } catch (error) {
        debugPrint('Could not prepare ${photos[i].name} for sharing: $error');
      }
    }
    return paths;
  }

  /// Photo, video and album totals for the home screen. Never asks for
  /// permission: returns null unless photo access was already granted.
  Future<({int photos, int videos, int albums})?> librarySnapshot() async {
    try {
      // Ask about the same access that was requested (photos only when videos
      // are off). The default question covers videos and audio too, which a
      // photo-only app never asked for, so some Android 13 and 14 phones
      // (seen on Samsung) answered "denied" and Home showed no totals.
      final state = await PhotoManager.getPermissionState(
        requestOption: PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: FeatureFlags.current.videoEnabled
                ? RequestType.common
                : RequestType.image,
            mediaLocation: false,
          ),
        ),
      );
      if (state != PermissionState.authorized &&
          state != PermissionState.limited) {
        return null;
      }
    } catch (error) {
      debugPrint('Library access check failed: $error');
      return null;
    }
    // Each total is read on its own, so one that fails does not hide the
    // others.
    var photos = 0;
    try {
      photos = await PhotoManager.getAssetCount(type: RequestType.image);
    } catch (error) {
      debugPrint('Photo total unavailable: $error');
      return null;
    }
    var videos = 0;
    try {
      // A photo-only build has no video permission, so it does not count them.
      if (FeatureFlags.current.videoEnabled) {
        videos = await PhotoManager.getAssetCount(type: RequestType.video);
      }
    } catch (error) {
      debugPrint('Video total unavailable: $error');
    }
    var albums = 0;
    try {
      final paths = await _albumPaths();
      albums = paths.where((path) => !path.isAll).length;
    } catch (error) {
      debugPrint('Album total unavailable: $error');
      _albumPathsCache = null;
    }
    return (photos: photos, videos: videos, albums: albums);
  }

  Future<void> dispose() async {
    await _faceDetector.close();
    await _labeler?.close();
  }


  ImageLabeler? _labeler;

  /// True when a photo must not appear in best shot results: a document (when
  /// documents are left out) or, with the content filter on, anything that is
  /// not people or scenery.
  /// Whether a scan with these filters leaves [photo] out before grouping.
  static bool isLeftOut(
    FolderScanPhoto photo,
    DocumentMode documentMode,
    ContentFilter contentFilter,
  ) => _leftOut(photo, documentMode, contentFilter);

  static bool _leftOut(
    FolderScanPhoto photo,
    DocumentMode documentMode,
    ContentFilter contentFilter, [
    Set<String> sensitive = const {},
  ]) {
    if (documentMode == DocumentMode.leaveOut && photo.isDocumentLike) {
      return true;
    }
    if (contentFilter == ContentFilter.everything) return false;
    if (photo.isDocumentLike) return true;
    // A sensitive photo is kept so it can be shown locked, whatever it shows.
    if (sensitive.contains(photo.uri)) return false;
    final faces = photo.features?.faces;
    // Several faces found are people even when each is small (a crowd, or a
    // shared photo), so such a photo is not mistaken for a picture of things.
    final faceCount = faces == null
        ? null
        : (faces.hasProminentFace || faces.count >= 2 ? faces.count : 0);
    final labels = photo.features?.labels;
    // When people are wanted, a photo whose main person is out of focus is
    // left out: it is a people photo nobody would keep (it is also what the
    // "Unclear people photos" clutter type finds).
    if (contentFilter.includesPeople &&
        faces != null &&
        faces.isUnclearSubject()) {
      return true;
    }
    return switch (contentFilter) {
      ContentFilter.peopleOnly => !isAboutPeople(
        faceCount: faceCount,
        labels: labels,
      ),
      ContentFilter.sceneryOnly => !isAboutScenery(
        faceCount: faceCount,
        labels: labels,
      ),
      _ => !isPeopleOrScenery(faceCount: faceCount, labels: labels),
    };
  }

  Future<double?> _safeScore(
    Future<double?> Function(Uint8List preview) scorer,
    Uint8List preview,
  ) async {
    try {
      return await scorer(preview);
    } catch (_) {
      return null;
    }
  }

  /// Names what is in the photo, using the on-device ML Kit labeller. Returns
  /// null when it fails, so the photo is kept rather than hidden.
  Future<List<PhotoLabel>?> _labelContent(
    Uint8List rgba,
    int width,
    int height,
  ) async {
    try {
      final labeler = _labeler ??= ImageLabeler(
        options: ImageLabelerOptions(confidenceThreshold: 0.4),
      );
      final labels = await _serialMl(
        () => labeler.processImage(
          InputImage.fromBitmap(bitmap: rgba, width: width, height: height),
        ),
      );
      return [
        for (final label in labels) PhotoLabel(label.label, label.confidence),
      ];
    } catch (error) {
      debugPrint('Photo labels unavailable: ${error.runtimeType} $error');
      _lastLabelError = '${error.runtimeType}: $error';
      return null;
    }
  }

  /// Runs face detection on one analysis image. Returns null when detection
  /// fails, so the ranking treats that photo's faces as unknown rather than
  /// absent and ignores face signals for its group.
  Future<FaceSignals?> _detectFaces(
    Uint8List rgba,
    int width,
    int height,
  ) async {
    try {
      // Pixels go straight to the detector. Passing a temporary image file
      // failed on a real phone with a null-pointer error inside Android.
      final faces = await _serialMl(
        () => _faceDetector.processImage(
          InputImage.fromBitmap(bitmap: rgba, width: width, height: height),
        ),
      );
      if (faces.isEmpty) return FaceSignals.none;
      double? eyesOpenMin;
      var smileTotal = 0.0;
      var smileCount = 0;
      var edgeCutoff = false;
      var sunglasses = 0;
      var largestFace = 0.0;
      double? lookingAwayMax;
      var lookingAwayCount = 0;
      final size = (width, height);
      for (final face in faces) {
        // A face this close to the border is probably cut off.
        final box = face.boundingBox;
        largestFace = math.max(largestFace, box.width * box.height);
        final marginX = size.$1 * 0.01;
        final marginY = size.$2 * 0.01;
        if (box.left < marginX ||
            box.top < marginY ||
            box.right > size.$1 - marginX ||
            box.bottom > size.$2 - marginY) {
          edgeCutoff = true;
        }
        final yaw = face.headEulerAngleY;
        if (yaw != null) {
          final turn = yaw.abs();
          if (turn > faceTurnedAwayDegrees) lookingAwayCount++;
          lookingAwayMax = lookingAwayMax == null
              ? turn
              : math.max(lookingAwayMax, turn);
        }
        // Dark glasses hide the eyes, so the detector's eye reading is not
        // trusted for that face.
        final leftEye = face.landmarks[FaceLandmarkType.leftEye]?.position;
        final rightEye = face.landmarks[FaceLandmarkType.rightEye]?.position;
        final glasses = leftEye != null &&
            rightEye != null &&
            eyesHiddenBySunglasses(
              rgba,
              width,
              height,
              leftEye: (leftEye.x.toDouble(), leftEye.y.toDouble()),
              rightEye: (rightEye.x.toDouble(), rightEye.y.toDouble()),
            );
        if (glasses) sunglasses++;
        final eyes = glasses
            ? const <double>[]
            : [
                face.leftEyeOpenProbability,
                face.rightEyeOpenProbability,
              ].whereType<double>();
        for (final eye in eyes) {
          eyesOpenMin = eyesOpenMin == null ? eye : math.min(eyesOpenMin, eye);
        }
        final smile = face.smilingProbability;
        if (smile != null) {
          smileTotal += smile;
          smileCount++;
        }
      }
      // Colours below each of the four largest faces, a rough way to tell
      // differently dressed people apart. Starts under the chin to skip skin.
      // Colours that also fill the rest of the picture (rocks, grass, sky) are
      // subtracted, so the same place cannot make two outfits look alike.
      final bySize = [...faces]
        ..sort(
          (a, b) => (b.boundingBox.width * b.boundingBox.height).compareTo(
            a.boundingBox.width * a.boundingBox.height,
          ),
        );
      // How sharp the largest face is, and how sharp the whole picture is on
      // the same scale: a crisp background behind a soft face is the usual
      // "person is not clear" photo.
      final biggest = bySize.first.boundingBox;
      final faceSharpness = regionSharpness(
        rgba,
        width,
        height,
        biggest.left.floor(),
        biggest.top.floor(),
        biggest.right.ceil(),
        biggest.bottom.ceil(),
      );
      final frameSharpness = regionSharpness(
        rgba,
        width,
        height,
        0,
        0,
        width,
        height,
        step: 3,
      );
      final whole = regionHistogram(rgba, width, height, 0, 0, width, height);
      List<double>? outfitOf(Face face) {
        final box = face.boundingBox;
        final colors = regionHistogram(
          rgba,
          width,
          height,
          (box.center.dx - box.width * 0.6).round(),
          box.bottom.round(),
          (box.center.dx + box.width * 0.6).round(),
          (box.bottom + box.height * 1.6).round(),
        );
        if (colors == null) return null;
        return whole == null ? colors : distinctiveColors(colors, whole);
      }

      final personColors = <List<double>>[];
      for (final face in bySize.take(4)) {
        final outfit = outfitOf(face);
        if (outfit != null) personColors.add(outfit);
      }
      // The people the photo is about (Best moments): leave out faces far in
      // the distance and slivers of people cut by the edge.
      double areaOf(Face face) =>
          face.boundingBox.width * face.boundingBox.height;
      bool touchesEdge(Face face) {
        final box = face.boundingBox;
        return box.left < size.$1 * 0.01 ||
            box.top < size.$2 * 0.01 ||
            box.right > size.$1 - size.$1 * 0.01 ||
            box.bottom > size.$2 - size.$2 * 0.01;
      }

      final largestArea = areaOf(bySize.first);
      final mainFaces = [
        for (final face in bySize)
          if (areaOf(face) >= largestArea * mainFaceMinShare &&
              (!touchesEdge(face) ||
                  areaOf(face) >= largestArea * mainEdgeFaceShare))
            face,
      ];
      final mainColors = <List<double>>[];
      for (final face in mainFaces.take(4)) {
        final outfit = outfitOf(face);
        if (outfit != null) mainColors.add(outfit);
      }
      return FaceSignals(
        count: faces.length,
        mainCount: mainFaces.length,
        mainColors: mainColors.isEmpty ? null : mainColors,
        subjectColors: personColors.isEmpty ? null : personColors.first,
        personColors: personColors.isEmpty ? null : personColors,
        eyesOpenMin: eyesOpenMin,
        smileAverage: smileCount == 0 ? null : smileTotal / smileCount,
        edgeCutoff: edgeCutoff,
        sunglassesCount: sunglasses,
        lookingAwayMax: lookingAwayMax,
        lookingAwayCount: lookingAwayCount,
        largestFaceArea: largestFace / (width * height),
        faceSharpness: faceSharpness,
        frameSharpness: frameSharpness,
      );
    } on PlatformException catch (error) {
      // Keep the detail: the type alone cannot tell a missing model from a
      // bad input image.
      debugPrint(
        'Face signals unavailable: PlatformException '
        'code=${error.code} message=${error.message} details=${error.details}',
      );
      _lastFaceError = 'code=${error.code} ${error.message}';
      return null;
    } catch (error) {
      debugPrint('Face signals unavailable: ${error.runtimeType} $error');
      _lastFaceError = '${error.runtimeType}: $error';
      return null;
    }
  }

  static _ShotAnalysis? _analyzeShot(
    Uint8List bytes,
    int modifiedAt,
    String fileName,
    bool includeFaceImage,
  ) {
    final decoded = decodeAnalysisImage(bytes);
    if (decoded == null) return null;
    final (width, height) =
        readImageSize(bytes) ?? (decoded.width, decoded.height);
    Uint8List? faceBitmap;
    if (includeFaceImage) {
      final rgba = decoded
          .convert(format: img.Format.uint8, numChannels: 4)
          .getBytes(order: img.ChannelOrder.rgba);
      // The detector needs exactly width x height x 4 bytes.
      if (rgba.length == decoded.width * decoded.height * 4) faceBitmap = rgba;
    }
    final isDocument = looksLikeDocument(decoded);
    return _ShotAnalysis(
      visualHash: differenceHash(decoded),
      captureTime: captureTimeOf(decoded, modifiedAt, fileName: fileName),
      signals: measureImage(decoded),
      megapixels: width * height / 1000000,
      preview: encodePreview(decoded),
      faceBitmap: faceBitmap,
      faceWidth: decoded.width,
      faceHeight: decoded.height,
      colorHistogram: colorHistogram(decoded),
      colorLayout: colorLayout(decoded),
      isDocument: isDocument,
      documentDetail: isDocument ? documentDetail(decoded) : null,
      location: gpsOf(decoded),
    );
  }

  /// Groups visually similar photos, rates how sure each group is, and ranks
  /// the photos inside it.
  List<FolderDuplicateGroup> _groupSimilarShots(
    List<FolderScanPhoto> allImages,
    SimilarityThresholds thresholds,
    DocumentMode documentMode,
    ContentFilter contentFilter,
    Set<String> sensitive, {
    bool includeLoneShots = true,
  }) {
    final images = [
      for (final photo in allImages)
        if (!_leftOut(photo, documentMode, contentFilter, sensitive)) photo,
    ];
    final clusters = clusterSimilar(
      [
        for (final photo in images)
          SimilarityCandidate(
            visualHash: photo.visualHash,
            capturedAt: photo.capturedAt,
            captureSource: photo.captureSource,
            tieBreaker: photo.relativePath,
            colorHistogram: photo.colorHistogram,
            colorLayout: photo.colorLayout,
            faceCount: photo.features?.faces?.count,
            subjectColors: photo.features?.faces?.subjectColors,
            personColors: photo.features?.faces?.personColors,
            largestFaceArea: photo.features?.faces?.largestFaceArea,
            mainFaceCount: photo.features?.faces?.mainCount,
            mainPeople: photo.features?.faces?.mainColors,
            isDocument: photo.isDocumentLike,
            documentDetail: photo.documentDetail,
            latitude: photo.latitude,
            longitude: photo.longitude,
          ),
      ],
      thresholds: thresholds,
    );
    final grouped = {for (final cluster in clusters) ...cluster.members};
    return [
      for (final cluster in clusters)
        _rankedGroup([
          for (final index in cluster.members) images[index],
        ], cluster.evidence),
      // A photo with nothing similar to it is still a best moment of its own,
      // when it shows a clearly visible person and has no quality problems
      // (see isMeaningfulMoment).
      for (var i = 0; i < images.length; i++)
        if (includeLoneShots &&
            !grouped.contains(i) &&
            images[i].features != null &&
            isMeaningfulMoment(images[i].features))
          _rankedGroup(
            [images[i]],
            const SimilarityEvidence(
              confidence: SimilarityConfidence.high,
              maxDistance: 0,
              spanMs: 0,
              captureSource: CaptureSource.unknown,
              size: 1,
            ),
          ),
    ];
  }

  FolderDuplicateGroup _rankedGroup(
    List<FolderScanPhoto> members,
    SimilarityEvidence evidence,
  ) => rankedGroup(members, evidence);

  bool _isImage(String name, String? mimeType) {
    if (mimeType?.toLowerCase().startsWith('image/') ?? false) return true;
    return _imageExtensions.contains(p.extension(name).toLowerCase());
  }

  bool _isSystemThumbnail(String relativePath) => p
      .split(relativePath)
      .any((segment) => segment.toLowerCase() == '.thumbnails');
}

/// Ranks [members] against each other and builds the group, copying each
/// photo's group-relative score and reasons onto it.
FolderDuplicateGroup rankedGroup(
  List<FolderScanPhoto> members,
  SimilarityEvidence evidence, {
  String? id,
}) {
  final ranking = rankShots([
    for (final photo in members)
      ShotInput(
        id: photo.uri,
        features: photo.features ?? ShotFeatures.unknown,
        tieBreaker: photo.relativePath,
      ),
  ]);
  final ranked = <FolderScanPhoto>[];
  for (final photo in members) {
    final shot = ranking.shotFor(photo.uri)!;
    ranked.add(
      photo.withQuality(
        score: shot.score,
        notes: [...shot.strengths, ...shot.concerns],
      ),
    );
  }
  return FolderDuplicateGroup(
    id: id ?? members.first.uri,
    photos: ranked,
    evidence: evidence,
    ranking: ranking,
  );
}

/// How many photos are analysed at once. Each runs in its own isolate, so more
/// cores means more at once; capped at 6 because every photo in flight holds
/// its full file in memory. 3 on a small phone, 5 on an 8-core one.
int defaultScanConcurrency([int? cores]) {
  final count = cores ?? Platform.numberOfProcessors;
  return (count ~/ 2 + 1).clamp(3, 6).toInt();
}

/// The [max] items with the latest [modified] time (items with no time, 0,
/// last). All of [items], in their order, when there are no more than [max].
List<T> newestWithinLimit<T>(
  List<T> items,
  int Function(T item) modified,
  int max,
) {
  if (items.length <= max) return items;
  final sorted = [...items]..sort((a, b) => modified(b).compareTo(modified(a)));
  return sorted.take(max).toList();
}
