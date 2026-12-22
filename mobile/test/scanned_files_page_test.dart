import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart';
import 'package:pictoiq_mobile/features/photos/library/scanned_files_page.dart';

FolderScanPhoto _photo(String name) => FolderScanPhoto(
  uri: 'content://test/$name',
  name: name,
  relativePath: name,
  size: 2048,
  modifiedAt: 1700000000000,
  sha256: 'x',
  visualHash: 0,
  qualityScore: 0,
  qualityNotes: const [],
  previewBytes: null,
);

void main() {
  testWidgets('shows counts, names, group badges and skipped files', (
    tester,
  ) async {
    final a = _photo('a.jpg');
    final b = _photo('b.jpg');
    final c = _photo('c.jpg');
    final scan = FolderScanResult(
      folderUri: 'content://test',
      folderName: 'Camera',
      imagesScanned: 3,
      duplicateGroups: [
        FolderDuplicateGroup(id: 'g', photos: [a, b]),
      ],
      bestShotsScan: false,
      dateRange: FolderDateRange.currentFolder,
      imagesSkipped: 1,
      imageFilesFound: 6,
      imagesOutsideDateRange: 2,
      scannedPhotos: [c, a, b],
      skippedNames: const ['broken.heic'],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ScannedFilesPage(
          scan: scan,
          loadPreview: (_) async => null,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Image files found: 6'), findsOneWidget);
    expect(find.text('Scanned: 3'), findsOneWidget);
    expect(find.text('Left out by the date range: 2'), findsOneWidget);
    expect(find.text('a.jpg'), findsOneWidget);
    expect(find.text('Group 1'), findsNWidgets(2));
    // Skipped files sit behind a button instead of cluttering the screen.
    expect(find.text('broken.heic'), findsNothing);
    await tester.tap(find.text('1 skipped photos · View reason'));
    await tester.pumpAndSettle();
    expect(find.text('broken.heic'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Not grouped (1)'));
    await tester.pump();
    expect(find.text('c.jpg'), findsOneWidget);
    expect(find.text('a.jpg'), findsNothing);
  });

  testWidgets('uses the group numbers of the result screen when given', (
    tester,
  ) async {
    final a = _photo('a.jpg');
    final b = _photo('b.jpg');
    final scan = FolderScanResult(
      folderUri: 'content://test',
      folderName: 'Camera',
      imagesScanned: 2,
      duplicateGroups: [
        FolderDuplicateGroup(id: 'g', photos: [a, b]),
      ],
      bestShotsScan: true,
      dateRange: FolderDateRange.currentFolder,
      imagesSkipped: 0,
      imageFilesFound: 2,
      imagesOutsideDateRange: 0,
      scannedPhotos: [a, b],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ScannedFilesPage(
          scan: scan,
          loadPreview: (_) async => null,
          groupLabels: {a.uri: 'Group 7', b.uri: 'Group 7'},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Group 7'), findsNWidgets(2));
    expect(find.text('Group 1'), findsNothing);
  });

  testWidgets('the why sheet shows the most alike photo and its group', (
    tester,
  ) async {
    final a = _photo('a.jpg');
    final b = _photo('b.jpg');
    final c = _photo('c.jpg');
    final scan = FolderScanResult(
      folderUri: 'content://test',
      folderName: 'Camera',
      imagesScanned: 3,
      duplicateGroups: [
        FolderDuplicateGroup(id: 'g', photos: [a, b]),
      ],
      bestShotsScan: true,
      dateRange: FolderDateRange.currentFolder,
      imagesSkipped: 0,
      imageFilesFound: 3,
      imagesOutsideDateRange: 0,
      scannedPhotos: [a, b, c],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ScannedFilesPage(
          scan: scan,
          loadPreview: (_) async => null,
          whyNotGrouped: (_) => const ['No other photo was similar enough.'],
          closestTo: (_) => a,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();
    expect(find.textContaining('It is in Group 1'), findsOneWidget);
  });

  testWidgets('offers only to save the scan details when a report is given', (
    tester,
  ) async {
    final a = _photo('a.jpg');
    final scan = FolderScanResult(
      folderUri: 'content://test',
      folderName: 'Camera',
      imagesScanned: 1,
      duplicateGroups: const [],
      bestShotsScan: true,
      dateRange: FolderDateRange.currentFolder,
      imagesSkipped: 0,
      imageFilesFound: 1,
      imagesOutsideDateRange: 0,
      scannedPhotos: [a],
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ScannedFilesPage(
          scan: scan,
          loadPreview: (_) async => null,
          buildReport: () => 'report text',
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Copy scan details'), findsNothing);
    expect(find.text('Share scan details'), findsNothing);
    expect(find.text('Save scan details to a file'), findsOneWidget);
  });

  testWidgets('a grouped photo that is not shown explains why', (tester) async {
    final a = _photo('a.jpg');
    final b = _photo('b.jpg');
    final scan = FolderScanResult(
      folderUri: 'content://test',
      folderName: 'Camera',
      imagesScanned: 2,
      duplicateGroups: [
        FolderDuplicateGroup(id: 'g', photos: [a, b]),
      ],
      bestShotsScan: true,
      dateRange: FolderDateRange.currentFolder,
      imagesSkipped: 0,
      imageFilesFound: 2,
      imagesOutsideDateRange: 0,
      scannedPhotos: [a, b],
      skippedNames: const [],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ScannedFilesPage(
          scan: scan,
          loadPreview: (_) async => null,
          whyNotShown: (photo) =>
              photo.name == 'b.jpg' ? 'Not sharp enough to show.' : null,
        ),
      ),
    );
    await tester.pump();

    // Only the hidden photo gets an (i).
    expect(find.byIcon(Icons.info_outline), findsOneWidget);
    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();
    expect(find.text('In Group 1, but not shown'), findsOneWidget);
    expect(find.text('Not sharp enough to show.'), findsOneWidget);
  });

  testWidgets('says how far back the scan reached when photos were over the limit', (
    tester,
  ) async {
    FolderScanPhoto at(String name, DateTime day) => FolderScanPhoto(
      uri: 'content://test/$name',
      name: name,
      relativePath: name,
      size: 2048,
      modifiedAt: day.millisecondsSinceEpoch,
      sha256: name,
      visualHash: 0,
      qualityScore: 0,
      qualityNotes: const [],
      previewBytes: null,
    );
    final newer = at('new.jpg', DateTime(2026, 9, 2, 10));
    final older = at('old.jpg', DateTime(2026, 3, 5, 10));
    final scan = FolderScanResult(
      folderUri: 'content://test',
      folderName: 'Camera',
      imagesScanned: 2,
      duplicateGroups: const [],
      bestShotsScan: false,
      dateRange: FolderDateRange.currentFolder,
      imageFilesFound: 12,
      imagesOverLimit: 10,
      scannedPhotos: [newer, older],
    );
    expect(scan.oldestScannedDate, DateTime(2026, 3, 5, 10));
    await tester.pumpWidget(
      MaterialApp(
        home: ScannedFilesPage(scan: scan, loadPreview: (_) async => null),
      ),
    );
    await tester.pump();
    expect(
      find.text(
        'Not scanned (one scan looks at the newest photos only): 10; '
        'the scan reached back to 5 Mar 2026',
      ),
      findsOneWidget,
    );
  });
}
