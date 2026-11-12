import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/cache/cache_providers.dart';
import 'package:jive/data/download/download_network_policy.dart';
import 'package:jive/data/download/download_providers.dart';
import 'package:jive/data/download/download_task_manager.dart';
import 'package:jive/data/vod_source/vod_source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DiskSpace implements DiskSpaceProvider {
  @override
  Future<int> availableBytes() async => 20 * (1 << 30);
  @override
  Future<int?> platformCacheLimitBytes() async => null;
  @override
  Future<int?> totalCapacityBytes() async => 64 * (1 << 30);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'local tasks and saved selections load without initializing sources',
    () async {
      SharedPreferences.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp(
        'jive-offline-startup-',
      );
      final task = DownloadTask(
        taskId: 'saved',
        sourceId: 'removed',
        sourceVideoId: 'video',
        title: '离线影片',
        playbackLineIdentity: 'line',
        episodeIdentity: 'ep',
        episodeId: '1',
        episodeName: '第1集',
        status: DownloadTaskStatus.paused,
        playbackUrl: 'https://example.com/index.m3u8',
        createdAtMs: 0,
        updatedAtMs: 0,
      );
      await File('${root.path}/$downloadTaskFileName').writeAsString(
        jsonEncode({
          'tasks': [task.toJson()],
        }),
      );
      var sourceLoads = 0;
      final container = ProviderContainer(
        overrides: [
          cacheRootDirectoryProvider.overrideWith((_) async => root),
          diskSpaceProvider.overrideWithValue(_DiskSpace()),
          downloadNetworkAccessProvider.overrideWithValue(
            DownloadNetworkAccess.unavailable,
          ),
          vodSourceRegistryProvider.overrideWith((_) {
            sourceLoads++;
            return Completer<VodSourceRegistry>().future;
          }),
        ],
      );
      try {
        final manager = await container
            .read(downloadManagerProvider.future)
            .timeout(const Duration(seconds: 3));
        expect(manager.tasks.single.taskId, 'saved');
        final selection = await manager.selectionForTask(manager.tasks.single);
        expect(selection?.episode.url, task.playbackUrl);
        expect(sourceLoads, 0);
        final closed = manager.changes.drain<void>();
        container.dispose();
        await closed;
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
  );
}
