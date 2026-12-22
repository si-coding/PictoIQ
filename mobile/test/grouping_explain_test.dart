import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart';
import 'package:pictoiq_mobile/shared/grouping_explain.dart';
import 'package:pictoiq_mobile/shared/shot_ranking.dart';
import 'package:pictoiq_mobile/shared/similarity_grouping.dart';

FolderScanPhoto _photo({
  ShotFeatures? features,
  bool document = false,
  String id = 'a',
  int hash = 0,
}) =>
    FolderScanPhoto(
      uri: id,
      name: '$id.jpg',
      relativePath: '$id.jpg',
      size: 1,
      modifiedAt: 1,
      sha256: null,
      visualHash: hash,
      qualityScore: 0,
      qualityNotes: const [],
      previewBytes: null,
      isDocument: document,
      features: features,
    );

ShotFeatures _features({double sharpness = 120, FaceSignals? faces}) =>
    ShotFeatures(
      signals: ImageSignals(
        sharpness: sharpness,
        meanLuma: 120,
        highlightClip: 0,
        shadowClip: 0,
      ),
      megapixels: 12,
      faces: faces,
    );

void main() {
  test('exact duplicates explain identical contents', () {
    final reasons = explainUngrouped(
      photo: _photo(),
      tool: UngroupedTool.exactDuplicates,
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
    );
    expect(reasons.single, contains('exactly the same'));
  });

  test('best shots explains that single photos are not listed', () {
    final reasons = explainUngrouped(
      photo: _photo(features: _features()),
      tool: UngroupedTool.bestShots,
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
    );
    expect(reasons.join(' '), contains('two or more'));
  });

  test('best moments lists what is wrong with a lone photo', () {
    final reasons = explainUngrouped(
      photo: _photo(
        features: _features(
          sharpness: 5,
          faces: const FaceSignals(
            count: 1,
            eyesOpenMin: 0.1,
            smileAverage: 0.5,
          ),
        ),
      ),
      tool: UngroupedTool.bestMoments,
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
    );
    final text = reasons.join(' ');
    expect(text, contains('soft'));
    expect(text, contains('eyes look closed'));
    // A moment can be a single photo, so "no similar photo" is never the reason.
    expect(text, isNot(contains('similar enough')));
    expect(text, contains('Not offered as a moment'));
  });

  test('loneShotProblems is empty exactly when isClearlyGood', () {
    expect(loneShotProblems(_features()), isEmpty);
    expect(isClearlyGood(_features()), isTrue);
    expect(loneShotProblems(_features(sharpness: 5)), isNotEmpty);
    expect(isClearlyGood(_features(sharpness: 5)), isFalse);
  });

  test('best shots names the closest photo and why they were not grouped', () {
    final lone = _photo(id: 'a');
    final other = _photo(id: 'b', hash: 0xFFF);
    final reasons = explainUngrouped(
      photo: lone,
      tool: UngroupedTool.bestShots,
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      scanned: [lone, other],
      thresholds: SimilarityThresholds.forLevel(MatchLevel.balanced),
    );
    final text = reasons.join(' ');
    expect(text, contains('Most alike photo: b.jpg'));
    expect(text, isNot(contains('close enough in time')));
  });

  test('a photo nothing looks like says it stands alone', () {
    final lone = _photo(id: 'a');
    final other = _photo(id: 'b', hash: 0xFFFFFFFFFF);
    final reasons = explainUngrouped(
      photo: lone,
      tool: UngroupedTool.bestShots,
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      scanned: [lone, other],
      thresholds: SimilarityThresholds.forLevel(MatchLevel.balanced),
    );
    final text = reasons.join(' ');
    expect(text, contains('stands alone'));
    expect(text, isNot(contains('Most alike photo')));
  });

  test('pairMissReason names the check that kept two photos apart', () {
    SimilarityCandidate shot(
      int faces, {
      List<List<double>>? clothes,
      int hash = 0,
    }) => SimilarityCandidate(
      visualHash: hash,
      capturedAt: 0,
      captureSource: CaptureSource.unknown,
      tieBreaker: 'x$faces$hash',
      faceCount: faces,
      personColors: clothes,
    );
    final thresholds = SimilarityThresholds.forLevel(
      MatchLevel.balanced,
      samePeople: true,
    );
    expect(
      pairMissReason(shot(1), shot(6), thresholds),
      contains('number of faces'),
    );
    // Faces but no clothing to compare: only a near-identical shot matches.
    expect(
      pairMissReason(shot(2), shot(2, hash: 0xFFFFF), thresholds),
      contains('clothing'),
    );
    final clothes = [
      [1.0, 0.0, 0.0, 0.0],
      [1.0, 0.0, 0.0, 0.0],
    ];
    expect(
      pairMissReason(
        shot(2, clothes: clothes),
        shot(2, clothes: clothes),
        thresholds,
      ),
      isNull,
    );
  });

  test('the note and the grouping use the same check', () {
    final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
    SimilarityCandidate shot(int tag, int hash) => SimilarityCandidate(
      visualHash: hash,
      capturedAt: 0,
      captureSource: CaptureSource.unknown,
      tieBreaker: 'p$tag',
      faceCount: 2,
      personColors: const [
        [1.0, 0.0, 0.0, 0.0],
        [0.0, 1.0, 0.0, 0.0],
      ],
    );
    for (final hash in [0, 0xF, 0xFFFF, 0xFFFFFFFF, 0xFFFFFFFFFFFF]) {
      final a = shot(1, 0);
      final b = shot(2, hash);
      final grouped = clusterSimilar(
        [a, b],
        thresholds: thresholds,
      ).any((cluster) => cluster.members.length >= 2);
      expect(
        pairMiss(a, b, thresholds) == null,
        grouped,
        reason: 'hash difference $hash',
      );
      expect(pairMissReason(a, b, thresholds) == null, grouped);
    }
  });

  test('scanReport lists every photo and explains the ungrouped ones', () {
    final grouped = _photo(id: 'a');
    final lone = _photo(id: 'b', hash: 0xFFF);
    final report = scanReport(
      photos: [grouped, lone],
      groupOf: {grouped.uri: 'Group 1'},
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      thresholds: SimilarityThresholds.forLevel(MatchLevel.balanced),
    );
    expect(report, contains('a.jpg'));
    expect(report, contains('Group 1'));
    expect(report, contains('b.jpg'));
    expect(report, contains('NOT GROUPED'));
    expect(report, contains('closest: a.jpg (Group 1)'));
  });

  test('a Best shots report names the nearest photo in another group', () {
    final a = _photo(id: 'a');
    final b = _photo(id: 'b');
    final thresholds = SimilarityThresholds.forLevel(MatchLevel.balanced);
    final apart = scanReport(
      photos: [a, b],
      groupOf: {a.uri: 'Group 1', b.uri: 'Group 2'},
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      thresholds: thresholds,
    );
    expect(apart, contains('nearest in another group: b.jpg (Group 2)'));
    // Alike photos in one group need no explanation.
    final together = scanReport(
      photos: [a, b],
      groupOf: {a.uri: 'Group 1', b.uri: 'Group 1'},
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      thresholds: thresholds,
    );
    expect(together, isNot(contains('nearest in another group')));
    expect(together, contains('most alike in its group: b.jpg - shape difference'));
  });

  test('a Best moments report says what each moment shows and why alike '
      'photos are in different moments', () {
    final a = _photo(id: 'a');
    final b = _photo(id: 'b');
    final thresholds = SimilarityThresholds.moments();
    final apart = scanReport(
      photos: [a, b],
      groupOf: {a.uri: 'Moment 1', b.uri: 'Moment 2'},
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      thresholds: thresholds,
      moments: true,
      shown: {a.uri: 'best moment'},
    );
    expect(apart, contains('Best moments scan report'));
    expect(apart, contains('2 in moments'));
    expect(apart, contains('shown as best moment'));
    expect(apart, contains('best-moment bar:'));
    expect(apart, contains('nearest in another moment: b.jpg (Moment 2)'));
    expect(apart, contains('one clothing miss allowed true'));
    expect(apart, contains('same people checked pair by pair true'));
    // Alike photos in the same moment need no explanation.
    final together = scanReport(
      photos: [a, b],
      groupOf: {a.uri: 'Moment 1', b.uri: 'Moment 1'},
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      thresholds: thresholds,
      moments: true,
    );
    expect(together, isNot(contains('nearest in another moment')));
  });

  test('a Best moments report explains a group that was not shown', () {
    final a = _photo(id: 'a');
    final b = _photo(id: 'b');
    final report = scanReport(
      photos: [a, b],
      groupOf: const {},
      documentMode: DocumentMode.leaveOut,
      contentFilter: ContentFilter.everything,
      thresholds: SimilarityThresholds.moments(),
      moments: true,
    );
    expect(report, contains('Hidden moment H1 (not shown)'));
    expect(
      report,
      contains('not shown: it is in Hidden moment H1 (not shown), 2 alike '
          'photos, not shown because none of them passes the best-moment bar'),
    );
    // The reason is given once, not repeated as a "closest" line.
    expect(report, isNot(contains('closest:')));
  });
}
