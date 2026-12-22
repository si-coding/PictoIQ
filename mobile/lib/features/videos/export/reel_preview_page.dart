import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// Shows the finished reel so it can be watched before it leaves the app.
/// The close button (top left) goes back to the editor, where anything can
/// still be changed; Share and Save are at the bottom. Nothing is edited here.
class ReelPreviewPage extends StatefulWidget {
  const ReelPreviewPage({
    super.key,
    required this.reelPath,
    required this.hasAudio,
    required this.onShare,
    required this.onSave,
  });

  final String reelPath;

  /// False when the reel has no sound: the preview is then muted and has no
  /// speaker button.
  final bool hasAudio;

  final Future<void> Function() onShare;

  /// Copies the reel to the phone's gallery and returns a short message for
  /// the person (such as where it was saved). Throws when it could not.
  final Future<String> Function() onSave;

  @override
  State<ReelPreviewPage> createState() => _ReelPreviewPageState();
}

class _ReelPreviewPageState extends State<ReelPreviewPage> {
  VideoPlayerController? _controller;
  bool _failed = false;
  bool _muted = false;
  bool _saving = false;
  bool _saved = false;
  bool _sharing = false;

  @override
  void initState() {
    super.initState();
    _muted = !widget.hasAudio;
    unawaited(_start());
  }

  Future<void> _start() async {
    VideoPlayerController? controller;
    try {
      controller = VideoPlayerController.file(File(widget.reelPath));
      await controller.initialize();
      await controller.setLooping(true);
      await controller.setVolume(_muted ? 0 : 1);
      if (!mounted) {
        unawaited(_disposeQuietly(controller));
        return;
      }
      await controller.play();
      setState(() => _controller = controller);
    } catch (error) {
      debugPrint('Reel preview could not be played: ${error.runtimeType}');
      // Show the message first: closing a player that never started can be
      // slow or never finish, and must not keep the spinner on screen.
      if (mounted) setState(() => _failed = true);
      unawaited(_disposeQuietly(controller));
    }
  }

  Future<void> _disposeQuietly(VideoPlayerController? controller) async {
    try {
      await controller?.dispose();
    } catch (error) {
      debugPrint('Closing the reel player failed: ${error.runtimeType}');
    }
  }

  @override
  void dispose() {
    unawaited(_disposeQuietly(_controller));
    super.dispose();
  }

  void _togglePlay() {
    final controller = _controller;
    if (controller == null) return;
    controller.value.isPlaying ? controller.pause() : controller.play();
  }

  void _toggleMute() {
    final controller = _controller;
    setState(() => _muted = !_muted);
    unawaited(controller?.setVolume(_muted ? 0 : 1));
  }

  Future<void> _share() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    // The share sheet covers the preview; keep the sound off meanwhile.
    final wasPlaying = _controller?.value.isPlaying ?? false;
    await _controller?.pause();
    try {
      await widget.onShare();
    } catch (error) {
      debugPrint('Sharing the reel failed: ${error.runtimeType}');
      _say('Could not share the reel.');
    } finally {
      if (mounted) {
        setState(() => _sharing = false);
        if (wasPlaying) unawaited(_controller?.play());
      }
    }
  }

  Future<void> _save() async {
    if (_saving || _saved) return;
    setState(() => _saving = true);
    try {
      final message = await widget.onSave();
      if (!mounted) return;
      setState(() => _saved = true);
      _say(message);
    } catch (error) {
      debugPrint('Saving the reel failed: ${error.runtimeType}');
      _say('Could not save the reel to this phone.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          // Above the Save and Share buttons, so they stay in reach.
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 100),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: kToolbarHeight,
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Close',
                    color: Colors.white,
                    iconSize: 28,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close),
                  ),
                  const Expanded(
                    child: Text(
                      'Your reel',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  // Same width as the close button, so the title stays centred.
                  SizedBox(
                    width: 48,
                    child: widget.hasAudio && controller != null
                        ? IconButton(
                            tooltip: _muted ? 'Sound on' : 'Mute',
                            color: Colors.white,
                            onPressed: _toggleMute,
                            icon: Icon(
                              _muted ? Icons.volume_off : Icons.volume_up,
                            ),
                          )
                        : null,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: _failed
                    ? const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          'The reel is ready, but it cannot be played here. '
                          'You can still share or save it.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70),
                        ),
                      )
                    : controller == null
                    ? const CircularProgressIndicator()
                    : GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _togglePlay,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            AspectRatio(
                              aspectRatio: controller.value.aspectRatio == 0
                                  ? 9 / 16
                                  : controller.value.aspectRatio,
                              child: VideoPlayer(controller),
                            ),
                            ValueListenableBuilder<VideoPlayerValue>(
                              valueListenable: controller,
                              builder: (context, value, _) => AnimatedOpacity(
                                opacity: value.isPlaying ? 0 : 1,
                                duration: const Duration(milliseconds: 150),
                                child: IgnorePointer(
                                  ignoring: value.isPlaying,
                                  child: IconButton.filled(
                                    tooltip: 'Play',
                                    iconSize: 44,
                                    style: IconButton.styleFrom(
                                      backgroundColor: Colors.black54,
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: _togglePlay,
                                    icon: const Icon(Icons.play_arrow),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
            if (controller != null)
              ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: controller,
                builder: (context, value, _) => IconButton(
                  tooltip: value.isPlaying ? 'Pause' : 'Play',
                  color: Colors.white,
                  iconSize: 40,
                  onPressed: _togglePlay,
                  icon: Icon(
                    value.isPlaying
                        ? Icons.pause_circle_outline
                        : Icons.play_circle_outline,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _saving || _saved ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              _saved ? Icons.check : Icons.download_outlined,
                            ),
                      label: Text(_saved ? 'Saved' : 'Save'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        disabledForegroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white54),
                        minimumSize: const Size.fromHeight(50),
                        shape: const StadiumBorder(),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _sharing ? null : _share,
                      icon: const Icon(Icons.ios_share_outlined),
                      label: const Text('Share'),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF2E7D5B),
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(50),
                        shape: const StadiumBorder(),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
