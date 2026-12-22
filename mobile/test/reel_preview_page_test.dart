import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/features/videos/export/reel_preview_page.dart';

void main() {
  Future<void> open(
    WidgetTester tester, {
    bool hasAudio = true,
    Future<void> Function()? onShare,
    Future<String> Function()? onSave,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => ReelPreviewPage(
                  reelPath: '/missing/reel.mp4',
                  hasAudio: hasAudio,
                  onShare: onShare ?? () async {},
                  onSave: onSave ?? () async => 'Saved to Movies/PictoIQ.',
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

  testWidgets('the close button at the top left goes back to the editor', (
    tester,
  ) async {
    await open(tester);
    final close = tester.getCenter(find.byTooltip('Close'));
    expect(close.dx, lessThan(100));
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(find.text('Your reel'), findsNothing);
  });

  testWidgets('Share and Save are at the bottom and call their actions', (
    tester,
  ) async {
    var shared = 0;
    var saved = 0;
    await open(
      tester,
      onShare: () async => shared++,
      onSave: () async {
        saved++;
        return 'Saved to Movies/PictoIQ.';
      },
    );
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(shared, 1);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, 1);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Saved to Movies/PictoIQ.'), findsOneWidget);
    // Saving twice would make a second copy: the button is switched off.
    await tester.tap(find.text('Saved'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(saved, 1);
  });

  testWidgets('a failed save says so and can be tried again', (tester) async {
    var attempts = 0;
    await open(
      tester,
      onSave: () async {
        attempts++;
        throw StateError('no space');
      },
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Could not save the reel to this phone.'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
  });

  testWidgets('a reel that cannot be played can still be shared or saved', (
    tester,
  ) async {
    await open(tester);
    expect(find.textContaining('cannot be played here'), findsOneWidget);
    expect(find.text('Share'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
  });

  testWidgets('no speaker button when the reel has no sound', (tester) async {
    await open(tester, hasAudio: false);
    expect(find.byIcon(Icons.volume_off), findsNothing);
    expect(find.byIcon(Icons.volume_up), findsNothing);
  });
}
