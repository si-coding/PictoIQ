import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pictoiq_mobile/shared/similarity_grouping.dart';

const _t0 = 1700000000000;

SimilarityCandidate _shot(
  String name,
  int hash,
  int secondsAfterStart, {
  int source = CaptureSource.exif,
}) => SimilarityCandidate(
  visualHash: hash,
  capturedAt: source == CaptureSource.unknown ? 0 : _t0 + secondsAfterStart * 1000,
  captureSource: source,
  tieBreaker: name,
);

/// Sets the lowest [bits] bits, so two hashes built this way differ by
/// exactly the difference between their bit counts.
int _bits(int bits) => bits == 0 ? 0 : (1 << bits) - 1;

List<List<String>> _names(
  List<SimilarityCandidate> shots,
  List<SimilarityCluster> clusters,
) => [
  for (final cluster in clusters)
    [for (final index in cluster.members) shots[index].tieBreaker]..sort(),
]..sort((a, b) => a.first.compareTo(b.first));

img.Image _gradient({bool flipped = false}) {
  final image = img.Image(width: 90, height: 80);
  for (var y = 0; y < 80; y++) {
    for (var x = 0; x < 90; x++) {
      final value = flipped ? 255 - (x * 255 ~/ 89) : x * 255 ~/ 89;
      image.setPixelRgb(x, y, value, value, value);
    }
  }
  return image;
}

void main() {
  group('hash helpers', () {
    test('hammingDistance counts differing bits', () {
      expect(hammingDistance(0, 0), 0);
      expect(hammingDistance(0, 1), 1);
      expect(hammingDistance(0, _bits(10)), 10);
      expect(hammingDistance(0, -1), 64);
      expect(hammingDistance(-1, -1), 0);
    });

    test('differenceHash is stable and reacts to image structure', () {
      expect(differenceHash(_gradient()), differenceHash(_gradient()));
      expect(
        hammingDistance(
          differenceHash(_gradient()),
          differenceHash(_gradient(flipped: true)),
        ),
        greaterThan(32),
      );
    });
  });

  group('clusterSimilar', () {
    test('groups near-identical shots taken seconds apart as high confidence', () {
      final shots = [
        _shot('a', _bits(0), 0),
        _shot('b', _bits(2), 2),
        _shot('c', _bits(1), 4),
      ];
      final clusters = clusterSimilar(shots);
      expect(_names(shots, clusters), [
        ['a', 'b', 'c'],
      ]);
      expect(clusters.single.evidence.confidence, SimilarityConfidence.high);
      expect(clusters.single.evidence.maxDistance, 2);
      expect(clusters.single.evidence.spanMs, 4000);
    });

    test('does not group look-alikes taken far apart', () {
      final shots = [_shot('a', 0, 0), _shot('b', 0, 31)];
      expect(clusterSimilar(shots), isEmpty);
    });

    test('does not group different-looking shots taken together', () {
      final shots = [_shot('a', 0, 0), _shot('b', _bits(20), 1)];
      expect(clusterSimilar(shots), isEmpty);
    });

    test('never compares capture times from different sources', () {
      final shots = [
        _shot('a', 0, 0),
        _shot('b', 0, 0, source: CaptureSource.modified),
      ];
      expect(clusterSimilar(shots), isEmpty);
    });

    test('file-time-only groups are at most medium confidence', () {
      final shots = [
        _shot('a', 0, 0, source: CaptureSource.modified),
        _shot('b', 0, 1, source: CaptureSource.modified),
      ];
      expect(
        clusterSimilar(shots).single.evidence.confidence,
        SimilarityConfidence.medium,
      );
    });

    test('moderate hash differences or a long span lower confidence', () {
      final moderate = [_shot('a', 0, 0), _shot('b', _bits(6), 1)];
      expect(
        clusterSimilar(moderate).single.evidence.confidence,
        SimilarityConfidence.medium,
      );
      final slow = [_shot('a', 0, 0), _shot('b', 0, 15)];
      expect(
        clusterSimilar(slow).single.evidence.confidence,
        SimilarityConfidence.medium,
      );
    });

    test('a chain of look-alikes is flagged low confidence', () {
      // a-b and b-c are within the link limit, but a and c differ by 16 bits.
      final shots = [
        _shot('a', _bits(0), 0),
        _shot('b', _bits(8), 1),
        _shot('c', _bits(16), 2),
      ];
      final clusters = clusterSimilar(shots);
      expect(_names(shots, clusters), [
        ['a', 'b', 'c'],
      ]);
      expect(clusters.single.evidence.maxDistance, 16);
      expect(clusters.single.evidence.confidence, SimilarityConfidence.low);
    });

    test('photos with no capture time group by appearance but are low confidence', () {
      final shots = [
        _shot('a', 0, 0, source: CaptureSource.unknown),
        _shot('b', _bits(1), 0, source: CaptureSource.unknown),
      ];
      final cluster = clusterSimilar(shots).single;
      expect(cluster.evidence.confidence, SimilarityConfidence.low);
      expect(cluster.evidence.spanMs, isNull);
      expect(cluster.evidence.notes.join(' '), contains('No capture time'));
    });

    test('result does not depend on input order', () {
      final shots = [
        _shot('a', 0, 0),
        _shot('b', _bits(2), 3),
        _shot('c', _bits(3), 6),
        _shot('d', 0, 100),
        _shot('e', _bits(1), 102),
        _shot('f', _bits(30), 50),
      ];
      final expected = _names(shots, clusterSimilar(shots));
      final reversed = shots.reversed.toList();
      expect(_names(reversed, clusterSimilar(reversed)), expected);
      expect(expected, [
        ['a', 'b', 'c'],
        ['d', 'e'],
      ]);
    });

    test('identical hashes taken together are high confidence', () {
      final shots = [_shot('a', 12345, 0), _shot('b', 12345, 0)];
      expect(
        clusterSimilar(shots).single.evidence.confidence,
        SimilarityConfidence.high,
      );
    });
  });

  group('same-session grouping', () {
    test('links different poses minutes apart that burst mode would not', () {
      final shots = [
        _shot('a', 0, 0),
        _shot('b', _bits(14), 120),
        _shot('c', _bits(16), 300),
      ];
      expect(clusterSimilar(shots), isEmpty);
      final clusters = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.session,
      );
      expect(_names(shots, clusters), [
        ['a', 'b', 'c'],
      ]);
      final evidence = clusters.single.evidence;
      expect(evidence.isSession, isTrue);
      expect(evidence.notes.first, contains('Same session'));
    });

    test('session groups are never high confidence', () {
      final shots = [_shot('a', 0, 0), _shot('b', 0, 1)];
      final cluster = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.session,
      ).single;
      expect(cluster.evidence.confidence, SimilarityConfidence.medium);
    });

    test('still respects the ten-minute window', () {
      final shots = [_shot('a', 0, 0), _shot('b', 0, 601)];
      expect(
        clusterSimilar(shots, thresholds: SimilarityThresholds.session),
        isEmpty,
      );
    });

    test('photos without a time only link at the strict distance', () {
      final shots = [
        _shot('a', 0, 0, source: CaptureSource.unknown),
        _shot('b', _bits(14), 0, source: CaptureSource.unknown),
      ];
      expect(
        clusterSimilar(shots, thresholds: SimilarityThresholds.session),
        isEmpty,
      );
    });

    test('very different spread is low confidence', () {
      final shots = [
        _shot('a', 0, 0),
        _shot('b', _bits(14), 100),
        _shot('c', _bits(28), 200),
      ];
      final cluster = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.session,
      ).single;
      expect(cluster.evidence.maxDistance, 28);
      expect(cluster.evidence.confidence, SimilarityConfidence.low);
    });
  });

  group('quick shots with shifted framing', () {
    List<double> hist(double red) => [
      red,
      1 - red,
      for (var i = 2; i < colorHistogramBins; i++) 0,
    ];

    SimilarityCandidate quick(
      String name,
      int hash,
      int seconds,
      List<double>? colors,
    ) => SimilarityCandidate(
      visualHash: hash,
      capturedAt: _t0 + seconds * 1000,
      captureSource: CaptureSource.exif,
      tieBreaker: name,
      colorHistogram: colors,
    );

    test('links shots seconds apart when the colours match', () {
      // 20 bits apart: too different for the strict hash test.
      final shots = [
        quick('a', 0, 0, hist(0.5)),
        quick('b', _bits(20), 3, hist(0.52)),
      ];
      final clusters = clusterSimilar(shots);
      expect(_names(shots, clusters), [
        ['a', 'b'],
      ]);
      final evidence = clusters.single.evidence;
      expect(evidence.maxDistance, 20);
      expect(evidence.maxColorDistance, lessThan(SimilarityEvidence.sameSceneColor));
      // A quick burst with matching colours is trusted at medium, not low.
      expect(evidence.confidence, SimilarityConfidence.medium);
      expect(evidence.notes.first, contains('Same scene'));
    });

    test('does not link shots whose colours differ', () {
      final shots = [
        quick('a', 0, 0, hist(0.9)),
        quick('b', _bits(20), 3, hist(0.1)),
      ];
      expect(clusterSimilar(shots), isEmpty);
    });

    test('colour only helps within the burst gap', () {
      final shots = [
        quick('a', 0, 0, hist(0.5)),
        quick('b', _bits(20), 12, hist(0.5)),
      ];
      expect(clusterSimilar(shots), isEmpty);
    });

    test('without colour profiles only the hash decides', () {
      final shots = [
        quick('a', 0, 0, null),
        quick('b', _bits(20), 3, null),
      ];
      expect(clusterSimilar(shots), isEmpty);
      final close = [quick('a', 0, 0, null), quick('b', _bits(13), 3, null)];
      expect(clusterSimilar(close), hasLength(1));
    });

    test('a loose colour link with a large hash gap is low confidence', () {
      final shots = [
        quick('a', 0, 0, hist(0.5)),
        quick('b', _bits(24), 4, hist(0.9)),
      ];
      final cluster = clusterSimilar(shots).single;
      expect(cluster.evidence.confidence, SimilarityConfidence.low);
    });
  });

  group('colour histogram', () {
    img.Image solid(int r, int g, int b) {
      final image = img.Image(width: 80, height: 60);
      img.fill(image, color: img.ColorRgb8(r, g, b));
      return image;
    }

    test('sums to one and matches itself', () {
      final h = colorHistogram(solid(200, 30, 30));
      expect(h.length, colorHistogramBins);
      expect(h.reduce((a, b) => a + b), closeTo(1, 1e-9));
      expect(histogramDistance(h, h), closeTo(0, 1e-9));
    });

    test('different colours are far apart, similar ones close', () {
      final red = colorHistogram(solid(200, 30, 30));
      final nearRed = colorHistogram(solid(205, 35, 25));
      final blue = colorHistogram(solid(30, 30, 200));
      expect(histogramDistance(red, nearRed), lessThan(0.05));
      expect(histogramDistance(red, blue), greaterThan(0.9));
    });
  });

  group('file name dates', () {
    test('reads WhatsApp, camera and Pixel style names', () {
      expect(fileNameDate('IMG-20221109-WA0007.jpg')!.$1, DateTime(2022, 11, 9));
      expect(fileNameDate('IMG-20221109-WA0007.jpg')!.$2, isNull);
      expect(fileNameDate('IMG_20221109_123456.jpg')!.$2, 12 * 3600 + 34 * 60 + 56);
      expect(fileNameDate('PXL_20221109_123456789.jpg')!.$1, DateTime(2022, 11, 9));
      expect(fileNameDate('holiday.jpg'), isNull);
      expect(fileNameDate('IMG-20221399-WA0001.jpg'), isNull);
    });

    test('ignores a modified time that disagrees with the name', () {
      final image = img.Image(width: 4, height: 4);
      final copied = DateTime(2025, 3, 1).millisecondsSinceEpoch;
      final (time, source) = captureTimeOf(
        image,
        copied,
        fileName: 'IMG-20221109-WA0007.jpg',
      );
      expect(source, CaptureSource.day);
      expect(time, DateTime(2022, 11, 9).millisecondsSinceEpoch);
    });

    test('keeps the modified time when it matches the name', () {
      final image = img.Image(width: 4, height: 4);
      final saved = DateTime(2022, 11, 9, 18, 30).millisecondsSinceEpoch;
      final (time, source) = captureTimeOf(
        image,
        saved,
        fileName: 'IMG-20221109-WA0007.jpg',
      );
      expect(source, CaptureSource.modified);
      expect(time, saved);
    });

    test('photos from different days are never grouped', () {
      SimilarityCandidate dayShot(String name, int hash, DateTime day) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: day.millisecondsSinceEpoch,
            captureSource: CaptureSource.day,
            tieBreaker: name,
          );
      final shots = [
        dayShot('a', 0, DateTime(2022, 11, 9)),
        dayShot('b', 0, DateTime(2023, 11, 27)),
        dayShot('c', 0, DateTime(2022, 11, 9)),
      ];
      expect(_names(shots, clusterSimilar(shots)), [
        ['a', 'c'],
      ]);
    });

    test('same-day photos need the strict hash match', () {
      SimilarityCandidate dayShot(String name, int hash) => SimilarityCandidate(
        visualHash: hash,
        capturedAt: DateTime(2022, 11, 9).millisecondsSinceEpoch,
        captureSource: CaptureSource.day,
        tieBreaker: name,
        colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
      );
      final shots = [dayShot('a', 0), dayShot('b', _bits(16))];
      expect(clusterSimilar(shots), isEmpty);
    });
  });

  group('face counts', () {
    SimilarityCandidate withFaces(String name, int? faces, {int seconds = 0}) =>
        SimilarityCandidate(
          visualHash: 0,
          capturedAt: _t0 + seconds * 1000,
          captureSource: CaptureSource.exif,
          tieBreaker: name,
          faceCount: faces,
        );

    test('a couple and a family are not linked', () {
      final shots = [withFaces('a', 2), withFaces('b', 6, seconds: 2)];
      expect(clusterSimilar(shots), isEmpty);
    });

    test('one person more or less still links', () {
      final shots = [withFaces('a', 2), withFaces('b', 3, seconds: 2)];
      expect(_names(shots, clusterSimilar(shots)), [
        ['a', 'b'],
      ]);
    });

    test('unknown face counts do not block grouping', () {
      final shots = [withFaces('a', null), withFaces('b', 6, seconds: 2)];
      expect(_names(shots, clusterSimilar(shots)), [
        ['a', 'b'],
      ]);
    });
  });

  group('match levels', () {
    test('stricter levels have tighter limits', () {
      final strict = SimilarityThresholds.forLevel(MatchLevel.strict);
      final balanced = SimilarityThresholds.forLevel(MatchLevel.balanced);
      final loose = SimilarityThresholds.forLevel(MatchLevel.loose);
      expect(strict.maxLinkDistance, lessThan(balanced.maxLinkDistance));
      expect(balanced.maxLinkDistance, lessThan(loose.maxLinkDistance));
      expect(balanced.shiftLayoutDistance, lessThan(loose.shiftLayoutDistance));
      expect(balanced.maxSubjectDistance, lessThan(loose.maxSubjectDistance));
      expect(balanced.peopleHistDistance, lessThan(loose.peopleHistDistance));
      expect(strict.shiftLayoutDistance, lessThan(loose.shiftLayoutDistance));
      expect(strict.useCaptureTime, isFalse);
    });

    test('time modes bring back the time window', () {
      final moment = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.moment,
      );
      final session = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.session,
      );
      expect(moment.useCaptureTime, isTrue);
      expect(moment.windowMs, 30 * 1000);
      expect(session.windowMs, 10 * 60 * 1000);
      expect(session.isSession, isTrue);
      // Photos years apart are not grouped when time is used.
      final shots = [
        _shot('a', 0, 0),
        _shot('b', 0, 60 * 60 * 24 * 365),
      ];
      expect(clusterSimilar(shots, thresholds: moment), isEmpty);
    });

    test('people splitting can be turned off', () {
      SimilarityCandidate faces(String name, int count) => SimilarityCandidate(
        visualHash: 0,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorLayout: [for (var i = 0; i < 108; i++) 0.5],
        faceCount: count,
      );
      final shots = [faces('a', 2), faces('b', 6)];
      expect(
        clusterSimilar(shots, thresholds: SimilarityThresholds.forLevel(MatchLevel.balanced)),
        isEmpty,
      );
      expect(
        clusterSimilar(
          shots,
          thresholds: SimilarityThresholds.forLevel(
            MatchLevel.balanced,
            splitByPeople: false,
          ),
        ),
        hasLength(1),
      );
    });
  });

  group('content-only grouping', () {
    List<double> layout(double base) => [
      for (var i = 0; i < colorLayoutSize * colorLayoutSize * 3; i++) base,
    ];

    SimilarityCandidate photo(
      String name,
      int hash,
      List<double>? colors, {
      int? faces,
      int captureSource = CaptureSource.modified,
      int capturedAt = 0,
    }) => SimilarityCandidate(
      visualHash: hash,
      capturedAt: capturedAt,
      captureSource: captureSource,
      tieBreaker: name,
      colorLayout: colors,
      faceCount: faces,
    );

    test('groups look-alikes even when their dates are years apart', () {
      final shots = [
        photo('a', 0, layout(0.5), capturedAt: _t0),
        photo('b', _bits(3), layout(0.51), capturedAt: _t0 + 90000000000),
      ];
      final clusters = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.content,
      );
      expect(_names(shots, clusters), [
        ['a', 'b'],
      ]);
    });

    test('same people in a different place stay apart', () {
      // Similar structure but a clearly different colour layout.
      final shots = [
        photo('beach', 0, layout(0.3), faces: 2),
        photo('restaurant', _bits(6), layout(0.6), faces: 2),
      ];
      expect(
        clusterSimilar(shots, thresholds: SimilarityThresholds.content),
        isEmpty,
      );
    });

    test('shifted framing links when the colour layout matches closely', () {
      final shots = [
        photo('a', 0, layout(0.5)),
        photo('b', _bits(18), layout(0.54)),
      ];
      expect(
        _names(
          shots,
          clusterSimilar(shots, thresholds: SimilarityThresholds.content),
        ),
        [
          ['a', 'b'],
        ],
      );
    });

    test('very different hashes never link', () {
      final shots = [
        photo('a', 0, layout(0.5)),
        photo('b', _bits(30), layout(0.5)),
      ];
      expect(
        clusterSimilar(shots, thresholds: SimilarityThresholds.content),
        isEmpty,
      );
    });

    test('a couple and a family are not linked', () {
      final shots = [
        photo('a', 0, layout(0.5), faces: 2),
        photo('b', 0, layout(0.5), faces: 6),
      ];
      expect(
        clusterSimilar(shots, thresholds: SimilarityThresholds.content),
        isEmpty,
      );
    });

    test('without a colour layout only a very close hash links', () {
      final near = [photo('a', 0, null), photo('b', _bits(4), null)];
      final far = [photo('a', 0, null), photo('b', _bits(9), null)];
      expect(
        clusterSimilar(near, thresholds: SimilarityThresholds.content),
        hasLength(1),
      );
      expect(
        clusterSimilar(far, thresholds: SimilarityThresholds.content),
        isEmpty,
      );
    });

    test('rates near-identical pictures High and loose chains Low', () {
      final same = [
        photo('a', 0, layout(0.5)),
        photo('b', _bits(2), layout(0.51)),
      ];
      expect(
        clusterSimilar(
          same,
          thresholds: SimilarityThresholds.content,
        ).single.evidence.confidence,
        SimilarityConfidence.high,
      );
      // a-b and b-c link, but a and c are far apart.
      final chain = [
        photo('a', 0, layout(0.40)),
        photo('b', _bits(10), layout(0.44)),
        photo('c', _bits(22), layout(0.48)),
      ];
      final clusters = clusterSimilar(
        chain,
        thresholds: SimilarityThresholds.content,
      );
      expect(clusters.single.members, hasLength(3));
      expect(clusters.single.evidence.confidence, SimilarityConfidence.low);
    });

    test('a long chain of look-alikes is split, not kept as one group', () {
      // Neighbours are 12 bits apart (linked by the shifted-framing rule);
      // photos two apart are 24 bits apart, beyond every limit.
      final chain = [
        for (var i = 0; i < 5; i++)
          photo(String.fromCharCode(97 + i), _bits(i * 12), layout(0.5)),
      ];
      final clusters = clusterSimilar(
        chain,
        thresholds: SimilarityThresholds.content,
      );
      expect(clusters, isNotEmpty);
      for (final cluster in clusters) {
        expect(cluster.members.length, lessThanOrEqualTo(3));
        expect(
          cluster.members.contains(0) && cluster.members.contains(4),
          isFalse,
        );
      }
    });

    test('colour-only matches need the same number of people', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate moved(String name, int hash, int faces) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.modified,
            tieBreaker: name,
            colorLayout: layout(0.5),
            colorHistogram: bin(48),
            faceCount: faces,
          );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      // Structure moved a lot (hash 28 apart): only the colour tier applies.
      expect(
        clusterSimilar([
          moved('a', 0, 1),
          moved('b', _bits(28), 2),
        ], thresholds: thresholds),
        isEmpty,
      );
      expect(
        clusterSimilar([
          moved('a', 0, 2),
          moved('b', _bits(28), 2),
        ], thresholds: thresholds),
        hasLength(1),
      );
    });

    test('the evidence says time was not used', () {
      final shots = [photo('a', 0, layout(0.5)), photo('b', 0, layout(0.5))];
      final evidence = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.content,
      ).single.evidence;
      expect(evidence.byContent, isTrue);
      expect(evidence.notes.last, contains('not by when'));
    });
  });

  group('documents and subjects', () {
    img.Image solid(int r, int g, int b) {
      final image = img.Image(width: 60, height: 60);
      for (var y = 0; y < 60; y++) {
        for (var x = 0; x < 60; x++) {
          image.setPixelRgb(x, y, r, g, b);
        }
      }
      return image;
    }

    List<double> flat(int count, double value) => [
      for (var i = 0; i < count; i++) value,
    ];

    List<double> bin(int index) => [
      for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
    ];

    SimilarityCandidate page(String name, int hash, double detail) =>
        SimilarityCandidate(
          visualHash: hash,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: name,
          colorLayout: flat(108, 0.9),
          isDocument: true,
          documentDetail: flat(576, detail),
        );

    SimilarityCandidate person(String name, List<double> colors) =>
        SimilarityCandidate(
          visualHash: 0,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: name,
          colorLayout: flat(108, 0.5),
          subjectColors: colors,
        );

    test('a white page looks like a document, a green field does not', () {
      expect(looksLikeDocument(solid(250, 250, 250)), isTrue);
      expect(looksLikeDocument(solid(30, 160, 40)), isFalse);
      expect(looksLikeDocument(solid(120, 120, 120)), isFalse);
    });

    test('regionHistogram counts the colours inside the box', () {
      final rgba = <int>[
        for (var y = 0; y < 4; y++)
          for (var x = 0; x < 4; x++) ...(x < 2 ? [255, 0, 0, 255] : [0, 0, 255, 255]),
      ];
      final left = regionHistogram(rgba, 4, 4, 0, 0, 2, 4)!;
      expect(left[48], 1.0); // red: (3 << 4) | (0 << 2) | 0
      expect(regionHistogram(rgba, 4, 4, 2, 2, 2, 2), isNull);
    });

    test('near-identical pages link, different pages do not', () {
      final same = [page('a', 0, 0.9), page('b', _bits(2), 0.905)];
      expect(
        clusterSimilar(same, thresholds: SimilarityThresholds.content),
        hasLength(1),
      );
      final different = [page('a', 0, 0.9), page('b', _bits(3), 0.95)];
      expect(
        clusterSimilar(different, thresholds: SimilarityThresholds.content),
        isEmpty,
      );
    });

    test('a document never links to a photo, and is never rated High', () {
      final mixed = [
        page('a', 0, 0.9),
        SimilarityCandidate(
          visualHash: 0,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: 'b',
          colorLayout: flat(108, 0.9),
        ),
      ];
      expect(
        clusterSimilar(mixed, thresholds: SimilarityThresholds.content),
        isEmpty,
      );
      final pair = [page('a', 0, 0.9), page('b', 0, 0.9)];
      expect(
        clusterSimilar(
          pair,
          thresholds: SimilarityThresholds.content,
        ).single.evidence.confidence,
        SimilarityConfidence.medium,
      );
    });

    test('differently dressed main people stay apart', () {
      final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
      expect(
        clusterSimilar(
          [person('a', bin(48)), person('b', bin(1))],
          thresholds: thresholds,
        ),
        isEmpty,
      );
      expect(
        clusterSimilar(
          [person('a', bin(48)), person('b', bin(48))],
          thresholds: thresholds,
        ),
        hasLength(1),
      );
      expect(
        clusterSimilar(
          [person('a', bin(48)), person('b', bin(1))],
          thresholds: SimilarityThresholds.forLevel(
            MatchLevel.balanced,
            splitByPeople: false,
          ),
        ),
        hasLength(1),
      );
    });

    SimilarityCandidate crowd(String name, List<List<double>> people) =>
        SimilarityCandidate(
          visualHash: 0,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: name,
          colorLayout: flat(108, 0.5),
          personColors: people,
        );

    test('everyone must keep the same clothes, not just the main person', () {
      final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
      // Same two people, same clothes (order does not matter).
      expect(
        clusterSimilar([
          crowd('a', [bin(48), bin(10)]),
          crowd('b', [bin(10), bin(48)]),
        ], thresholds: thresholds),
        hasLength(1),
      );
      // Both people changed clothes.
      expect(
        clusterSimilar([
          crowd('a', [bin(48), bin(10)]),
          crowd('b', [bin(1), bin(2)]),
        ], thresholds: thresholds),
        isEmpty,
      );
    });

    SimilarityCandidate framed(String name, int hash, List<List<double>> p) =>
        SimilarityCandidate(
          visualHash: hash,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: name,
          faceCount: p.length,
          colorLayout: flat(108, 0.5),
          personColors: p,
        );

    test('Best shots: nearly the same frame links with one clothing miss', () {
      final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
      final a = framed('a', 0, [bin(48), bin(10)]);
      final b = framed('b', 0, [bin(48), bin(1)]);
      expect(pairMiss(a, b, thresholds), isNull);
      expect(clusterSimilar([a, b], thresholds: thresholds), hasLength(1));
      // A different frame is still held to the full clothing match.
      final far = framed('far', _bits(30), [bin(48), bin(1)]);
      expect(pairMiss(a, far, thresholds), isNotNull);
      // Both people changed, or a different number of people: apart.
      expect(
        pairMiss(a, framed('c', 0, [bin(1), bin(2)]), thresholds),
        PairMiss.clothing,
      );
      expect(
        pairMiss(a, framed('d', 0, [bin(48), bin(1), bin(3)]), thresholds),
        isNotNull,
      );
      // Best moments allows it too, for the same nearly identical frame only,
      // and only with three or more people (a pair needs both to match).
      final moments = SimilarityThresholds.moments();
      expect(moments.sceneOverridesClothing, isTrue);
      expect(pairMiss(a, b, moments), PairMiss.clothing);
      final t1 = framed('t1', 0, [bin(48), bin(10), bin(20)]);
      final t2 = framed('t2', 0, [bin(48), bin(10), bin(1)]);
      expect(pairMiss(t1, t2, moments), isNull);
      expect(pairMiss(t1, framed('t3', _bits(30), [bin(48), bin(10), bin(1)]), moments), isNotNull);
      expect(
        pairMiss(a, framed('c', 0, [bin(1), bin(2)]), moments),
        PairMiss.clothing,
      );
    });

    test('Best shots same people: a pair with one different person stays apart', () {
      final strict = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        samePeople: true,
      );
      // Same backdrop and frame, but one of the two people is someone else.
      final a = framed('a', 0, [bin(48), bin(10)]);
      final b = framed('b', 0, [bin(48), bin(1)]);
      expect(pairMiss(a, b, strict), PairMiss.clothing);
      // A trio in the same frame may lose one person who moved.
      final t1 = framed('t1', 0, [bin(48), bin(10), bin(20)]);
      final t2 = framed('t2', 0, [bin(48), bin(10), bin(1)]);
      expect(pairMiss(t1, t2, strict), isNull);
      // Best moments holds a pair to the same rule.
      expect(pairMiss(a, b, SimilarityThresholds.moments()), PairMiss.clothing);
    });

    test('one mismatched person in a group of three or more is tolerated', () {
      final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
      expect(
        clusterSimilar([
          crowd('a', [bin(48), bin(10), bin(20), bin(30)]),
          crowd('b', [bin(48), bin(10), bin(20), bin(1)]),
        ], thresholds: thresholds),
        hasLength(1),
      );
      // Two of four changed clothes: not the same people.
      expect(
        clusterSimilar([
          crowd('a', [bin(48), bin(10), bin(20), bin(30)]),
          crowd('b', [bin(48), bin(10), bin(1), bin(2)]),
        ], thresholds: thresholds),
        isEmpty,
      );
      // A trio may lose one: a person moved or was hidden.
      expect(
        clusterSimilar([
          crowd('a', [bin(48), bin(10), bin(20)]),
          crowd('b', [bin(48), bin(10), bin(1)]),
        ], thresholds: thresholds),
        hasLength(1),
      );
      // Two of three changed clothes: not the same people.
      expect(
        clusterSimilar([
          crowd('a', [bin(48), bin(10), bin(20)]),
          crowd('b', [bin(48), bin(1), bin(2)]),
        ], thresholds: thresholds),
        isEmpty,
      );
    });

    test('face counts: crowds tolerate a miss, couples and families differ', () {
      expect(faceCountsConflict(2, 4, 2), isTrue);
      expect(faceCountsConflict(2, 3, 2), isFalse);
      expect(faceCountsConflict(6, 8, 2), isFalse);
      expect(faceCountsConflict(5, 8, 2), isFalse);
      expect(faceCountsConflict(2, 6, 2), isTrue);
      expect(faceCountsConflict(null, 6, 2), isFalse);
    });

    test('a stranger in the background does not split a group', () {
      final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
      expect(
        clusterSimilar([
          crowd('a', [bin(48)]),
          crowd('b', [bin(48), bin(1)]),
        ], thresholds: thresholds),
        hasLength(1),
      );
    });

    test('clothingConflict ignores unknown clothing and a switched-off check', () {
      expect(clothingConflict(null, [bin(1)], 0.18), isFalse);
      expect(clothingConflict([bin(48)], [bin(1)], 1.0), isFalse);
      expect(clothingConflict([bin(48)], [bin(1)], 0.18), isTrue);
    });

    test('clothingConflict: a pair must match, a group may miss one', () {
      expect(
        clothingConflict([bin(1), bin(48)], [bin(1), bin(2)], 0.18),
        isTrue,
      );
      expect(
        clothingConflict(
          [bin(1), bin(2), bin(48)],
          [bin(1), bin(2), bin(3)],
          0.18,
        ),
        isFalse,
      );
      expect(
        clothingConflict(
          [bin(1), bin(30), bin(48)],
          [bin(1), bin(2), bin(3)],
          0.18,
        ),
        isTrue,
      );
      expect(
        clothingConflict(
          [bin(1), bin(2), bin(3), bin(48)],
          [bin(1), bin(2), bin(3), bin(4)],
          0.18,
        ),
        isFalse,
      );
    });

    test('a crowd of partly read people needs only one to match', () {
      SimilarityCandidate seen(List<List<double>> people, {double? area}) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: 'x',
            faceCount: 8,
            personColors: people,
            largestFaceArea: area,
          );
      final first = seen([bin(1), bin(2), bin(3), bin(4)]);
      expect(
        peopleClothingConflict(
          first,
          seen([bin(1), bin(2), bin(40), bin(48)]),
          0.18,
        ),
        isFalse,
      );
      // One of the four read people is still there: the same crowd.
      expect(
        peopleClothingConflict(
          first,
          seen([bin(1), bin(41), bin(42), bin(43)]),
          0.18,
        ),
        isFalse,
      );
      // None of them: a different crowd.
      expect(
        peopleClothingConflict(
          first,
          seen([bin(40), bin(41), bin(42), bin(43)]),
          0.18,
        ),
        isTrue,
      );
      expect(clothingMatchCount([bin(1), bin(2)], [bin(1), bin(9)], 0.18), (1, 2));
    });

    test('Best shots: a pair is never grouped with a trio', () {
      List<double> hist() => [
        1,
        for (var i = 1; i < colorHistogramBins; i++) 0,
      ];
      SimilarityCandidate shot(String name, List<int> clothes) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: hist(),
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: clothes.length,
            personColors: [for (final c in clothes) bin(c)],
          );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        samePeople: true,
      );
      // Everyone in the pair is also in the trio, but the trio has someone else.
      final mixed = [shot('pair', [1, 2]), shot('trio', [1, 2, 3])];
      expect(clusterSimilar(mixed, thresholds: thresholds), isEmpty);
      // The same number of people still groups.
      final same = [shot('a', [1, 2, 3]), shot('b', [1, 2, 3])];
      expect(clusterSimilar(same, thresholds: thresholds), hasLength(1));
    });

    test('Best shots keeps the plain clothing test; Best moments does not', () {
      SimilarityCandidate seen(List<List<double>> people) => SimilarityCandidate(
        visualHash: 0,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: 'x',
        faceCount: 8,
        personColors: people,
      );
      final first = seen([bin(1), bin(2), bin(3), bin(4)]);
      // A partly read crowd with one person in common: the looser test says
      // the same crowd, the strict one says different people.
      final other = seen([bin(1), bin(41), bin(42), bin(43)]);
      expect(peopleClothingConflict(first, other, 0.18), isFalse);
      expect(peopleClothingConflict(first, other, 0.18, strict: true), isTrue);
      expect(
        SimilarityThresholds.forLevel(MatchLevel.balanced, samePeople: true)
            .strictPeople,
        isTrue,
      );
      expect(SimilarityThresholds.moments().strictPeople, isFalse);
      // From four people one may be missing, even in the strict test.
      expect(
        peopleClothingConflict(
          first,
          seen([bin(1), bin(2), bin(3), bin(41)]),
          0.18,
          strict: true,
        ),
        isFalse,
      );
      // A trio must match fully.
      expect(
        peopleClothingConflict(
          seen([bin(1), bin(2), bin(3)]),
          seen([bin(1), bin(2), bin(41)]),
          0.18,
          strict: true,
        ),
        isTrue,
      );
    });

    test('small faces relax the clothing limit, big faces do not', () {
      List<double> mix(double first) => [
        for (var k = 0; k < colorHistogramBins; k++)
          k == 1 ? first : (k == 2 ? 1 - first : 0.0),
      ];
      SimilarityCandidate pair(List<double> outfit, double area) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: 'x',
            faceCount: 1,
            personColors: [outfit],
            largestFaceArea: area,
          );
      // Colours that differ by about 0.13: a match for small noisy faces,
      // a mismatch for big clear ones under the stricter limit of 0.117.
      final a = mix(1.0);
      final b = mix(0.75);
      expect(peopleClothingConflict(pair(a, 0.005), pair(b, 0.005), 0.117), isFalse);
      expect(peopleClothingConflict(pair(a, 0.05), pair(b, 0.05), 0.117), isTrue);
    });

    test('shared background colours cancel out of a person\'s clothing', () {
      List<double> mix(Map<int, double> parts) => [
        for (var k = 0; k < colorHistogramBins; k++) parts[k] ?? 0.0,
      ];
      // Half the box is shirt (bin 48), half is rock (bin 10); the whole
      // picture is mostly rock, so only the shirt stands out.
      final outfit = distinctiveColors(
        mix({48: 0.5, 10: 0.5}),
        mix({48: 0.1, 10: 0.9}),
      )!;
      expect(outfit[48], closeTo(1.0, 1e-9));
      expect(outfit[10], 0.0);
      // A box that looks like the whole picture says nothing about clothes.
      expect(
        distinctiveColors(mix({10: 1.0}), mix({10: 1.0})),
        isNull,
      );
      // Two people in front of the same rocks: different shirts stay apart.
      final yellow = distinctiveColors(
        mix({20: 0.5, 10: 0.5}),
        mix({20: 0.1, 10: 0.9}),
      )!;
      expect(histogramDistance(outfit, yellow), greaterThan(0.9));
    });

    test('missing subject colours do not block grouping', () {
      final shots = [person('a', bin(48)), person('b', bin(1))]
        ..[1] = SimilarityCandidate(
          visualHash: 0,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: 'b',
          colorLayout: flat(108, 0.5),
        );
      expect(
        clusterSimilar(
          shots,
          thresholds: SimilarityThresholds.forLevel(MatchLevel.balanced),
        ),
        hasLength(1),
      );
    });
  });

  group('moved people and camera time hints', () {
    List<double> flat(double value) => [for (var i = 0; i < 108; i++) value];
    List<double> bin(int index) => [
      for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
    ];

    SimilarityCandidate shot(
      String name,
      int hash,
      double layout, {
      int seconds = 0,
      int source = CaptureSource.exif,
      int histBin = 48,
    }) => SimilarityCandidate(
      visualHash: hash,
      capturedAt: _t0 + seconds * 1000,
      captureSource: source,
      tieBreaker: name,
      colorLayout: flat(layout),
      colorHistogram: bin(histBin),
    );

    test('loose joins a leftover photo to a group it nearly matches', () {
      final shots = [
        shot('a', 0, 0.5),
        shot('b', _bits(2), 0.5),
        shot('c', _bits(28), 0.66),
      ];
      final loose = SimilarityThresholds.forLevel(
        MatchLevel.loose,
        timeMode: TimeMode.off,
      );
      final balanced = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      expect(_names(shots, clusterSimilar(shots, thresholds: loose)), [
        ['a', 'b', 'c'],
      ]);
      expect(_names(shots, clusterSimilar(shots, thresholds: balanced)), [
        ['a', 'b'],
      ]);
    });

    test('matching colours link photos whose structure moved a lot', () {
      final shots = [shot('a', 0, 0.5), shot('b', _bits(28), 0.593)];
      expect(
        clusterSimilar(
          shots,
          thresholds: SimilarityThresholds.forLevel(
            MatchLevel.balanced,
            timeMode: TimeMode.off,
          ),
        ),
        hasLength(1),
      );
      // Strict wants a closer colour layout.
      expect(
        clusterSimilar(
          shots,
          thresholds: SimilarityThresholds.forLevel(
            MatchLevel.strict,
            timeMode: TimeMode.off,
          ),
        ),
        isEmpty,
      );
      // Too different a structure never links this way.
      final far = [shot('a', 0, 0.5), shot('b', _bits(40), 0.55)];
      expect(
        clusterSimilar(
          far,
          thresholds: SimilarityThresholds.forLevel(
            MatchLevel.balanced,
            timeMode: TimeMode.off,
          ),
        ),
        isEmpty,
      );
    });

    test('colour profiles that differ keep the pair apart', () {
      final shots = [shot('a', 0, 0.5), shot('b', _bits(28), 0.55, histBin: 1)];
      expect(
        clusterSimilar(
          shots,
          thresholds: SimilarityThresholds.forLevel(
            MatchLevel.balanced,
            timeMode: TimeMode.off,
          ),
        ),
        isEmpty,
      );
    });

    test('a reliable camera time within 10 s confirms a colour match', () {
      // Different layout and structure, same colours, 5 s apart.
      final shots = [shot('a', 0, 0.5), shot('b', _bits(33), 0.6, seconds: 5)];
      final hint = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.hint,
      );
      final off = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      expect(clusterSimilar(shots, thresholds: hint), hasLength(1));
      expect(clusterSimilar(shots, thresholds: off), isEmpty);
    });

    test('the hint ignores file dates and slow gaps', () {
      final hint = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.hint,
      );
      final modified = [
        shot('a', 0, 0.5, source: CaptureSource.modified),
        shot('b', _bits(33), 0.6, seconds: 5, source: CaptureSource.modified),
      ];
      expect(clusterSimilar(modified, thresholds: hint), isEmpty);
      final slow = [shot('a', 0, 0.5), shot('b', _bits(33), 0.6, seconds: 40)];
      expect(clusterSimilar(slow, thresholds: hint), isEmpty);
    });

    test('same-second photos of different places stay apart', () {
      // Saved together by an app: same time, similar palette, but the colour
      // layouts (where things are) are far apart.
      final hint = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.hint,
      );
      final shots = [shot('a', 0, 0.5), shot('b', _bits(26), 0.75)];
      expect(clusterSimilar(shots, thresholds: hint), isEmpty);
    });

    test('a time in the file name beats the modified time', () {
      final image = img.Image(width: 4, height: 4);
      final (time, source) = captureTimeOf(
        image,
        DateTime(2027, 1, 1).millisecondsSinceEpoch,
        fileName: '20261004_133012.jpg',
      );
      expect(source, CaptureSource.exif);
      expect(time, DateTime(2026, 10, 4, 13, 30, 12).millisecondsSinceEpoch);
    });
  });

  group('evaluateGrouping', () {
    test('counts pairwise precision and recall', () {
      final metrics = evaluateGrouping(
        truth: {'a': 's1', 'b': 's1', 'c': 's1', 'd': 's2'},
        predicted: [
          ['a', 'b'],
          ['c', 'd'],
        ],
      );
      expect(metrics.truePositives, 1);
      expect(metrics.falsePositives, 1);
      expect(metrics.falseNegatives, 2);
      expect(metrics.precision, 0.5);
      expect(metrics.recall, closeTo(1 / 3, 1e-9));
    });

    test('perfect grouping scores 1', () {
      final metrics = evaluateGrouping(
        truth: {'a': 's1', 'b': 's1', 'c': 's2'},
        predicted: [
          ['a', 'b'],
        ],
      );
      expect(metrics.precision, 1);
      expect(metrics.recall, 1);
      expect(metrics.f1, 1);
    });

    test('rejects predicted ids that have no label', () {
      expect(
        () => evaluateGrouping(
          truth: {'a': 's1'},
          predicted: [
            ['a', 'zzz'],
          ],
        ),
        throwsArgumentError,
      );
    });
  });

  group('best moments', () {
    SimilarityCandidate pose(String name, int hash, int seconds) =>
        SimilarityCandidate(
          visualHash: hash,
          capturedAt: _t0 + seconds * 1000,
          captureSource: CaptureSource.exif,
          tieBreaker: name,
          colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
          colorLayout: List<double>.filled(12, 0.5),
        );

    test('the same scene 90 seconds apart groups for moments, not for shots',
        () {
      // Very different structure (the people moved), same colours and place.
      final shots = [pose('a', 0, 0), pose('b', _bits(40), 90)];
      final shotThresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.hint,
      );
      expect(clusterSimilar(shots, thresholds: shotThresholds), isEmpty);
      expect(
        _names(
          shots,
          clusterSimilar(shots, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a', 'b'],
        ],
      );
    });

    test('people who swapped places 60 seconds apart stay one moment', () {
      List<double> colours(double first) => [
        first,
        1 - first,
        for (var i = 2; i < colorHistogramBins; i++) 0,
      ];
      SimilarityCandidate shot(String name, int hash, int source, double c) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: source == CaptureSource.unknown
                ? 0
                : _t0 + (name == 'a' ? 0 : 60000),
            captureSource: source,
            tieBreaker: name,
            colorHistogram: colours(1),
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 4,
            personColors: [colours(c)],
          );
      // Clothing colours differ by about 0.32: past the normal limit, inside
      // the slack for photos taken within minutes.
      final timed = [
        shot('a', 0, CaptureSource.exif, 1),
        shot('b', _bits(10), CaptureSource.exif, 0.46),
      ];
      expect(
        _names(
          timed,
          clusterSimilar(timed, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a', 'b'],
        ],
      );
      final untimed = [
        shot('a', 0, CaptureSource.unknown, 1),
        shot('b', _bits(10), CaptureSource.unknown, 0.46),
      ];
      expect(
        clusterSimilar(untimed, thresholds: SimilarityThresholds.moments()),
        isEmpty,
      );
    });

    test('a few shots linked to a few of a big moment stay in it', () {
      SimilarityCandidate shot(String name, int hash) => SimilarityCandidate(
        visualHash: hash,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
        colorLayout: List<double>.filled(12, 0.5),
      );
      int bitsIn(Iterable<int> positions) =>
          positions.fold(0, (value, bit) => value | (1 << bit));
      final far = bitsIn([for (var i = 14; i <= 25; i++) i]);
      final near = bitsIn([0, 1, 2, for (var i = 14; i <= 25; i++) i]);
      final outsider = bitsIn([for (var i = 0; i <= 13; i++) i]);
      // 10 alike shots and 3 close to the outsider; the outsider is alike only
      // those 3 (3 of 13 is below the usual share).
      final shots = [
        for (var i = 0; i < 10; i++) shot('f$i', far),
        for (var i = 0; i < 3; i++) shot('n$i', near),
        shot('o', outsider),
      ];
      final clusters = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.moments(),
      );
      expect(clusters, hasLength(1));
      expect(clusters.single.members, hasLength(14));
    });

    test('Best moments: one person who moved does not split a moment', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate pair(String name, List<int> clothes, int hash) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: clothes.length,
            personColors: [for (final c in clothes) bin(c)],
          );
      // Consecutive photos of three people: one person's clothing read changed.
      final moved = [
        pair('13a', [48, 10, 20], 0),
        pair('13b', [48, 10, 20], _bits(3)),
        pair('14a', [48, 10, 1], _bits(6)),
        pair('14b', [48, 10, 1], _bits(6)),
      ];
      expect(
        _names(
          moved,
          clusterSimilar(moved, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['13a', '13b', '14a', '14b'],
        ],
      );
      // Both people changed: a different pair.
      final other = [
        pair('p', [48, 10], 0),
        pair('q', [1, 2], 0),
      ];
      expect(
        clusterSimilar(other, thresholds: SimilarityThresholds.moments()),
        isEmpty,
      );
      // One of two people is someone else: a different pair, not a moved one.
      final oneNew = [
        pair('p', [48, 10], 0),
        pair('q', [48, 1], 0),
      ];
      expect(
        clusterSimilar(oneNew, thresholds: SimilarityThresholds.moments()),
        isEmpty,
      );
    });

    test('Best moments: crowds and pairs need the same scene, not only clothing',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      // Colours of a scene: a mix of two bins, so t sets how far from t = 0.
      List<double> scene(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      SimilarityCandidate shot(
        String name,
        int faces,
        int hash,
        double t,
        List<int> clothes,
      ) => SimilarityCandidate(
        visualHash: hash,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorHistogram: scene(t),
        colorLayout: List<double>.filled(12, 0.5),
        faceCount: faces,
        personColors: [for (final c in clothes) bin(c)],
      );
      final moments = SimilarityThresholds.moments();
      // a-b and b-c are alike pictures; a and c are not alike in colour.
      for (final faces in [8, 2]) {
        final clothes = faces == 8 ? [1, 2, 3, 4] : [48, 10];
        final far = [
          shot('a', faces, 0, 0.0, clothes),
          shot('b', faces, _bits(14), 0.15, clothes),
          shot('c', faces, _bits(28), 0.30, clothes),
        ];
        expect(
          clusterSimilar(far, thresholds: moments).every(
            (cluster) => cluster.members.length < 3,
          ),
          isTrue,
          reason: '$faces faces, different scenes',
        );
        expect(
          splitReason(far[0], far[2], moments),
          contains('different background'),
          reason: '$faces faces, the scan details say why',
        );
        final near = [
          shot('a', faces, 0, 0.0, clothes),
          shot('b', faces, _bits(14), 0.08, clothes),
          shot('c', faces, _bits(28), 0.12, clothes),
        ];
        expect(
          _names(near, clusterSimilar(near, thresholds: moments)),
          [
            ['a', 'b', 'c'],
          ],
          reason: '$faces faces, same scene',
        );
      }
      // Mostly the same background (colour difference 0.13 between a and c):
      // the parts are joined again because b links a and c and everyone
      // matches. A crowd keeps the stricter scene test.
      final mid = [
        shot('a', 3, 0, 0.0, [48, 10, 20]),
        shot('b', 3, _bits(14), 0.12, [48, 10, 20]),
        shot('c', 3, _bits(28), 0.25, [48, 10, 20]),
      ];
      expect(_names(mid, clusterSimilar(mid, thresholds: moments)), [
        ['a', 'b', 'c'],
      ]);
    });

    test('Best shots and Best moments rules are kept apart', () {
      // Every Best moments only rule is behind partitionSamePeople, every
      // "Same people only" rule behind strictPeople.
      for (final level in MatchLevel.values) {
        for (final same in [false, true]) {
          final shots = SimilarityThresholds.forLevel(level, samePeople: same);
          expect(shots.partitionSamePeople, isFalse, reason: '$level $same');
          expect(shots.strictPeople, same, reason: '$level $same');
        }
      }
      final moments = SimilarityThresholds.moments();
      expect(moments.partitionSamePeople, isTrue);
      expect(moments.strictPeople, isFalse);
      expect(moments.exactFacesUpTo, 3);
      expect(
        SimilarityThresholds.forLevel(MatchLevel.balanced, samePeople: true)
            .exactFacesUpTo,
        4,
      );
      expect(
        SimilarityThresholds.forLevel(MatchLevel.balanced).exactFacesUpTo,
        0,
      );
    });

    test('Best moments: small groups get the plain clothing test, crowds not',
        () {
      List<double> mix(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(String name, int faces, List<double> first) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: faces,
            largestFaceArea: 0.01,
            personColors: [first, bin(40), bin(41), bin(42)].take(
              faces > 4 ? 4 : faces,
            ).toList(),
          );
      // The first person's colours differ by about 0.30: inside the relaxed
      // limit for small faces (0.35), outside the plain one (0.25).
      final near = mix(0.51);
      final moments = SimilarityThresholds.moments();
      final pairA = shot('a', 2, mix(0));
      final pairB = shot('b', 2, near);
      expect(pairMiss(pairA, pairB, moments), PairMiss.clothing);
      // Best shots without "Same people only" keeps the relaxed test.
      expect(
        pairMiss(pairA, pairB, SimilarityThresholds.forLevel(MatchLevel.balanced)),
        isNull,
      );
      // A crowd (six or more faces) keeps the relaxed test in Best moments.
      expect(pairMiss(shot('c', 8, mix(0)), shot('d', 8, near), moments), isNull);
    });

    test('Best moments: one person at different zooms stays one moment', () {
      List<double> mix(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      SimilarityCandidate portrait(String name, int hash, double t) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 1,
            personColors: [mix(t)],
          );
      // a-b and b-c are alike and wear alike colours; the clothing read of a
      // and c differs by about 0.29 (over the 0.25 limit) as the zoom drifts.
      final shots = [
        portrait('a', 0, 0.0),
        portrait('b', _bits(14), 0.25),
        portrait('c', _bits(28), 0.5),
      ];
      expect(
        _names(
          shots,
          clusterSimilar(shots, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a', 'b', 'c'],
        ],
      );
      // Best shots with "Same people only" still keeps a and c apart.
      final shotsClusters = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.forLevel(
          MatchLevel.balanced,
          samePeople: true,
        ),
      );
      expect(
        shotsClusters.every((cluster) => cluster.members.length < 3),
        isTrue,
      );
    });

    test('Best moments: a pair is never grouped with a trio', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(String name, List<int> clothes) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: clothes.length,
            personColors: [for (final c in clothes) bin(c)],
          );
      // The same two adults, plus a child in the second photo.
      final pairAndTrio = [shot('pair', [48, 10]), shot('trio', [48, 10, 20])];
      expect(
        clusterSimilar(pairAndTrio, thresholds: SimilarityThresholds.moments()),
        isEmpty,
      );
    });

    test('Best moments: the same people at a different zoom link', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(
        String name,
        List<int> clothes,
        int hash,
        double area,
      ) => SimilarityCandidate(
        visualHash: hash,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
        colorLayout: List<double>.filled(12, 0.5),
        faceCount: clothes.length,
        largestFaceArea: area,
        personColors: [for (final c in clothes) bin(c)],
      );
      final moments = SimilarityThresholds.moments();
      final wide = shot('wide', [48, 10], 0, 0.006);
      final close = shot('close', [48, 10], _bits(40), 0.038);
      expect(pairMiss(wide, close, moments), isNull);
      // Similar size faces and a very different structure: not the same shot.
      expect(
        pairMiss(wide, shot('other', [48, 10], _bits(40), 0.007), moments),
        isNotNull,
      );
      // A different pair at a different zoom stays apart.
      expect(
        pairMiss(wide, shot('new', [1, 2], _bits(40), 0.038), moments),
        isNotNull,
      );
    });

    test('Best shots, same people only: the same pair at two zooms still links',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      List<double> mix(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      SimilarityCandidate pair(String name, double t, double? area) =>
          SimilarityCandidate(
            visualHash: name == 'a' ? 0 : _bits(8),
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 2,
            largestFaceArea: area,
            personColors: [mix(t), bin(10)],
          );
      final strict = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        samePeople: true,
      );
      // One person reads 0.13 apart (limit 0.12 with "Same people only").
      expect(pairMiss(pair('a', 0, 0.024), pair('b', 0.25, 0.012), strict), isNull);
      // A different person (far from the limit) is still different.
      expect(
        pairMiss(pair('a', 0, 0.024), pair('b', 0.6, 0.012), strict),
        PairMiss.clothing,
      );
    });

    test('Best shots, same people only: the same outfits with hidden clothing link', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      List<double> two(int x, int y) => [
        for (var k = 0; k < colorHistogramBins; k++) k == x || k == y ? 0.5 : 0.0,
      ];
      // One person reads 0.16 apart from bin(12), but the pair's outfit together
      // differs by only about 0.08.
      List<double> blend(int x, int y, double w) => [
        for (var k = 0; k < colorHistogramBins; k++)
          k == x ? w : (k == y ? 1 - w : 0.0),
      ];
      SimilarityCandidate photo(String name, int faces, List<List<double>> colours) =>
          SimilarityCandidate(
            visualHash: name == 'a' ? 0 : _bits(8),
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: faces,
            largestFaceArea: 0.02,
            personColors: colours,
          );
      final strict = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        samePeople: true,
      );
      final a = photo('a', 4, [bin(10), bin(11), bin(12), bin(13)]);
      // Two people match one by one; the other two read half-hidden, but the
      // outfits taken together are the same.
      final hidden = photo('b', 4, [bin(10), bin(11), two(12, 13), two(12, 13)]);
      expect(pairMiss(a, hidden, strict), isNull);
      // Two people match, and the other two are really different clothes.
      final different = photo('b', 4, [bin(10), bin(11), bin(14), bin(15)]);
      expect(pairMiss(a, different, strict), PairMiss.clothing);
      // A couple: one matches, and together the outfit is the same.
      final pairA = photo('a', 2, [bin(10), bin(12)]);
      final pairB = photo('b', 2, [bin(10), blend(12, 13, 0.7)]);
      expect(pairMiss(pairA, pairB, strict), isNull);
      // One person the same, the partner in clearly different clothes.
      final otherPartner = photo('b', 2, [bin(10), bin(15)]);
      expect(pairMiss(pairA, otherPartner, strict), PairMiss.clothing);
    });

    test('Best moments: a wide shot against a close-up gets more room', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      List<double> mix(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      SimilarityCandidate shot(
        String name,
        double clothesT,
        double sceneT,
        double area,
      ) => SimilarityCandidate(
        visualHash: name == 'wide' ? 0 : _bits(40),
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorHistogram: mix(sceneT),
        colorLayout: List<double>.filled(12, 0.5),
        faceCount: 2,
        largestFaceArea: area,
        personColors: [mix(clothesT), bin(10)],
      );
      final moments = SimilarityThresholds.moments();
      final wide = shot('wide', 0, 0, 0.006);
      // Six times the face size: colour 0.15 and clothing 0.30 are allowed.
      expect(pairMiss(wide, shot('close', 0.51, 0.28, 0.038), moments), isNull);
      // Only two and a half times: the plain limits (0.10 and 0.25) apply.
      expect(
        pairMiss(wide, shot('near', 0.51, 0.28, 0.015), moments),
        isNotNull,
      );
      // Six times the size but a different pair: still apart.
      final other = SimilarityCandidate(
        visualHash: _bits(40),
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: 'other',
        colorHistogram: mix(0.28),
        colorLayout: List<double>.filled(12, 0.5),
        faceCount: 2,
        largestFaceArea: 0.038,
        personColors: [bin(1), bin(2)],
      );
      expect(pairMiss(wide, other, moments), isNotNull);
    });

    test('Best moments: a tighter crop with one fewer face still links', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(
        String name,
        List<int> clothes,
        int hash,
        double layout,
      ) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, layout),
            faceCount: clothes.length,
            personColors: [for (final c in clothes) bin(c)],
          );
      // Same background and colours, the crop is tighter and one person left
      // the frame; everyone in the tighter shot is in the wider one.
      final crop = [
        shot('wide', [48, 10, 20, 5], 0, 0.5),
        shot('tight', [48, 10, 20], _bits(27), 0.61),
      ];
      expect(
        _names(
          crop,
          clusterSimilar(crop, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['tight', 'wide'],
        ],
      );
      // Two people in the tighter shot are not in the wider one: not the same group.
      final other = [
        shot('wide', [48, 10, 20, 5], 0, 0.5),
        shot('tight', [48, 40, 33], _bits(27), 0.61),
      ];
      expect(
        clusterSimilar(other, thresholds: SimilarityThresholds.moments()),
        isEmpty,
      );
    });

    test('Best moments: a tight crop two faces short stays with the wider shots',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(String name, List<int> clothes, int hash) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: clothes.length,
            personColors: [for (final c in clothes) bin(c)],
          );
      // The 4-face shot links to both; the 3-face and 5-face shots differ by
      // two faces but everyone in the 3-face shot is in the 5-face one.
      final scene = [
        shot('five', [48, 10, 20, 5], 0),
        shot('four', [48, 10, 20, 5], _bits(6)),
        shot('three', [48, 10, 20], _bits(12)),
      ];
      expect(
        _names(
          scene,
          clusterSimilar(scene, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['five', 'four', 'three'],
        ],
      );
    });

    test('Best moments: crowd photos with different people read stay together',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate crowd(String name, List<int> clothes) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 8,
            personColors: [for (final c in clothes) bin(c)],
          );
      // a-b share one person, b-c share one, a and c share nobody: the four
      // faces read from a big group are a different four each time.
      final party = [
        crowd('a', [1, 2, 3, 4]),
        crowd('b', [1, 5, 6, 7]),
        crowd('c', [7, 8, 9, 10]),
      ];
      expect(
        _names(
          party,
          clusterSimilar(party, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a', 'b', 'c'],
        ],
      );
    });

    test('Best shots: a chain of crowd photos with different people stays apart',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(String name, List<int> clothes) =>
          SimilarityCandidate(
            visualHash: 0,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 8,
            personColors: [for (final c in clothes) bin(c)],
          );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        samePeople: true,
      );
      // a and c share nobody, so Best shots does not put all three together.
      final party = [
        shot('a', [1, 2, 3, 4]),
        shot('b', [1, 5, 6, 7]),
        shot('c', [7, 8, 9, 10]),
      ];
      final clusters = clusterSimilar(party, thresholds: thresholds);
      expect(
        clusters.any((cluster) => cluster.members.length == 3),
        isFalse,
      );
    });

    test('Best moments: a chain of look-alikes cannot join different people',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate trio(
        String name,
        List<int> clothes, {
        int? faces,
        int hash = 0,
      }) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: faces ?? clothes.length,
            personColors: [for (final c in clothes) bin(c)],
          );
      // a-b and b-c each differ by one person, so both link, but a and c
      // share only one of three: they are different groups of people.
      final chain = [
        trio('a', [48, 10, 20]),
        trio('b', [48, 10, 1], hash: _bits(8)),
        trio('c', [48, 1, 2], hash: _bits(8) | (0xFF << 8)),
      ];
      expect(
        _names(
          chain,
          clusterSimilar(chain, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a', 'b'],
        ],
      );
      // The same shot twice is one unit: a third photo that matches only one
      // of them cannot part them.
      final burst = [
        trio('a1', [48, 10, 20]),
        trio('a2', [48, 10, 1]),
        trio('x', [48, 1, 2], hash: _bits(6)),
      ];
      expect(
        _names(
          burst,
          clusterSimilar(burst, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a1', 'a2', 'x'],
        ],
      );
      // Photos that match each other stay together, however many there are.
      final same = [
        for (final name in ['p', 'q', 'r', 's', 't'])
          trio(name, [48, 10, 20]),
      ];
      expect(
        _names(
          same,
          clusterSimilar(same, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['p', 'q', 'r', 's', 't'],
        ],
      );
      // A few people in one photo and a crowd in the other are not one moment.
      final crowd = [
        trio('few', [48, 10, 20]),
        trio('many', [48, 10, 20, 30], faces: 8),
      ];
      expect(
        clusterSimilar(crowd, thresholds: SimilarityThresholds.moments()),
        isEmpty,
      );
    });

    test('Best moments: the same scene a little off in colour, the same people',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      List<double> scene(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      SimilarityCandidate pair(String name, int hash, double t) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: scene(t),
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 2,
            personColors: [bin(48), bin(10)],
          );
      final moments = SimilarityThresholds.moments();
      // Colour difference 0.11 (just over the 0.10 colour link), same layout,
      // same people: one scene.
      expect(pairMiss(pair('a', 0, 0), pair('b', _bits(26), 0.21), moments), isNull);
      // A clearly different colour profile is not.
      expect(
        pairMiss(pair('a', 0, 0), pair('c', _bits(26), 0.30), moments),
        PairMiss.notCloseEnough,
      );
    });

    test('Best moments: a far-away or cut-off person is not counted', () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate shot(
        String name,
        int hash, {
        required int faces,
        required List<List<double>> colours,
        int? mainFaces,
        List<List<double>>? mainColours,
      }) => SimilarityCandidate(
        visualHash: hash,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
        colorLayout: List<double>.filled(12, 0.5),
        faceCount: faces,
        personColors: colours,
        largestFaceArea: 0.02,
        mainFaceCount: mainFaces,
        mainPeople: mainColours,
      );
      final moments = SimilarityThresholds.moments();
      final two = shot('a', 0, faces: 2, colours: [bin(10), bin(20)]);
      // Two girls plus someone far away (a third, differently dressed face).
      final withBystander = shot(
        'b',
        _bits(8),
        faces: 3,
        colours: [bin(10), bin(20), bin(40)],
        mainFaces: 2,
        mainColours: [bin(10), bin(20)],
      );
      expect(pairMiss(two, withBystander, moments), isNull);
      // Without the main-people reading, three faces against two is a
      // different group.
      final unmeasured = shot(
        'c',
        _bits(8),
        faces: 3,
        colours: [bin(10), bin(20), bin(40)],
      );
      expect(pairMiss(two, unmeasured, moments), isNotNull);
      // A main person who really differs still keeps them apart.
      final otherGirl = shot(
        'd',
        _bits(8),
        faces: 3,
        colours: [bin(10), bin(30), bin(40)],
        mainFaces: 2,
        mainColours: [bin(10), bin(30)],
      );
      expect(pairMiss(two, otherGirl, moments), PairMiss.clothing);
      // Best shots does not use the main-people reading at all.
      expect(
        pairMiss(
          two,
          withBystander,
          SimilarityThresholds.forLevel(MatchLevel.balanced, samePeople: true),
        ),
        isNotNull,
      );
      // And the grouping itself joins the two moments' photos.
      expect(
        clusterSimilar([two, withBystander], thresholds: moments),
        hasLength(1),
      );
    });

    test('Best moments: four people in nearly the same frame need half to match',
        () {
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate four(String name, int hash, List<int> clothes) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 4,
            personColors: [for (final c in clothes) bin(c)],
          );
      final moments = SimilarityThresholds.moments();
      final a = four('a', 0, [48, 10, 20, 30]);
      // A balloon hides two people's clothing: two of four still match.
      expect(pairMiss(a, four('b', _bits(20), [48, 10, 1, 2]), moments), isNull);
      // One of four matching is a different group of people.
      expect(
        pairMiss(a, four('c', _bits(20), [48, 1, 2, 3]), moments),
        PairMiss.clothing,
      );
      // A different frame (shape difference above 26) keeps the full test.
      expect(
        pairMiss(a, four('d', _bits(30), [48, 10, 1, 2]), moments),
        isNotNull,
      );
      // Best shots keeps its own rule.
      expect(
        pairMiss(
          a,
          four('e', _bits(20), [48, 10, 1, 2]),
          SimilarityThresholds.forLevel(MatchLevel.balanced, samePeople: true),
        ),
        isNotNull,
      );
    });

    test('Best moments: a clothing difference just over the limit still joins parts',
        () {
      List<double> mix(double t) => [
        1 - t,
        t,
        for (var i = 2; i < colorHistogramBins; i++) 0.0,
      ];
      List<double> bin(int index) => [
        for (var k = 0; k < colorHistogramBins; k++) k == index ? 1.0 : 0.0,
      ];
      SimilarityCandidate pair(String name, int hash, double t) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorHistogram: [1, for (var i = 1; i < colorHistogramBins; i++) 0],
            colorLayout: List<double>.filled(12, 0.5),
            faceCount: 2,
            personColors: [mix(t), bin(40)],
          );
      // a-b and b-c match; a-c differ by 0.26 in one person's clothing (limit
      // 0.25), so the same-people check parts them. Joining uses 0.30.
      final trio = [
        pair('a', 0, 0.0),
        pair('b', _bits(8), 0.22),
        pair('c', _bits(16), 0.45),
      ];
      expect(
        pairMiss(trio[0], trio[2], SimilarityThresholds.moments()),
        PairMiss.clothing,
      );
      expect(
        _names(
          trio,
          clusterSimilar(trio, thresholds: SimilarityThresholds.moments()),
        ),
        [
          ['a', 'b', 'c'],
        ],
      );
    });

    test('moments keep groups looser than best shots', () {
      expect(
        SimilarityThresholds.moments().splitShare,
        lessThan(SimilarityThresholds.forLevel(MatchLevel.loose).splitShare),
      );
    });
  });

  group('place', () {
    SimilarityCandidate at(String name, {double? lat, double? lon}) =>
        SimilarityCandidate(
          visualHash: 0,
          capturedAt: 0,
          captureSource: CaptureSource.unknown,
          tieBreaker: name,
          latitude: lat,
          longitude: lon,
        );

    test('distanceMeters is close to the real distance', () {
      expect(distanceMeters(-41.29, 174.78, -41.29, 174.78), 0);
      // One degree of latitude is about 111 km.
      expect(distanceMeters(0, 0, 1, 0), closeTo(111195, 300));
    });

    test('photos far apart are separate moments only when place is on', () {
      final shots = [
        at('a', lat: -41.2900, lon: 174.7800),
        at('b', lat: -41.2901, lon: 174.7801),
        at('c', lat: -41.3500, lon: 174.8500),
      ];
      final off = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.moments(),
      );
      expect(_names(shots, off), [
        ['a', 'b', 'c'],
      ]);
      final on = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.moments(placeMeters: 150),
      );
      expect(_names(shots, on), [
        ['a', 'b'],
      ]);
    });

    test('a photo with no location is not limited', () {
      final shots = [at('a', lat: -41.29, lon: 174.78), at('b')];
      final clusters = clusterSimilar(
        shots,
        thresholds: SimilarityThresholds.moments(placeMeters: 150),
      );
      expect(_names(shots, clusters), [
        ['a', 'b'],
      ]);
    });
  });

  group('best shots keep one scene together', () {
    List<double> flat(double v) => [for (var i = 0; i < 36 * 3; i++) v];
    List<double> bin(int i) => [
      for (var k = 0; k < colorHistogramBins; k++) k == i ? 1.0 : 0.0,
    ];
    SimilarityCandidate shot(String name, int hash, int seconds, double v) =>
        SimilarityCandidate(
          visualHash: hash,
          capturedAt: _t0 + seconds * 1000,
          captureSource: CaptureSource.exif,
          tieBreaker: name,
          colorLayout: flat(v),
          colorHistogram: bin(10),
          faceCount: 2,
        );
    final thresholds = SimilarityThresholds.forLevel(
      MatchLevel.balanced,
      timeMode: TimeMode.hint,
    );

    test('a wider shot 12 s later joins the earlier shots', () {
      final shots = [
        shot('a', 0, 0, 0.5),
        shot('b', _bits(3), 4, 0.5),
        shot('c', _bits(30), 12, 0.6),
      ];
      final clusters = clusterSimilar(shots, thresholds: thresholds);
      expect(_names(shots, clusters), [
        ['a', 'b', 'c'],
      ]);
    });

    test('a solo shot and a couple are kept apart, unless people are off', () {
      SimilarityCandidate faces(String name, int count) => SimilarityCandidate(
        visualHash: 0,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorLayout: flat(0.5),
        colorHistogram: bin(10),
        faceCount: count,
      );
      final shots = [faces('solo', 1), faces('couple', 2)];
      final apart = SimilarityThresholds.forLevel(
        MatchLevel.loose,
        timeMode: TimeMode.off,
      );
      final together = SimilarityThresholds.forLevel(
        MatchLevel.loose,
        timeMode: TimeMode.off,
        splitByPeople: false,
      );
      expect(clusterSimilar(shots, thresholds: apart), isEmpty);
      expect(clusterSimilar(shots, thresholds: together), hasLength(1));
    });

    test('clothing strictness is separate from how loose matching is', () {
      final loose = SimilarityThresholds.forLevel(
        MatchLevel.loose,
        timeMode: TimeMode.off,
        people: MatchLevel.balanced,
      );
      final strictClothes = SimilarityThresholds.forLevel(
        MatchLevel.loose,
        timeMode: TimeMode.off,
        people: MatchLevel.strict,
      );
      expect(loose.maxSubjectDistance, 0.18);
      expect(strictClothes.maxSubjectDistance, 0.12);
      expect(strictClothes.maxLinkDistance, loose.maxLinkDistance);
    });

    test('the same person in the same clothes groups despite a new pose', () {
      SimilarityCandidate person(
        String name,
        int hash,
        double layout,
        int clothes,
      ) => SimilarityCandidate(
        visualHash: hash,
        capturedAt: 0,
        captureSource: CaptureSource.unknown,
        tieBreaker: name,
        colorLayout: flat(layout),
        colorHistogram: bin(10),
        faceCount: 1,
        personColors: [bin(clothes)],
      );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      // Structure and layout moved a lot, but it is the same person.
      final same = [person('a', 0, 0.5, 5), person('b', _bits(44), 0.7, 5)];
      expect(clusterSimilar(same, thresholds: thresholds), hasLength(1));
      // Different clothes: never the same person.
      final other = [person('a', 0, 0.5, 5), person('b', _bits(44), 0.7, 40)];
      expect(clusterSimilar(other, thresholds: thresholds), isEmpty);
    });

    test('similar clothes on another day are not grouped by clothing alone', () {
      SimilarityCandidate person(String name, int hash, int hours, int source) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: _t0 + hours * 3600 * 1000,
            captureSource: source,
            tieBreaker: name,
            colorLayout: flat(0.5),
            colorHistogram: bin(10),
            faceCount: 1,
            personColors: [bin(5)],
          );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      // Structure far apart, same clothing colours: grouped within a day...
      final sameDay = [
        person('a', 0, 0, CaptureSource.exif),
        person('b', _bits(44), 2, CaptureSource.exif),
      ];
      expect(clusterSimilar(sameDay, thresholds: thresholds), hasLength(1));
      // ...but not 19 days apart.
      final days = [
        person('a', 0, 0, CaptureSource.exif),
        person('b', _bits(44), 19 * 24, CaptureSource.exif),
      ];
      expect(clusterSimilar(days, thresholds: thresholds), isEmpty);
      // A file date is not trusted: nothing changes without a camera time.
      final noTime = [
        person('a', 0, 0, CaptureSource.unknown),
        person('b', _bits(44), 19 * 24, CaptureSource.unknown),
      ];
      expect(clusterSimilar(noTime, thresholds: thresholds), hasLength(1));
      // Near-identical pictures still group across days (a reshoot).
      final reshoot = [
        person('a', 0, 0, CaptureSource.exif),
        person('b', _bits(2), 19 * 24, CaptureSource.exif),
      ];
      expect(clusterSimilar(reshoot, thresholds: thresholds), hasLength(1));
    });

    test('the reason names days when the photos are far apart', () {
      SimilarityCandidate at(String name, int hours) => SimilarityCandidate(
        visualHash: name == 'a' ? 0 : _bits(44),
        capturedAt: _t0 + hours * 3600 * 1000,
        captureSource: CaptureSource.exif,
        tieBreaker: name,
        colorLayout: flat(0.5),
        colorHistogram: bin(10),
        faceCount: 1,
        personColors: [bin(5)],
      );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      expect(
        pairMissReason(at('a', 0), at('b', 19 * 24), thresholds),
        'They were taken about 19 days apart.',
      );
    });

    test('a photo with no clothing colours only joins a near-identical shot', () {
      SimilarityCandidate person(String name, int hash, List<List<double>>? c) =>
          SimilarityCandidate(
            visualHash: hash,
            capturedAt: 0,
            captureSource: CaptureSource.unknown,
            tieBreaker: name,
            colorLayout: flat(0.5),
            colorHistogram: bin(10),
            faceCount: 1,
            personColors: c,
          );
      final thresholds = SimilarityThresholds.forLevel(
        MatchLevel.balanced,
        timeMode: TimeMode.off,
      );
      // Same room, someone else, unknown clothes: not the same group.
      expect(
        clusterSimilar([
          person('girl', 0, [bin(5)]),
          person('man', _bits(20), null),
        ], thresholds: thresholds),
        isEmpty,
      );
      // A near-identical frame still joins.
      expect(
        clusterSimilar([
          person('girl', 0, [bin(5)]),
          person('same', _bits(2), null),
        ], thresholds: thresholds),
        hasLength(1),
      );
    });

    test('a shot minutes later stays out', () {
      final shots = [
        shot('a', 0, 0, 0.5),
        shot('b', _bits(3), 4, 0.5),
        shot('c', _bits(30), 300, 0.75),
      ];
      final clusters = clusterSimilar(shots, thresholds: thresholds);
      expect(_names(shots, clusters), [
        ['a', 'b'],
      ]);
    });
  });
}
