import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/features/settings/app_settings.dart';
import 'package:pictoiq_mobile/features/settings/category_settings.dart';
import 'package:pictoiq_mobile/shared/photo_content.dart';
import 'package:pictoiq_mobile/shared/shot_ranking.dart';
import 'package:pictoiq_mobile/shared/similarity_grouping.dart'
    show ContentFilter;

Widget _body(SettingsCategory category, AppSettings settings, ValueChanged<AppSettings> onChanged) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CategorySettingsBody(
            category: category,
            settings: settings,
            onChanged: onChanged,
          ),
        ),
      ),
    );

void main() {
  group('content choice', () {
    test('People and Scenery combine into one filter', () {
      expect(
        ContentFilter.fromChoice(people: true, scenery: true),
        ContentFilter.peopleAndScenery,
      );
      expect(
        ContentFilter.fromChoice(people: true, scenery: false),
        ContentFilter.peopleOnly,
      );
      expect(
        ContentFilter.fromChoice(people: false, scenery: true),
        ContentFilter.sceneryOnly,
      );
      expect(
        ContentFilter.fromChoice(people: false, scenery: false),
        ContentFilter.everything,
      );
    });

    test('what each filter includes', () {
      expect(ContentFilter.peopleOnly.includesScenery, isFalse);
      expect(ContentFilter.sceneryOnly.includesPeople, isFalse);
      expect(ContentFilter.peopleAndScenery.includesPeople, isTrue);
      expect(ContentFilter.peopleAndScenery.includesScenery, isTrue);
      expect(ContentFilter.everything.includesPeople, isTrue);
    });

    test('new installs look for people only', () {
      expect(const AppSettings().contentFilter, ContentFilter.peopleOnly);
    });

    test('isAboutScenery needs a sure scenery label and no clear face', () {
      List<PhotoLabel> l(Map<String, double> m) => [
        for (final e in m.entries) PhotoLabel(e.key, e.value),
      ];
      expect(isAboutScenery(faceCount: 1, labels: l({'Sky': 0.95})), isFalse);
      expect(isAboutScenery(faceCount: 0, labels: l({'Sky': 0.9})), isTrue);
      expect(
        isAboutScenery(faceCount: 0, labels: l({'Sky': 0.65, 'Table': 0.95})),
        isFalse,
      );
      expect(isAboutScenery(faceCount: 0, labels: const []), isFalse);
      expect(isAboutScenery(faceCount: null, labels: null), isTrue);
    });

    test('an unclear subject is judged on a prominent face only', () {
      const soft = FaceSignals(
        count: 1,
        eyesOpenMin: null,
        smileAverage: null,
        largestFaceArea: 0.05,
        faceSharpness: 1,
        frameSharpness: 200,
      );
      expect(soft.isUnclearSubject(), isTrue);
      const tiny = FaceSignals(
        count: 1,
        eyesOpenMin: null,
        smileAverage: null,
        largestFaceArea: 0.0005,
        faceSharpness: 1,
        frameSharpness: 200,
      );
      expect(tiny.isUnclearSubject(), isFalse);
      expect(FaceSignals.none.isUnclearSubject(), isFalse);
    });
  });

  group('settings shared by Best shots and Exact photos', () {
    for (final category in [
      SettingsCategory.bestShot,
      SettingsCategory.duplicates,
    ]) {
      testWidgets('${category.name} offers people, scenery and documents', (
        tester,
      ) async {
        await tester.pumpWidget(
          _body(category, const AppSettings(), (_) {}),
        );
        expect(find.text('Which photos to include'), findsOneWidget);
        expect(find.widgetWithText(FilterChip, 'People'), findsOneWidget);
        expect(find.widgetWithText(FilterChip, 'Scenery'), findsOneWidget);
        expect(
          find.text('Documents and screenshots of pages'),
          findsOneWidget,
        );
      });
    }

    testWidgets('Best moments are about people: an information panel, no chips', (
      tester,
    ) async {
      await tester.pumpWidget(
        _body(SettingsCategory.bestMoments, const AppSettings(), (_) {}),
      );
      expect(find.text('Which photos to include'), findsNothing);
      expect(find.text('Always about people'), findsOneWidget);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.text('Scenery'), findsNothing);
      expect(
        find.text('Documents and screenshots of pages'),
        findsOneWidget,
      );
    });

    testWidgets('Best moments no longer has a separate no-people switch', (
      tester,
    ) async {
      await tester.pumpWidget(
        _body(SettingsCategory.bestMoments, const AppSettings(), (_) {}),
      );
      expect(find.text('Show moments with no people'), findsNothing);
    });

    testWidgets('both chips are lit when both are on and switch off one at a time', (
      tester,
    ) async {
      AppSettings? saved;
      await tester.pumpWidget(
        _body(
          SettingsCategory.duplicates,
          const AppSettings(contentFilter: ContentFilter.peopleAndScenery),
          (s) => saved = s,
        ),
      );
      FilterChip chip(String label) =>
          tester.widget<FilterChip>(find.widgetWithText(FilterChip, label));
      expect(chip('People').selected, isTrue);
      expect(chip('Scenery').selected, isTrue);

      await tester.tap(find.widgetWithText(FilterChip, 'Scenery'));
      await tester.pumpAndSettle();
      expect(saved?.contentFilter, ContentFilter.peopleOnly);

      await tester.tap(find.widgetWithText(FilterChip, 'People'));
      await tester.pumpAndSettle();
      expect(saved?.contentFilter, ContentFilter.everything);
    });

    test('the Best shots summary names the content choice', () {
      expect(
        settingsSummary(SettingsCategory.bestShot, const AppSettings()),
        contains('People only'),
      );
    });

    test('the moments summary says People, whatever the shared filter is', () {
      expect(
        settingsSummary(SettingsCategory.bestMoments, const AppSettings()),
        contains('People'),
      );
      expect(
        settingsSummary(
          SettingsCategory.bestMoments,
          const AppSettings(contentFilter: ContentFilter.sceneryOnly),
        ),
        isNot(contains('Scenery')),
      );
    });
  });

  group('results Selected filter panel', () {
    Widget host({VoidCallback? onChangeFilter}) =>
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ScanScopeCard(
                showScanDetails: false,
                folder: 'Camera',
                range: 'Last 7 days (7 Nov 2026 – 14 Nov 2026)',
                counts: '143 photos scanned · 3 groups',
                category: SettingsCategory.bestMoments,
                settings: const AppSettings(),
                onChangeFilter: onChangeFilter ?? () {},
              ),
            ),
          ),
        );

    testWidgets('is just a collapsed Selected filter row', (tester) async {
      await tester.pumpWidget(host());
      expect(find.text('Selected filter'), findsOneWidget);
      expect(find.text('Change filter'), findsNothing);
      expect(find.text('Scan details'), findsNothing);
      expect(find.text('Which photos to include'), findsNothing);
    });

    testWidgets('opens to the chosen filters and a Change filter button', (
      tester,
    ) async {
      var changed = 0;
      await tester.pumpWidget(host(onChangeFilter: () => changed++));
      await tester.tap(find.text('Selected filter'));
      await tester.pumpAndSettle();
      expect(find.text('Which photos to include'), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.text('This scan'), findsNothing);

      await tester.tap(find.text('Change filter'));
      expect(changed, 1);
    });
  });
}
