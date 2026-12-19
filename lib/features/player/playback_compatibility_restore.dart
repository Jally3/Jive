import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/download/download_providers.dart';
import '../../data/playback/playback_compatibility.dart';
import '../../data/video_repository.dart';
import '../../data/vod_source/vod_source_registry.dart';
import '../../domain/playback_selection.dart';
import '../../domain/video.dart';
import '../../shared/app_toast.dart';
import 'compatibility_resume.dart';
import 'player_page.dart';

class PlaybackCompatibilityRestore extends ConsumerStatefulWidget {
  const PlaybackCompatibilityRestore({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<PlaybackCompatibilityRestore> createState() =>
      _PlaybackCompatibilityRestoreState();
}

class _PlaybackCompatibilityRestoreState
    extends ConsumerState<PlaybackCompatibilityRestore> {
  late final PlaybackRestoreGate _gate;
  late final Completer<void> _ticket;
  @override
  void initState() {
    super.initState();
    _gate = ref.read(playbackRestoreGateProvider);
    _ticket = _gate.begin();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_restore()));
  }

  Future<void> _restore() async {
    DialogRoute<void>? loader;
    NavigatorState? navigator;
    try {
      final saved = await ref
          .read(playbackCompatibilityServiceProvider)
          .takeResume();
      if (saved == null || !mounted) {
        return;
      }
      navigator = Navigator.of(context);
      loader = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
      unawaited(navigator.push(loader));
      late final Video video;
      final PlaybackSelection? selection;
      if (saved.offlineOnly) {
        final manager = await ref.read(downloadManagerProvider.future);
        final task = downloadForCompatibilityResume(saved, manager.tasks);
        selection = task == null ? null : await manager.selectionForTask(task);
        video = Video(
          id: saved.sourceVideoId,
          sourceId: saved.sourceId,
          title: saved.title,
          episodes: selection == null ? const [] : [selection.episode],
        );
      } else {
        final registry = await ref.read(vodSourceRegistryProvider.future);
        final source = registry.findById(saved.sourceId);
        if (source == null || !source.enabled) {
          throw StateError('source unavailable');
        }
        final repository = ref.read(videoRepositoryProvider);
        final original = Video(
          id: saved.sourceVideoId,
          sourceId: saved.sourceId,
          title: saved.title,
        );
        final response = await repository.resolvePlayback(
          source,
          original.ref,
          forceRefresh: true,
        );
        video = repository.checkedVideo(
          source,
          original,
          response,
          fromListing: true,
        );
        selection = selectionForCompatibilityResume(saved, video);
      }
      if (!mounted) return;
      if (loader.isActive) navigator.removeRoute(loader);
      loader = null;
      final restoredSelection = selection;
      if (restoredSelection == null) throw StateError('episode unavailable');
      await PlayerPage(
        video: video,
        episode: restoredSelection.episode,
        selection: restoredSelection,
        resumePosition: Duration(milliseconds: saved.positionMs),
        offlineOnly: saved.offlineOnly,
        rememberSource: false,
      ).open(context);
    } catch (_) {
      if (!mounted) return;
      if (loader?.isActive == true) navigator?.removeRoute(loader!);
      showAppToast(context, '未能恢复原剧集，请从观看记录或详情页重新选择');
    } finally {
      _gate.finish(_ticket);
    }
  }

  @override
  void dispose() {
    _gate.finish(_ticket);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
