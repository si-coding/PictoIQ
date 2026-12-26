import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:pictoiq_mobile/shared/app_background.dart';
import 'package:pictoiq_mobile/shared/app_back_button.dart';
import 'package:pictoiq_mobile/features/photos/duplicates/folder_duplicate_scanner.dart';
import 'package:pictoiq_mobile/features/videos/duplicates/video_duplicates.dart';
import 'package:pictoiq_mobile/core/config/app_colors.dart';
import 'package:pictoiq_mobile/core/config/app_limits.dart';

const _ink = AppColors.ink;
const _green = AppColors.primary;

class ScanConfigurationPage extends StatefulWidget {
  const ScanConfigurationPage({
    super.key,
    required this.title,
    this.icon = Icons.auto_awesome_outlined,
    required this.description,
    required this.isVideo,
    required this.initialDateRange,
    required this.initialCustomRange,
    required this.onDateRangeSelected,
    required this.initialPhotoFolder,
    required this.initialVideoAlbum,
    required this.browsePhotoFolder,
    required this.browseVideoAlbum,
    required this.loadPhotoGallery,
    required this.loadVideoGallery,
    required this.scanEnabled,
    required this.scanLabel,
    required this.onSettings,
    required this.onPrivacy,
    required this.onScan,
    required this.onCancelScan,
    required this.scanProgressRevision,
    required this.scanProgressBuilder,
    this.settingsPanel,
  });

  final String title;

  /// The tool's own icon, shown in the header.
  final IconData icon;
  final String description;
  final bool isVideo;
  final FolderDateRange initialDateRange;
  final DateTimeRange? initialCustomRange;
  /// Applies a choice and returns what ended up selected (the calendar can
  /// turn "Custom dates" into "All dates"), or null if it was cancelled.
  final Future<({FolderDateRange range, DateTimeRange? custom})?> Function(
    FolderDateRange range,
  )
  onDateRangeSelected;
  final FolderSelection? initialPhotoFolder;
  final VideoAlbum? initialVideoAlbum;
  final Future<FolderSelection?> Function() browsePhotoFolder;
  final Future<VideoAlbum?> Function() browseVideoAlbum;
  final Future<List<Uint8List?>> Function(FolderSelection folder)
  loadPhotoGallery;
  final Future<List<VideoPreview>> Function(VideoAlbum album) loadVideoGallery;
  final bool scanEnabled;
  final String scanLabel;
  final VoidCallback onSettings;
  final VoidCallback onPrivacy;
  final Future<bool> Function() onScan;
  final VoidCallback onCancelScan;
  final ValueListenable<int> scanProgressRevision;
  final Widget Function() scanProgressBuilder;

  /// Collapsible panel with this tool's current settings, shown above the
  /// date range so they can be checked and changed before tapping Find.
  final Widget? settingsPanel;

  @override
  State<ScanConfigurationPage> createState() => _ScanConfigurationPageState();
}

class _ScanConfigurationPageState extends State<ScanConfigurationPage>
    with WidgetsBindingObserver {
  late FolderDateRange _dateRange = widget.initialDateRange;
  late DateTimeRange? _customRange = widget.initialCustomRange;
  late FolderSelection? _photoFolder = widget.initialPhotoFolder;
  late VideoAlbum? _videoAlbum = widget.initialVideoAlbum;
  Future<List<Uint8List?>>? _photoGallery;
  Future<List<VideoPreview>>? _videoGallery;
  bool _choosingAlbum = false;
  bool _scanning = false;
  bool _cancelRequested = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshGallery();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Coming back from the camera: show the new photo in the preview too.
  /// (The scan itself always reads the album again when it starts.)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_scanning) {
      setState(_refreshGallery);
    }
  }

  void _refreshGallery() {
    if (widget.isVideo) {
      final album = _videoAlbum;
      _videoGallery = album == null || album.isFolder
          ? null
          : widget.loadVideoGallery(album);
      _photoGallery = null;
    } else {
      final folder = _photoFolder;
      _photoGallery = folder?.albumId == null
          ? null
          : widget.loadPhotoGallery(folder!);
      _videoGallery = null;
    }
  }

  Future<void> _selectDateRange(FolderDateRange range) async {
    final picked = await widget.onDateRangeSelected(range);
    if (!mounted || picked == null) return;
    setState(() {
      _dateRange = picked.range;
      if (picked.range == FolderDateRange.custom) _customRange = picked.custom;
    });
  }

  Future<void> _browse() async {
    if (_choosingAlbum) return;
    setState(() => _choosingAlbum = true);
    try {
      if (widget.isVideo) {
        final chosen = await widget.browseVideoAlbum();
        if (chosen != null && mounted) {
          setState(() {
            _videoAlbum = chosen;
            _refreshGallery();
          });
        }
      } else {
        final chosen = await widget.browsePhotoFolder();
        if (chosen != null && mounted) {
          setState(() {
            _photoFolder = chosen;
            _refreshGallery();
          });
        }
      }
    } finally {
      if (mounted) setState(() => _choosingAlbum = false);
    }
  }

  String get _selectionName => widget.isVideo
      ? _videoAlbum?.name ?? 'Choose a video album or folder'
      : _photoFolder?.name ?? 'Choose an album or folder';

  bool get _hasSelection =>
      widget.isVideo ? _videoAlbum != null : _photoFolder != null;

  Future<void> _startScan() async {
    if (_scanning || !widget.scanEnabled || !_hasSelection) return;
    setState(() {
      _scanning = true;
      _cancelRequested = false;
    });
    var completed = false;
    try {
      completed = await widget.onScan();
    } finally {
      if (mounted) {
        setState(() => _scanning = false);
        // Gallery cleanup and the video tools open their results on top of
        // this screen and wait for them to close. If the person used Home
        // there, this screen is already closing; popping again would close
        // Home itself and leave a blank screen.
        final closing = ModalRoute.of(context)?.isActive == false;
        if (completed && !closing) Navigator.of(context).pop(true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_scanning,
    child: AppScaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: AppBackButton(enabled: !_scanning, arrowOnly: true),
        leadingWidth: appBackButtonWidth,
        actions: [AppHomeButton(enabled: !_scanning)],
        centerTitle: true,
        title: Text(
          widget.title,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            letterSpacing: -.2,
            color: _ink,
          ),
        ),
      ),
      body: IgnorePointer(
        ignoring: _scanning,
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
              sliver: SliverToBoxAdapter(
                child: Text(
                  widget.description,
                  style: const TextStyle(color: Color(0xFF687064), height: 1.4),
                ),
              ),
            ),
            if (widget.settingsPanel != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                sliver: SliverToBoxAdapter(child: widget.settingsPanel),
              ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverToBoxAdapter(child: _dateSection()),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              sliver: SliverToBoxAdapter(child: _albumSection()),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
              sliver: SliverToBoxAdapter(child: _gallery()),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(14, 4, 14, 10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: _scanning
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.tint,
                        borderRadius: BorderRadius.circular(28),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: ValueListenableBuilder<int>(
                          valueListenable: widget.scanProgressRevision,
                          builder: (context, _, _) =>
                              widget.scanProgressBuilder(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextButton.icon(
                      onPressed: _cancelRequested
                          ? null
                          : () {
                              setState(() => _cancelRequested = true);
                              widget.onCancelScan();
                            },
                      icon: const Icon(Icons.close, size: 18),
                      label: Text(
                        _cancelRequested ? 'Stopping…' : 'Cancel scan',
                      ),
                    ),
                  ],
                )
              : FilledButton.icon(
                  onPressed: widget.scanEnabled && _hasSelection
                      ? _startScan
                      : null,
                  icon: Icon(
                    widget.isVideo ? Icons.videocam_outlined : Icons.search,
                  ),
                  label: Text(widget.scanLabel),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(54),
                    backgroundColor: _green,
                    foregroundColor: Colors.white,
                    textStyle: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
        ),
      ),
    ),
  );

  Widget _dateSection() {
    const labels = {
      FolderDateRange.today: 'Today',
      FolderDateRange.week: '7 days',
      FolderDateRange.month: '30 days',
      // "All dates" is chosen on the calendar screen, so it shows here as
      // the selected state of the calendar chip.
      FolderDateRange.custom: 'Custom dates',
    };
    const ranges = [
      FolderDateRange.today,
      FolderDateRange.week,
      FolderDateRange.month,
      FolderDateRange.custom,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _stepHeading('1. Choose a date range', done: true),
        const SizedBox(height: 10),
        Row(
          children: [
            for (final range in ranges)
              Expanded(
                // Every choice stays on one row; the wider "Custom dates"
                // gets more room.
                flex: range == FolderDateRange.custom ? 3 : 2,
                child: Padding(
                  padding: EdgeInsets.only(
                    right: range == FolderDateRange.custom ? 0 : 6,
                  ),
                  child: _dateChip(range, labels[range]!),
                ),
              ),
          ],
        ),
        if (_dateRange == FolderDateRange.currentFolder)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Icon(
                  Icons.all_inclusive,
                  size: 15,
                  color: Color(0xFF687064),
                ),
                SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'All dates: the newest ${AppLimits.scanMaxPhotos} photos in the album are scanned.',
                    style: TextStyle(fontSize: 12, color: Color(0xFF687064)),
                  ),
                ),
              ],
            ),
          ),
        if (_dateRange == FolderDateRange.custom && _customRange != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                const Icon(
                  Icons.calendar_month_outlined,
                  size: 15,
                  color: Color(0xFF687064),
                ),
                const SizedBox(width: 5),
                Text(
                  '${_formatDate(_customRange!.start)} – ${_formatDate(_customRange!.end)}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF687064),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _dateChip(FolderDateRange range, String label) {
    // "All dates" (picked on the calendar) lights up the calendar chip.
    final allDates = _dateRange == FolderDateRange.currentFolder;
    final selected =
        range == _dateRange || (range == FolderDateRange.custom && allDates);
    if (range == FolderDateRange.custom && allDates) label = 'All dates';
    return Material(
      color: selected ? _green : Colors.white,
      shape: StadiumBorder(
        side: BorderSide(color: _green, width: selected ? 0 : 1.2),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _selectDateRange(range),
        child: SizedBox(
          height: 38,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: range == FolderDateRange.custom
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.calendar_month_outlined,
                          size: 15,
                          color: selected ? Colors.white : _ink,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            color: selected ? Colors.white : _ink,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    )
                  : Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: selected ? Colors.white : _ink,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _albumSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _stepHeading('2. Browse your album or folder', done: _hasSelection),
      const SizedBox(height: 10),
      // Until an album is chosen this is the one filled, raised button on the
      // screen, so the eye goes to it; afterwards it becomes a quiet outline
      // with a tick.
      if (_hasSelection)
        OutlinedButton.icon(
          onPressed: _choosingAlbum ? null : _browse,
          icon: const Icon(Icons.check_circle, color: _green),
          label: Text(
            _selectionName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            alignment: Alignment.centerLeft,
            foregroundColor: _ink,
            side: const BorderSide(color: _green),
          ),
        )
      else
        FilledButton.icon(
          onPressed: _choosingAlbum ? null : _browse,
          icon: _choosingAlbum
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.photo_library_outlined),
          label: Text(
            _choosingAlbum ? 'Opening albums…' : _selectionName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            elevation: 4,
            shadowColor: _green,
            backgroundColor: _green,
            foregroundColor: Colors.white,
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
    ],
  );

  /// A step title with a green tick at the right once the step is done.
  Widget _stepHeading(String title, {required bool done}) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
      if (done) const Icon(Icons.check_circle, size: 20, color: _green),
    ],
  );

  Widget _gallery() {
    if (!_hasSelection) {
      return _galleryPlaceholder(
        icon: Icons.collections_outlined,
        message: 'Your album preview will appear here.',
      );
    }
    if (widget.isVideo) {
      if (_videoAlbum?.isFolder ?? true) {
        return _galleryPlaceholder(
          icon: Icons.folder_open_outlined,
          message: 'Folder selected. Videos will be checked when you scan.',
        );
      }
      return FutureBuilder<List<VideoPreview>>(
        future: _videoGallery,
        builder: (context, snapshot) => _galleryGrid(
          thumbnails: [
            for (final video in snapshot.data ?? const <VideoPreview>[])
              video.thumbnail,
          ],
          loading: snapshot.connectionState == ConnectionState.waiting,
          failed: snapshot.hasError,
          emptyMessage: 'No video previews are available for this album.',
        ),
      );
    }

    if (_photoFolder?.albumId == null) {
      return _galleryPlaceholder(
        icon: Icons.folder_open_outlined,
        message: 'Folder selected. Photos will be checked when you scan.',
      );
    }
    return FutureBuilder<List<Uint8List?>>(
      future: _photoGallery,
      builder: (context, snapshot) => _galleryGrid(
        thumbnails: snapshot.data ?? const <Uint8List?>[],
        loading: snapshot.connectionState == ConnectionState.waiting,
        failed: snapshot.hasError,
        emptyMessage: 'No photo previews are available for this album.',
      ),
    );
  }

  Widget _galleryGrid({
    required List<Uint8List?> thumbnails,
    required bool loading,
    required bool failed,
    required String emptyMessage,
  }) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.all(28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (failed || thumbnails.isEmpty) {
      return _galleryPlaceholder(
        icon: Icons.photo_outlined,
        message: failed ? 'Album preview could not be loaded.' : emptyMessage,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '3. Album preview · ${thumbnails.length} recent item${thumbnails.length == 1 ? '' : 's'}',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: thumbnails.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: 6,
            mainAxisSpacing: 6,
          ),
          itemBuilder: (context, index) {
            final image = thumbnails[index];
            return ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: image == null
                  ? const ColoredBox(
                      color: Color(0xFFE6E8E0),
                      child: Icon(Icons.image_not_supported_outlined),
                    )
                  : Image.memory(image, fit: BoxFit.cover),
            );
          },
        ),
      ],
    );
  }

  Widget _galleryPlaceholder({
    required IconData icon,
    required String message,
  }) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    decoration: BoxDecoration(
      color: AppColors.tint,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      children: [
        Icon(icon, size: 30, color: _green),
        const SizedBox(height: 8),
        Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xFF687064)),
        ),
      ],
    ),
  );

  String _formatDate(DateTime date) => '${date.day}/${date.month}/${date.year}';
}
