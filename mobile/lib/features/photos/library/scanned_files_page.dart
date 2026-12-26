import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pictoiq_mobile/shared/zoomable_photo.dart';
import 'package:path_provider/path_provider.dart';

import 'package:pictoiq_mobile/shared/app_background.dart';
import 'package:pictoiq_mobile/shared/app_back_button.dart';
import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart';
import 'package:pictoiq_mobile/core/config/app_colors.dart';

enum _Show { all, grouped, single }

/// Shows every photo a scan looked at, as thumbnails, plus the counts behind
/// the result, so a person can check the scan found what they expected.
class ScannedFilesPage extends StatefulWidget {
  const ScannedFilesPage({
    super.key,
    required this.scan,
    required this.loadPreview,
    this.loadLarge,
    this.groupLabels,
    this.whyNotGrouped,
    this.whyNotShown,
    this.closestTo,
    this.buildReport,
  });

  /// A plain-text account of the scan for a person to copy and send when
  /// something was not grouped as expected. When null there is no button.
  final String Function()? buildReport;

  /// The most alike photo for [whyNotGrouped]'s note, shown as a thumbnail
  /// with its group, so it can be found even when the list is filtered.
  final FolderScanPhoto? Function(FolderScanPhoto photo)? closestTo;

  /// Plain-language reasons a photo is not in any group (main reason first).
  /// When given, photos that are not grouped show an (i) button.
  final List<String> Function(FolderScanPhoto photo)? whyNotGrouped;

  /// For a photo that is in a group but is not one of the photos the result
  /// shows (for example a moment photo that is too soft to be shown): the
  /// reason, or null when nothing is hidden. Such photos get an (i) button.
  final String? Function(FolderScanPhoto photo)? whyNotShown;

  final FolderScanResult scan;

  /// Badge text per photo ("Group 3") as the result screen shows it. When
  /// null the groups are numbered in scan order.
  final Map<String, String>? groupLabels;

  /// Loads a thumbnail for photos that were scanned without keeping one
  /// (exact-duplicate scans keep previews only for duplicates).
  final Future<Uint8List?> Function(String uri) loadPreview;

  /// Loads a sharper picture for the enlarged view; the preview shows first.
  final Future<Uint8List?> Function(String uri)? loadLarge;

  @override
  State<ScannedFilesPage> createState() => _ScannedFilesPageState();
}

class _ScannedFilesPageState extends State<ScannedFilesPage> {
  _Show _show = _Show.all;
  final Map<String, Future<Uint8List?>> _previews = {};

  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  late final Map<String, String> _groupNumber =
      widget.groupLabels ??
      {
        for (var i = 0; i < widget.scan.duplicateGroups.length; i++)
          for (final photo in widget.scan.duplicateGroups[i].photos)
            photo.uri: 'Group ${i + 1}',
      };

  late final List<FolderScanPhoto> _photos = [...widget.scan.scannedPhotos]
    ..sort((a, b) {
      // Newest first.
      int when(FolderScanPhoto p) => p.capturedAt > 0 ? p.capturedAt : p.modifiedAt;
      final byDate = when(b).compareTo(when(a));
      return byDate != 0 ? byDate : a.relativePath.compareTo(b.relativePath);
    });

  List<FolderScanPhoto> get _visible => [
    for (final photo in _photos)
      if (switch (_show) {
        _Show.all => true,
        _Show.grouped => _groupNumber.containsKey(photo.uri),
        _Show.single => !_groupNumber.containsKey(photo.uri),
      })
        photo,
  ];

  Future<Uint8List?> _preview(FolderScanPhoto photo) {
    final ready = photo.previewBytes;
    return _previews.putIfAbsent(
      photo.uri,
      () => ready != null ? Future.value(ready) : widget.loadPreview(photo.uri),
    );
  }

  String _date(int millis) {
    if (millis <= 0) return 'unknown date';
    final d = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _enlarge(FolderScanPhoto photo) async {
    final bytes = await _preview(photo);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                photo.relativePath,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(
                '${_date(photo.modifiedAt)} · ${(photo.size / 1024).round()} KB'
                '${_groupNumber[photo.uri] == null ? '' : ' · in ${_groupNumber[photo.uri]}'}',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              if (bytes == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Icon(Icons.image_not_supported_outlined)),
                )
              else
                SizedBox(
                  height: MediaQuery.sizeOf(dialogContext).height * .6,
                  child: ZoomablePhoto(
                    bytes: bytes,
                    loadLarge: widget.loadLarge == null
                        ? null
                        : () => widget.loadLarge!(photo.uri),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_groupNumber[photo.uri] == null &&
                      widget.whyNotGrouped != null)
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        _showWhy(photo);
                      },
                      icon: const Icon(Icons.info_outline, size: 18),
                      label: const Text('Why not grouped?'),
                    ),
                  if (_groupNumber[photo.uri] != null &&
                      widget.whyNotShown?.call(photo) != null)
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        _showWhy(photo);
                      },
                      icon: const Icon(Icons.info_outline, size: 18),
                      label: const Text('Why not shown?'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _two(int n) => n.toString().padLeft(2, '0');

  /// "2026-12-08 09:41:07" in the phone's time, for the report and file name.
  String _stamp(DateTime t) =>
      '${t.year}-${_two(t.month)}-${_two(t.day)} '
      '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

  /// The report with the time it was made on the first line, so several
  /// copies of the same scan can be told apart.
  String _reportText(DateTime now) =>
      'Scan details made at ${_stamp(now)}\n${widget.buildReport!()}';

  /// Saves the report as a text file in the app's own folder. The snackbar gives the
  /// full path, so it can be copied off with `adb pull` or a file browser.
  Future<void> _saveReport() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final folder =
          await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      final now = DateTime.now();
      final name =
          'pictoiq-scan-details-${now.year}${_two(now.month)}${_two(now.day)}'
          '-${_two(now.hour)}${_two(now.minute)}${_two(now.second)}.txt';
      final file = File('${folder.path}/$name');
      await file.writeAsString(_reportText(now));
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 12),
          content: Text('Saved to ${file.path}'),
        ),
      );
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not save the scan details.')),
      );
    }
  }

  void _showWhy(FolderScanPhoto photo) {
    final hidden = _groupNumber[photo.uri] == null
        ? null
        : widget.whyNotShown?.call(photo);
    final reasons = hidden != null
        ? [hidden]
        : widget.whyNotGrouped?.call(photo) ?? const <String>[];
    final closest = widget.closestTo?.call(photo);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                hidden != null
                    ? 'In ${_groupNumber[photo.uri]}, but not shown'
                    : 'Why this photo is not grouped',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                photo.relativePath,
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              if (reasons.isEmpty)
                const Text('No reason was recorded for this photo.')
              else
                for (final reason in reasons)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(reason, style: const TextStyle(fontSize: 14)),
                  ),
              if (closest != null) ...[
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => _enlarge(closest),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 72,
                        height: 72,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: FutureBuilder<Uint8List?>(
                            future: _preview(closest),
                            builder: (context, snapshot) {
                              final bytes = snapshot.data;
                              return bytes == null
                                  ? const ColoredBox(
                                      color: Color(0xFFF0F1EC),
                                      child: Icon(Icons.image_outlined),
                                    )
                                  : Image.memory(bytes, fit: BoxFit.cover);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _groupNumber[closest.uri] == null
                              ? 'This is the most alike photo. It is not grouped either. Tap to enlarge.'
                              : 'This is the most alike photo. It is in ${_groupNumber[closest.uri]}, which is hidden when you view only photos that are not grouped. Tap to enlarge.',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                'Nothing is deleted or changed. This only explains what the scan did.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSkipped() {
    final names = widget.scan.skippedNames;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .6,
        maxChildSize: .9,
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            const Text(
              'Why photos were skipped',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            const Text(
              'These files could not be read or are not an image PictoIQ can '
              'open, for example a damaged file, a format Android cannot '
              'decode, or a file that is too large. They are never grouped '
              'or deleted.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            if (names.isEmpty)
              const Text('No file names were recorded.')
            else
              for (final name in names)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(name, style: const TextStyle(fontSize: 12)),
                ),
          ],
        ),
      ),
    );
  }

  Widget _tile(FolderScanPhoto photo) {
    final group = _groupNumber[photo.uri];
    return InkWell(
      onTap: () => _enlarge(photo),
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: FutureBuilder<Uint8List?>(
                    future: _preview(photo),
                    builder: (context, snapshot) {
                      final bytes = snapshot.data;
                      if (bytes != null) {
                        return Image.memory(
                          bytes,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const ColoredBox(
                            color: Color(0xFFF0F1EC),
                            child: Icon(Icons.broken_image_outlined),
                          ),
                        );
                      }
                      return ColoredBox(
                        color: const Color(0xFFF0F1EC),
                        child: Center(
                          child: snapshot.connectionState ==
                                  ConnectionState.done
                              ? const Icon(Icons.image_not_supported_outlined)
                              : const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                        ),
                      );
                    },
                  ),
                ),
                if ((group == null && widget.whyNotGrouped != null) ||
                    (group != null && widget.whyNotShown?.call(photo) != null))
                  Positioned(
                    right: 2,
                    bottom: 2,
                    child: Material(
                      color: Colors.white70,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _showWhy(photo),
                        child: const Padding(
                          padding: EdgeInsets.all(5),
                          child: Icon(
                            Icons.info_outline,
                            size: 18,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (group != null)
                  Positioned(
                    left: 4,
                    top: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        group,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 3),
          Text(
            photo.relativePath,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scan = widget.scan;
    final visible = _visible;
    final groupedCount = _photos
        .where((photo) => _groupNumber.containsKey(photo.uri))
        .length;
    final lines = [
      'Folder: ${scan.folderName} · ${scan.rangeDescription}',
      'Image files found: ${scan.imageFilesFound}',
      'Scanned: ${scan.imagesScanned}',
      'Left out by the date range: ${scan.imagesOutsideDateRange}',
      if (scan.imagesOverLimit > 0)
        'Not scanned (one scan looks at the newest photos only): ${scan.imagesOverLimit}'
            '${scan.oldestScannedDate == null ? '' : '; the scan reached back to ${_reachDate(scan.oldestScannedDate!)}'}',
      'Skipped (unreadable or unsupported): ${scan.imagesSkipped}',
    ];
    return AppScaffold(
      appBar: AppBar(
        leading: const AppBackButton(arrowOnly: true),
        leadingWidth: appBackButtonWidth,
        actions: const [AppHomeButton()],
        title: const Text('Scanned files'),
      ),
      body: Scrollbar(
        controller: _scroll,
        interactive: true,
        thumbVisibility: true,
        child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            sliver: SliverToBoxAdapter(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFEEF3E8),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in lines)
                      Text(line, style: const TextStyle(fontSize: 12)),
                    if (widget.buildReport != null)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton.icon(
                            onPressed: _saveReport,
                            icon: const Icon(Icons.save_alt_outlined, size: 16),
                            label: const Text('Save scan details to a file'),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            sliver: SliverToBoxAdapter(
              child: Wrap(
                spacing: 6,
                children: [
                  ChoiceChip(
                    label: Text('All (${_photos.length})'),
                    selected: _show == _Show.all,
                    onSelected: (_) => setState(() => _show = _Show.all),
                  ),
                  ChoiceChip(
                    label: Text('In groups ($groupedCount)'),
                    selected: _show == _Show.grouped,
                    onSelected: (_) => setState(() => _show = _Show.grouped),
                  ),
                  ChoiceChip(
                    label: Text('Not grouped (${_photos.length - groupedCount})'),
                    selected: _show == _Show.single,
                    onSelected: (_) => setState(() => _show = _Show.single),
                  ),
                ],
              ),
            ),
          ),
          if (visible.isEmpty)
            const SliverPadding(
              padding: EdgeInsets.all(16),
              sliver: SliverToBoxAdapter(child: Text('No photos to show.')),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverGrid.builder(
                itemCount: visible.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                  childAspectRatio: .8,
                ),
                itemBuilder: (context, index) => _tile(visible[index]),
              ),
            ),
          if (scan.imagesSkipped > 0 || scan.skippedNames.isNotEmpty)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                24 + MediaQuery.viewPaddingOf(context).bottom,
              ),
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _showSkipped,
                    icon: const Icon(Icons.info_outline, size: 18),
                    label: Text(
                      '${scan.imagesSkipped > 0 ? scan.imagesSkipped : scan.skippedNames.length} '
                      'skipped photos · View reason',
                    ),
                  ),
                ),
              ),
            ),
        ],
        ),
      ),
    );
  }
}

String _reachDate(DateTime date) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${date.day} ${months[date.month - 1]} ${date.year}';
}
