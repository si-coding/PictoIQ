import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/shared/shot_ranking.dart';

ShotFeatures _features({
  double sharpness = 120,
  double meanLuma = 120,
  FaceSignals? faces,
}) => ShotFeatures(
  signals: ImageSignals(
    sharpness: sharpness,
    meanLuma: meanLuma,
    highlightClip: 0,
    shadowClip: 0,
  ),
  megapixels: 12,
  faces: faces,
);

const _clearPerson = FaceSignals(
  count: 1,
  eyesOpenMin: 0.9,
  smileAverage: 0.6,
  largestFaceArea: 0.05,
  faceSharpness: 40,
  frameSharpness: 100,
);

void main() {
  group('a best moment needs a clear person', () {
    test('a sharp photo of a clearly visible person qualifies', () {
      expect(isMeaningfulMoment(_features(faces: _clearPerson)), isTrue);
    });

    test('scenery is never a best moment, even when it is sharp', () {
      expect(isMeaningfulMoment(_features()), isFalse);
      expect(
        isMeaningfulMoment(_features(faces: FaceSignals.none)),
        isFalse,
      );
      expect(
        momentProblems(_features()).join(' '),
        contains('No person can be seen clearly'),
      );
    });

    test('unmeasured photos do not qualify', () {
      expect(isMeaningfulMoment(null), isFalse);
    });

    test('a lamp-lit or bright indoor moment is not called uneven', () {
      // Mean brightness 160 scores 68: fine for a moment, not for a lone
      // best shot (which needs 80).
      final bright = _features(faces: _clearPerson, meanLuma: 160);
      expect(isMeaningfulMoment(bright), isTrue);
      expect(loneShotProblems(bright).join(' '), contains('light is uneven'));
      // A very dark photo is still not a moment.
      final dark = _features(faces: _clearPerson, meanLuma: 30);
      expect(isMeaningfulMoment(dark), isFalse);
      expect(momentProblems(dark).join(' '), contains('light is uneven'));
    });

    test('a person with a soft face does not qualify', () {
      const soft = FaceSignals(
        count: 2,
        eyesOpenMin: 0.9,
        smileAverage: 0.5,
        largestFaceArea: 0.05,
        faceSharpness: 4,
        frameSharpness: 100,
      );
      expect(isMeaningfulMoment(_features(faces: soft)), isFalse);
    });

    test('a soft whole picture does not qualify', () {
      expect(
        isMeaningfulMoment(_features(sharpness: 20, faces: _clearPerson)),
        isFalse,
      );
    });

    test('an extreme close-up (a face filling most of the picture) is not a moment', () {
      FaceSignals face(double area) => FaceSignals(
        count: 1,
        eyesOpenMin: 0.99,
        smileAverage: 0.3,
        largestFaceArea: area,
        faceSharpness: 40,
        frameSharpness: 100,
      );
      expect(isMeaningfulMoment(_features(faces: face(0.3))), isTrue);
      expect(isMeaningfulMoment(_features(faces: face(0.61))), isFalse);
      expect(
        momentProblems(_features(faces: face(0.61))).join(' '),
        contains('too close'),
      );
      // Best shots does not use this limit.
      expect(loneShotProblems(_features(faces: face(0.61))), isEmpty);
    });

    test('a single small face (0.5% of the picture) is not the subject', () {
      const small = FaceSignals(
        count: 1,
        eyesOpenMin: 0.86,
        smileAverage: 0.7,
        largestFaceArea: 0.005,
        faceSharpness: 366,
        frameSharpness: 1623,
      );
      expect(isMeaningfulMoment(_features(faces: small)), isFalse);
      expect(
        momentProblems(_features(faces: small)).join(' '),
        contains('fills only 0.5%'),
      );
    });

    test('a full-length couple with small clear faces qualifies', () {
      const couple = FaceSignals(
        count: 2,
        eyesOpenMin: 0.9,
        smileAverage: 0.8,
        largestFaceArea: 0.007,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      expect(isMeaningfulMoment(_features(faces: couple)), isTrue);
    });

    test('a group needs less per face than one person', () {
      const group = FaceSignals(
        count: 5,
        eyesOpenMin: 0.9,
        smileAverage: 0.6,
        largestFaceArea: 0.0045,
        faceSharpness: 200,
        frameSharpness: 800,
      );
      expect(isMeaningfulMoment(_features(faces: group)), isTrue);
    });

    test('glasses or a big smile can lower the eye reading without a blink', () {
      const squint = FaceSignals(
        count: 2,
        eyesOpenMin: 0.38,
        smileAverage: 0.8,
        largestFaceArea: 0.007,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      expect(isMeaningfulMoment(_features(faces: squint)), isTrue);
    });

    test('clearly closed eyes still rule a photo out', () {
      const blink = FaceSignals(
        count: 2,
        eyesOpenMin: 0.08,
        smileAverage: 0.8,
        largestFaceArea: 0.02,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      expect(isMeaningfulMoment(_features(faces: blink)), isFalse);
      expect(
        momentProblems(_features(faces: blink)).join(' '),
        contains('eyes look closed'),
      );
    });

    test('a low eye reading with nobody smiling is still closed', () {
      const flat = FaceSignals(
        count: 1,
        eyesOpenMin: 0.38,
        smileAverage: 0.1,
        largestFaceArea: 0.02,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      expect(isMeaningfulMoment(_features(faces: flat)), isFalse);
    });

    test('a tiny distant face does not count as a person', () {
      const tiny = FaceSignals(
        count: 1,
        eyesOpenMin: 0.9,
        smileAverage: 0.5,
        largestFaceArea: 0.0005,
      );
      expect(isMeaningfulMoment(_features(faces: tiny)), isFalse);
    });

    test('looking away is allowed (candles, a toast, a candid laugh)', () {
      const candles = FaceSignals(
        count: 4,
        eyesOpenMin: 0.9,
        smileAverage: 0.7,
        largestFaceArea: 0.03,
        lookingAwayMax: 60,
        lookingAwayCount: 1,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      expect(isMeaningfulMoment(_features(faces: candles)), isTrue);
      expect(
        momentProblems(_features(faces: candles)).join(' '),
        isNot(contains('looking away')),
      );
      // Best shots still counts it as a fault.
      expect(
        loneShotProblems(_features(faces: candles)).join(' '),
        contains('looking away'),
      );
    });

    test('most people must face the camera in a distant group', () {
      FaceSignals group(int count, int away, {double area = 0.01}) =>
          FaceSignals(
        count: count,
        eyesOpenMin: 0.9,
        smileAverage: 0.7,
        largestFaceArea: area,
        lookingAwayMax: away > 0 ? 60 : 5,
        lookingAwayCount: away,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      // 3 of 4 (75%) and 7 of 10 (70%) face the camera: fine.
      expect(isMeaningfulMoment(_features(faces: group(4, 1))), isTrue);
      expect(isMeaningfulMoment(_features(faces: group(10, 3))), isTrue);
      // 2 of 3 (67%) and 3 of 6 (50%): backs and profiles, not a moment.
      expect(isMeaningfulMoment(_features(faces: group(3, 1))), isFalse);
      expect(
        momentProblems(_features(faces: group(6, 3))).join(' '),
        contains('Only 3 of 6 people face the camera'),
      );
      // A couple looking at each other and one person looking away are the
      // story, whatever the face size.
      expect(isMeaningfulMoment(_features(faces: group(2, 2))), isTrue);
      expect(isMeaningfulMoment(_features(faces: group(2, 1))), isTrue);
      expect(isMeaningfulMoment(_features(faces: group(1, 1))), isTrue);
      // A close candid shot (faces over 1.5% of the picture) keeps the old
      // rule: looking away is allowed.
      expect(
        isMeaningfulMoment(_features(faces: group(6, 3, area: 0.03))),
        isTrue,
      );
    });

    test('a person cropped at the edge only counts for one or two people', () {
      FaceSignals cake(int count) => FaceSignals(
        count: count,
        eyesOpenMin: 0.9,
        smileAverage: 0.7,
        largestFaceArea: 0.03,
        faceSharpness: 300,
        frameSharpness: 900,
        edgeCutoff: true,
      );
      // Leaning over a cake: a group photo with someone at the frame edge.
      expect(isMeaningfulMoment(_features(faces: cake(4))), isTrue);
      expect(isMeaningfulMoment(_features(faces: cake(3))), isTrue);
      // A pair or a single person with a cropped head is still a fault.
      expect(
        momentProblems(_features(faces: cake(2))).join(' '),
        contains('cut off at the edge'),
      );
      expect(isMeaningfulMoment(_features(faces: cake(1))), isFalse);
      // Best shots still count it for everyone.
      expect(
        loneShotProblems(_features(faces: cake(4))).join(' '),
        contains('cut off at the edge'),
      );
    });

    test('closed or lowered eyes only count for one or two people', () {
      FaceSignals candles(int count) => FaceSignals(
        count: count,
        eyesOpenMin: 0.03,
        smileAverage: 0.4,
        largestFaceArea: 0.03,
        faceSharpness: 300,
        frameSharpness: 900,
      );
      // People looking down at the candles: a group photo is still the moment.
      expect(isMeaningfulMoment(_features(faces: candles(3))), isTrue);
      expect(isMeaningfulMoment(_features(faces: candles(6))), isTrue);
      // One or two people with closed eyes is still a weak photo.
      expect(isMeaningfulMoment(_features(faces: candles(2))), isFalse);
      expect(isMeaningfulMoment(_features(faces: candles(1))), isFalse);
      // Best shots keep the strict eye check for everyone.
      expect(
        loneShotProblems(_features(faces: candles(4))).join(' '),
        contains('eyes look closed'),
      );
    });
  });
}
