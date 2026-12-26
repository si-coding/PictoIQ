import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/features/photos/library/date_range_page.dart';

void main() {
  Future<void> open(
    WidgetTester tester,
    ValueSetter<DateRangeChoice?> done,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => done(
              await Navigator.of(context).push<DateRangeChoice>(
                MaterialPageRoute(
                  builder: (_) => DateRangePage(
                    firstDate: DateTime(2026, 1, 1),
                    lastDate: DateTime(2026, 11, 20),
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('Close is at the top left; Apply and All dates at the bottom', (
    tester,
  ) async {
    await open(tester, (_) {});
    final apply = tester.getCenter(find.text('Apply'));
    final all = tester.getCenter(find.textContaining('All dates'));
    expect(find.byIcon(Icons.check), findsOneWidget);
    final close = tester.getCenter(find.byTooltip('Close'));
    expect(close.dx, lessThan(100));
    expect(close.dy, lessThan(100));
    expect(all.dy, greaterThan(apply.dy - 100));
    expect(apply.dy, greaterThan(close.dy + 300));
    expect(all.dy, lessThan(apply.dy));
  });

  testWidgets('picks a from and to date', (tester) async {
    DateRangeChoice? picked;
    await open(tester, (choice) => picked = choice);
    // Apply is disabled until a day is chosen.
    expect(
      tester.widget<FilledButton>(find.bySubtype<FilledButton>()).onPressed,
      isNull,
    );
    await tester.tap(find.text('10').first);
    await tester.pump();
    await tester.tap(find.text('15').first);
    await tester.pump();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(picked, isNotNull);
    expect(picked!.isAll, isFalse);
    expect(picked!.range!.end.difference(picked!.range!.start).inDays, 5);
  });

  testWidgets('All dates returns the no-limit choice', (tester) async {
    DateRangeChoice? picked;
    await open(tester, (choice) => picked = choice);
    await tester.tap(find.textContaining('All dates'));
    await tester.pumpAndSettle();
    expect(picked, isNotNull);
    expect(picked!.isAll, isTrue);
    expect(picked!.range, isNull);
  });

  testWidgets('Close returns nothing', (tester) async {
    DateRangeChoice? picked = const DateRangeChoice.all();
    await open(tester, (choice) => picked = choice);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(picked, isNull);
  });

  testWidgets('offers to continue with the photos older than the last scan', (
    tester,
  ) async {
    DateRangeChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => choice =
                await Navigator.of(context).push<DateRangeChoice>(
                  MaterialPageRoute(
                    builder: (_) => DateRangePage(
                      firstDate: DateTime(2026, 1, 1),
                      lastDate: DateTime(2026, 11, 20),
                      continueBefore: DateTime(2026, 8, 14),
                    ),
                  ),
                ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      find.text('Continue with older photos (up to 14 Aug 2026)'),
      findsOneWidget,
    );
    await tester.tap(find.textContaining('Continue with older photos'));
    await tester.pumpAndSettle();
    expect(choice!.range!.start, DateTime(2026, 1, 1));
    expect(choice!.range!.end, DateTime(2026, 8, 14));
  });

  testWidgets('no continue button without a previous scan', (tester) async {
    await open(tester, (_) {});
    expect(find.textContaining('Continue with older photos'), findsNothing);
  });
}
