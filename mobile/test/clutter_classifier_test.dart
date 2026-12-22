import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/features/photos/clutter/clutter_classifier.dart';
import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart';
import 'package:pictoiq_mobile/shared/photo_content.dart';
import 'package:pictoiq_mobile/shared/shot_ranking.dart';

FolderScanPhoto _photo(
  String name, {
  String? path,
  double sharpness = 200,
  double meanLuma = 120,
  double shadowClip = 0,
  double highlightClip = 0,
  double megapixels = 12,
  int faces = 0,
  double? largestFaceArea,
  List<PhotoLabel>? labels,
  bool document = false,
  int size = 1000,
  bool withFeatures = true,
}) => FolderScanPhoto(
  uri: 'content://test/$name',
  name: name,
  relativePath: path ?? name,
  size: size,
  modifiedAt: 1700000000000,
  sha256: null,
  visualHash: 0,
  qualityScore: 0,
  qualityNotes: const [],
  previewBytes: null,
  isDocument: document,
  features: withFeatures
      ? ShotFeatures(
          signals: ImageSignals(
            sharpness: sharpness,
            meanLuma: meanLuma,
            highlightClip: highlightClip,
            shadowClip: shadowClip,
          ),
          megapixels: megapixels,
          labels: labels,
          faces: FaceSignals(
            count: faces,
            largestFaceArea: largestFaceArea,
            eyesOpenMin: null,
            smileAverage: null,
          ),
        )
      : null,
);

void main() {
  group('looksLikeScreenshot', () {
    test('matches common Android screenshot names and folders', () {
      expect(looksLikeScreenshot('Screenshot_20260101-101010.png', 'a.png'), isTrue);
      expect(looksLikeScreenshot('Screen_Shot_1.png', 'a.png'), isTrue);
      expect(looksLikeScreenshot('screen-capture.png', 'a.png'), isTrue);
      expect(looksLikeScreenshot('x.png', 'Screenshots/x.png'), isTrue);
      expect(looksLikeScreenshot('IMG_1234.jpg', 'Camera/IMG_1234.jpg'), isFalse);
    });
  });

  group('clutterKindOf', () {
    test('a normal photo is not clutter', () {
      expect(clutterKindOf(_photo('IMG_1.jpg')), isNull);
    });

    test('screenshot by name wins over other reasons', () {
      final photo = _photo('Screenshot_1.png', document: true, sharpness: 1);
      expect(clutterKindOf(photo), ClutterKind.screenshot);
    });

    test('screenshot needs no analysis data', () {
      final photo = _photo('Screenshot_1.png', withFeatures: false);
      expect(clutterKindOf(photo), ClutterKind.screenshot);
    });

    test('document without faces', () {
      expect(clutterKindOf(_photo('scan.jpg', document: true)), ClutterKind.document);
    });

    test('document-like image with a face is not a document', () {
      expect(clutterKindOf(_photo('p.jpg', document: true, faces: 1)), isNull);
    });

    test('black and white frames are blank', () {
      expect(
        clutterKindOf(_photo('b.jpg', meanLuma: 5, shadowClip: 0.95)),
        ClutterKind.blank,
      );
      expect(
        clutterKindOf(_photo('w.jpg', meanLuma: 250, highlightClip: 0.95)),
        ClutterKind.blank,
      );
    });

    test('a very dark frame is blank even with a few lit pixels', () {
      expect(
        clutterKindOf(_photo('d.jpg', meanLuma: 25, shadowClip: 0.7)),
        ClutterKind.blank,
      );
    });

    test('a moderately dark photo is kept', () {
      expect(clutterKindOf(_photo('n.jpg', meanLuma: 60, shadowClip: 0.3)), isNull);
    });

    test('blurry when soft everywhere', () {
      expect(clutterKindOf(_photo('s.jpg', sharpness: 5)), ClutterKind.blurry);
    });

    test('a soft photo with a face is kept', () {
      expect(clutterKindOf(_photo('s.jpg', sharpness: 5, faces: 2)), isNull);
    });

    test('tiny images', () {
      expect(clutterKindOf(_photo('t.jpg', megapixels: 0.1)), ClutterKind.small);
      expect(clutterKindOf(_photo('t.jpg', megapixels: 2)), isNull);
    });

    test('thresholds can be changed', () {
      const strict = ClutterThresholds(blurrySharpness: 300);
      expect(
        clutterKindOf(_photo('s.jpg', sharpness: 200), thresholds: strict),
        ClutterKind.blurry,
      );
    });

    test('a photo with no analysis and no screenshot name is not clutter', () {
      expect(clutterKindOf(_photo('x.jpg', withFeatures: false)), isNull);
    });
  });

  group('findClutter', () {
    test('lists each photo once, grouped by kind, largest first', () {
      final items = findClutter([
        _photo('ok.jpg'),
        _photo('blur_small.jpg', sharpness: 1, size: 10),
        _photo('blur_big.jpg', sharpness: 1, size: 500),
        _photo('Screenshot_1.png', size: 50),
      ]);
      expect([for (final i in items) i.photo.name], [
        'Screenshot_1.png',
        'blur_big.jpg',
        'blur_small.jpg',
      ]);
      expect(items.first.kind, ClutterKind.screenshot);
    });

    test('leaves out the kinds that are turned off', () {
      final photos = [
        _photo('Screenshot_1.png'),
        _photo('blur.jpg', sharpness: 1),
      ];
      final items = findClutter(photos, leaveOut: {ClutterKind.screenshot});
      expect([for (final i in items) i.photo.name], ['blur.jpg']);
      expect(
        findClutter(photos, leaveOut: {...ClutterKind.values}),
        isEmpty,
      );
    });

    test('blur sensitivity changes what counts as blurry', () {
      final photo = _photo('s.jpg', sharpness: 20);
      ClutterThresholds at(ClutterBlur blur) =>
          ClutterThresholds(blurrySharpness: blur.sharpness);
      expect(clutterKindOf(photo, thresholds: at(ClutterBlur.relaxed)), isNull);
      expect(clutterKindOf(photo, thresholds: at(ClutterBlur.balanced)), isNull);
      expect(
        clutterKindOf(photo, thresholds: at(ClutterBlur.strict)),
        ClutterKind.blurry,
      );
    });

    test('returns nothing for a clean folder', () {
      expect(findClutter([_photo('a.jpg'), _photo('b.jpg')]), isEmpty);
    });
  });

  group('party photos with small faces', () {
    const roomLabels = [
      PhotoLabel('Table', 0.9),
      PhotoLabel('Furniture', 0.85),
      PhotoLabel('Tableware', 0.7),
      PhotoLabel('Party', 0.6),
    ];

    test('a room full of small faces is not an object photo', () {
      final party = _photo(
        'party.jpg',
        faces: 4,
        largestFaceArea: 0.0008, // all faces tiny, none prominent
        labels: roomLabels,
      );
      expect(clutterKindOf(party), isNull);
    });

    test('two small faces are enough', () {
      final group = _photo(
        'group.jpg',
        faces: 2,
        largestFaceArea: 0.0005,
        labels: roomLabels,
      );
      expect(clutterKindOf(group), isNull);
    });

    test('one tiny far-away face behind a slide is still a screen photo', () {
      final talk = _photo(
        'talk.jpg',
        faces: 1,
        largestFaceArea: 0.0004,
        labels: const [
          PhotoLabel('Projection screen', 0.9),
          PhotoLabel('Presentation', 0.8),
        ],
      );
      expect(clutterKindOf(talk), ClutterKind.screenOrObject);
    });

    test('a decoration photo with no faces is still an object photo', () {
      final diyas = _photo('diya.jpg', labels: roomLabels);
      expect(clutterKindOf(diyas), ClutterKind.screenOrObject);
    });

    test('the crowd rule can be changed', () {
      final group = _photo(
        'group.jpg',
        faces: 2,
        largestFaceArea: 0.0005,
        labels: roomLabels,
      );
      expect(
        clutterKindOf(group, thresholds: const ClutterThresholds(crowdFaces: 3)),
        ClutterKind.screenOrObject,
      );
    });
  });
}
