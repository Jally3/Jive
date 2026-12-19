import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:jive/data/cache/cache_index.dart';
import 'package:jive/data/cache/cache_manager.dart';
import 'package:jive/data/download/download_task_store.dart';

class _FakeDiskSpace implements DiskSpaceProvider {
  _FakeDiskSpace(this._available, {this.total});

  final int _available;
  int? total;
  int? platformLimit;

  @override
  Future<int> availableBytes() async => _available;

  @override
  Future<int?> platformCacheLimitBytes() async => platformLimit;

  @override
  Future<int?> totalCapacityBytes() async => total;
}

class _FailingDeleteStore extends CacheIndexStore {
  _FailingDeleteStore(super.root);

  int failedDeletesRemaining = 0;

  @override
  Future<void> deleteEntryDir(
    String contentKeyHash,
    String revisionKeyHash,
  ) async {
    if (failedDeletesRemaining > 0) {
      failedDeletesRemaining--;
      throw const FileSystemException('temporary deletion failure');
    }
    await super.deleteEntryDir(contentKeyHash, revisionKeyHash);
  }
}

const _gb = 1 << 30;
const _mb = 1 << 20;

CacheEntry entry(
  String tag, {
  CacheEntryStatus status = CacheEntryStatus.partial,
}) => CacheEntry(
  contentKeyVersion: 1,
  contentKeyHash: 'ck$tag',
  revisionKeyHash: 'rk$tag',
  manifestFingerprint: 'fp$tag',
  sourceId: 's',
  sourceVideoId: 'v',
  title: '影片$tag',
  playbackLineIdentity: 'line$tag',
  playbackLineName: '线路1',
  episodeIdentity: 'ep$tag',
  episodeId: '1',
  episodeName: '正片',
  status: status,
  createdAtMs: 0,
  updatedAtMs: 0,
  lastAccessMs: 0,
);

void main() {
  late Directory tempDir;
  late CacheIndexStore store;
  late _FakeDiskSpace disk;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('jive_cache_manager_test');
    store = CacheIndexStore(tempDir);
    disk = _FakeDiskSpace(20 * _gb, total: 64 * _gb);
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('computeEffectiveQuota', () {
    test('uses available space minus safety reserve without a fixed cap', () {
      expect(
        computeEffectiveQuota(availableBytes: 20 * _gb, jiveCacheBytes: 0),
        20 * _gb,
      );
      expect(
        computeEffectiveQuota(availableBytes: 100 * _gb, jiveCacheBytes: 0),
        100 * _gb,
      );
      expect(
        computeEffectiveQuota(availableBytes: 2 * _gb, jiveCacheBytes: 0),
        2 * _gb,
      );
    });

    test('respects system safety reserve', () {
      final quota = computeEffectiveQuota(
        availableBytes: 4 * _gb,
        jiveCacheBytes: 0,
        totalCapacity: 64 * _gb,
      );
      expect(quota, 4 * _gb - (64 * _gb * 5) ~/ 100);
      final zero = computeEffectiveQuota(
        availableBytes: 2 * _gb,
        jiveCacheBytes: 0,
        totalCapacity: 64 * _gb,
      );
      expect(zero, 0);
    });

    test('does not apply temporary platform cache quota', () {
      final quota = computeEffectiveQuota(
        availableBytes: 20 * _gb,
        jiveCacheBytes: 0,
        totalCapacity: 64 * _gb,
        platformCacheLimit: 500 * _mb,
      );
      expect(quota, 20 * _gb - (64 * _gb * 5) ~/ 100);
    });

    test('counts existing cache toward manageable space', () {
      final withCache = computeEffectiveQuota(
        availableBytes: 20 * _gb,
        jiveCacheBytes: 1 * _gb,
        totalCapacity: 64 * _gb,
      );
      final withoutCache = computeEffectiveQuota(
        availableBytes: 20 * _gb,
        jiveCacheBytes: 0,
        totalCapacity: 64 * _gb,
      );
      expect(withCache, greaterThan(withoutCache));
    });
  });

  group('CacheManager', () {
    test('initialize restores entries from state files', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      await manager.upsertEntry(entry('1'));
      final restored = CacheManager(store: store, diskSpace: disk);
      await restored.initialize();
      expect(restored.stats().then((s) => s.entryCount), completion(1));
    });

    test(
      'upgrade repairs legacy download protection before TTL cleanup',
      () async {
        final old = DateTime.now()
            .subtract(const Duration(days: 30))
            .millisecondsSinceEpoch;
        final legacy = entry('legacy').copyWith(lastAccessMs: old);
        await store.saveState(RevisionState.fromEntry(legacy));
        await File('${tempDir.path}/$downloadTaskFileName').writeAsString(
          jsonEncode({
            'schemaVersion': 1,
            'tasks': [
              {
                'status': 'completed',
                'contentKeyHash': legacy.contentKeyHash,
                'revisionKeyHash': legacy.revisionKeyHash,
              },
            ],
          }),
          flush: true,
        );

        final protectedKeys = await loadProtectedDownloadEntryKeys(tempDir);
        final manager = CacheManager(
          store: store,
          diskSpace: disk,
          maxAge: const Duration(hours: 1),
        );
        await manager.initialize(protectedDownloadEntryKeys: protectedKeys);

        final restored = await manager.getEntry(legacy.key);
        expect(restored, isNotNull);
        expect(restored!.downloadOrigin, isTrue);
        expect(
          await manager.deletePlaybackEntry(legacy.key),
          DeleteResult.blocked,
        );
        expect(await manager.clearPlaybackCache(), isNotNull);
        expect(await manager.getEntry(legacy.key), isNotNull);
      },
    );

    test('reserve then commit accumulates bytes and completeness', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final created = await manager.upsertEntry(entry('1'));
      await manager.setExpectations(created.key, 2);

      final lease = await manager.reserve(created.key, 400 * _mb);
      expect(lease, isNotNull);
      await lease!.commitResource(
        resourceId: '0000',
        size: 400 * _mb,
        ext: 'ts',
      );
      final stats = await manager.stats();
      expect(stats.completeBytes, 400 * _mb);
      expect(stats.usedBytes, 400 * _mb);
      expect(stats.entries.single.offlinePlayable, isFalse);

      final secondLease = await manager.reserve(created.key, 300 * _mb);
      await secondLease?.commitResource(
        resourceId: '0001',
        size: 300 * _mb,
        ext: 'ts',
      );
      final after = await manager.stats();
      expect(after.entries.single.offlinePlayable, isTrue);
      expect(after.entries.single.status, CacheEntryStatus.complete);
      expect(after.reservedBytes, 0);
    });

    test('explicit entries stay offline-ineligible until finalized', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final created = await manager.upsertEntry(entry('explicit'));
      await store.saveSourceManifest('ckexplicit', 'rkexplicit', '#EXTM3U');
      await store.saveProxyManifest('ckexplicit', 'rkexplicit', '#EXTM3U');
      await manager.setExpectations(created.key, 1, requireFinalization: true);
      final lease = await manager.reserve(created.key, 100);
      await lease!.commitResource(
        resourceId: 'sha256:${'f' * 64}',
        size: 100,
        ext: 'ts',
      );

      expect((await manager.getEntry(created.key))!.offlinePlayable, isFalse);
      expect(await manager.finalizeEntry(created.key), isTrue);
      expect((await manager.getEntry(created.key))!.offlinePlayable, isTrue);
    });

    test('canceled lease releases reserved capacity', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final created = await manager.upsertEntry(entry('1'));
      final lease = await manager.reserve(created.key, 300 * _mb);
      expect(await manager.stats(), isNotNull);
      expect((await manager.stats()).reservedBytes, 300 * _mb);
      await lease!.cancel();
      expect((await manager.stats()).reservedBytes, 0);
    });

    test('reserve fails when quota exhausted and nothing evictable', () async {
      disk = _FakeDiskSpace(2 * _gb, total: 64 * _gb);
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final created = await manager.upsertEntry(entry('1'));
      final lease = await manager.reserve(created.key, 4 * _gb);
      expect(lease, isNull);
    });

    test('evicts oldest partial cache before complete cache', () async {
      disk = _FakeDiskSpace(6 * _gb + 500 * _mb, total: 64 * _gb);
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();

      final oldPartial = await manager.upsertEntry(entry('old'));
      final oldLease = await manager.reserve(oldPartial.key, 700 * _mb);
      await oldLease?.commitResource(
        resourceId: '0',
        size: 700 * _mb,
        ext: 'ts',
      );
      await manager.touch(oldPartial.key);

      final newPartial = await manager.upsertEntry(entry('new'));
      final newLease = await manager.reserve(newPartial.key, 700 * _mb);
      await newLease?.commitResource(
        resourceId: '0',
        size: 700 * _mb,
        ext: 'ts',
      );

      final complete = await manager.upsertEntry(
        entry('done', status: CacheEntryStatus.complete),
      );
      await manager.setExpectations(complete.key, 1);
      final completeLease = await manager.reserve(complete.key, 700 * _mb);
      await completeLease?.commitResource(
        resourceId: '0',
        size: 700 * _mb,
        ext: 'ts',
      );

      expect((await manager.stats()).entryCount, 3);
      final lease = await manager.reserve(oldPartial.key, 1500 * _mb);
      expect(lease, isNotNull);
      await lease?.cancel();

      final stats = await manager.stats();
      expect(stats.entryCount, 2);
      expect(
        stats.entries.map((e) => e.title),
        containsAll(['影片old', '影片done']),
      );
      expect(stats.entries.map((e) => e.title), isNot(contains('影片new')));
    });

    test('referenced entries are never evicted', () async {
      disk = _FakeDiskSpace(6 * _gb, total: 64 * _gb);
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final busy = await manager.upsertEntry(entry('busy'));
      final busyLease = await manager.reserve(busy.key, 400 * _mb);
      await busyLease?.commitResource(
        resourceId: '0',
        size: 400 * _mb,
        ext: 'ts',
      );
      await manager.touch(busy.key);
      final ref = await manager.acquire(busy.key);

      await manager.reserve(busy.key, 3 * _gb);
      final stats = await manager.stats();
      expect(stats.entryCount, 1);
      expect(stats.entries.single.title, '影片busy');

      await ref.dispose();
    });

    test(
      'deleteEntry is blocked while referenced then deletes after',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final created = await manager.upsertEntry(entry('1'));
        final ref = await manager.acquire(created.key);
        expect(await manager.deleteEntry(created.key), DeleteResult.blocked);
        await ref.dispose();
        expect(await manager.deleteEntry(created.key), DeleteResult.deleted);
        expect((await manager.stats()).entryCount, 0);
        expect(store.entryDir('ck1', 'rk1').existsSync(), isFalse);
      },
    );

    test('deletePlaybackEntry skips download-origin entries', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final playback = await manager.upsertEntry(entry('play'));
      final download = await manager.upsertEntry(entry('dl'));
      await manager.markDownloadOrigin(download.key);

      expect(
        await manager.deletePlaybackEntry(download.key),
        DeleteResult.blocked,
      );
      expect(
        await manager.deletePlaybackEntry(playback.key),
        DeleteResult.deleted,
      );
      expect(
        await manager.deletePlaybackEntry('missing'),
        DeleteResult.notFound,
      );
      expect((await manager.stats()).entryCount, 1);
    });

    test(
      'clearPlaybackCache skips active entries and reports counts',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final active = await manager.upsertEntry(entry('active'));
        await manager.upsertEntry(entry('idle'));
        final ref = await manager.acquire(active.key);
        final result = await manager.clearPlaybackCache();
        expect(result.deleted, 1);
        expect(result.skippedActive, 1);
        expect(result.skippedDownloads, 0);
        expect(result.failed, 0);
        await ref.dispose();
      },
    );

    test('clearPlaybackCache preserves explicit downloads', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      await manager.upsertEntry(entry('playback'));
      final protected = await manager.upsertDownloadEntry(entry('download'));
      await protected.ref.dispose();

      expect(
        await manager.deleteEntry(protected.entry.key),
        DeleteResult.blocked,
      );
      final result = await manager.clearPlaybackCache();

      expect(result.deleted, 1);
      expect(result.skippedDownloads, 1);
      expect(await manager.getEntry(protected.entry.key), isNotNull);
      expect(
        await manager.deleteDownloadEntry(protected.entry.key),
        DeleteResult.deleted,
      );
    });

    test(
      'a legacy partial record without an extension still uses the part file',
      () async {
        final id = 'sha256:${'a' * 64}';
        final created = entry('legacy').copyWith(downloadOrigin: true);
        await store.saveState(
          RevisionState.fromEntry(
            created,
            resources: {
              id: const CacheResourceRecord(
                resourceType: CacheResourceType.segment,
                status: CacheResourceStatus.partial,
                size: 2,
                ext: '',
              ),
            },
          ),
        );
        final part = store.partialFile('cklegacy', 'rklegacy', id);
        await part.parent.create(recursive: true);
        await part.writeAsBytes([1, 2]);
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        expect((await manager.getEntry(created.key))!.partialBytes, 2);
        expect(await manager.cachedResourceExt(created.key, id), isNull);
        expect(await part.exists(), isTrue);
      },
    );

    test(
      'an identical revision cannot turn another season into a download',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final first = await manager.upsertEntry(entry('shared'));
        final other = CacheEntry.fromJson({
          ...first.toJson(),
          'title': '影片shared 第二季',
        });
        await expectLater(
          manager.upsertDownloadEntry(other),
          throwsA(isA<CacheIdentityConflict>()),
        );
        expect((await manager.getEntry(first.key))!.downloadOrigin, isFalse);
        expect(await manager.deleteEntry(first.key), DeleteResult.deleted);
      },
    );

    test('upsertDownloadEntry marks and acquires atomically', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final playback = await manager.upsertEntry(entry('shared'));

      final protected = await manager.upsertDownloadEntry(entry('shared'));

      expect(protected.entry.key, playback.key);
      expect(protected.entry.downloadOrigin, isTrue);
      expect(await manager.deleteEntry(playback.key), DeleteResult.blocked);
      await protected.ref.dispose();
      expect(
        await manager.deletePlaybackEntry(playback.key),
        DeleteResult.blocked,
      );
    });

    test(
      'retiring download revisions preserves readers and unrelated entries',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        CacheEntry revision(String name) => CacheEntry.fromJson({
          ...entry(name).toJson(),
          'contentKeyHash': 'same-content',
        });
        final old = await manager.upsertDownloadEntry(revision('old'));
        final current = await manager.upsertDownloadEntry(revision('current'));
        final otherTask = await manager.upsertDownloadEntry(
          revision('other-task'),
        );
        final playbackOnly = await manager.upsertEntry(revision('playback'));
        final unrelated = await manager.upsertDownloadEntry(entry('unrelated'));
        await current.ref.dispose();
        await otherTask.ref.dispose();
        await unrelated.ref.dispose();

        expect(
          await manager.retireDownloadRevisions(
            'same-content',
            retainedEntryKeys: {current.entry.key, otherTask.entry.key},
          ),
          DeleteResult.deleted,
        );
        expect(
          (await manager.getEntry(old.entry.key))?.downloadOrigin,
          isFalse,
        );
        expect(await manager.deleteEntry(old.entry.key), DeleteResult.blocked);
        expect(await manager.getEntry(playbackOnly.key), isNotNull);
        expect(await manager.getEntry(unrelated.entry.key), isNotNull);
        expect(
          (await manager.getEntry(otherTask.entry.key))?.downloadOrigin,
          isTrue,
        );
        await old.ref.dispose();
        expect(await manager.getEntry(old.entry.key), isNull);
        expect(await manager.getEntry(current.entry.key), isNotNull);
        await manager.flush();
      },
    );

    test('deleting current download remains blocked while playing', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final current = await manager.upsertDownloadEntry(entry('current'));
      expect(
        await manager.retireDownloadRevisions(
          current.entry.contentKeyHash,
          retainedEntryKeys: {},
          deletingEntryKey: current.entry.key,
        ),
        DeleteResult.blocked,
      );
      expect(
        (await manager.getEntry(current.entry.key))?.downloadOrigin,
        isTrue,
      );
      await current.ref.dispose();
      expect(
        await manager.retireDownloadRevisions(
          current.entry.contentKeyHash,
          retainedEntryKeys: {},
          deletingEntryKey: current.entry.key,
        ),
        DeleteResult.deleted,
      );
      await manager.flush();
    });

    test(
      'new download ownership cancels pending revision retirement',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final playing = await manager.upsertDownloadEntry(entry('reused'));
        await manager.retireDownloadRevisions(
          playing.entry.contentKeyHash,
          retainedEntryKeys: {},
        );
        final downloading = await manager.upsertDownloadEntry(entry('reused'));
        await playing.ref.dispose();
        await downloading.ref.dispose();
        expect(
          (await manager.getEntry(playing.entry.key))?.downloadOrigin,
          isTrue,
        );
        await manager.flush();
      },
    );

    for (final recoverWithReconcile in [false, true]) {
      test(
        'retired metadata is cleared after ${recoverWithReconcile ? 'reconcile' : 'clearPlaybackCache'} recovers a failed deletion',
        () async {
          final failingStore = _FailingDeleteStore(tempDir);
          final manager = CacheManager(store: failingStore, diskSpace: disk);
          try {
            await manager.initialize();
            final candidate = entry('retired-rebuild');
            final old = await manager.upsertDownloadEntry(candidate);
            await manager.retireDownloadRevisions(
              candidate.contentKeyHash,
              retainedEntryKeys: {},
            );
            // Active playback is still protected from explicit cache clearing.
            expect((await manager.clearPlaybackCache()).skippedActive, 1);
            failingStore.failedDeletesRemaining = 1;
            await old.ref.dispose();
            expect(
              (await manager.getEntry(candidate.key))?.status,
              CacheEntryStatus.deleting,
            );
            if (recoverWithReconcile) {
              await manager.reconcile();
            } else {
              final result = await manager.clearPlaybackCache();
              expect(result.deleted, 1);
              expect(result.failed, 0);
            }
            expect(await manager.getEntry(candidate.key), isNull);
            expect(
              await failingStore
                  .entryDir(candidate.contentKeyHash, candidate.revisionKeyHash)
                  .exists(),
              isFalse,
            );
            await manager.upsertEntry(candidate);
            final playback = await manager.acquire(candidate.key);
            await playback.dispose();
            expect(await manager.getEntry(candidate.key), isNotNull);
            expect(
              await failingStore
                  .stateFile(
                    candidate.contentKeyHash,
                    candidate.revisionKeyHash,
                  )
                  .exists(),
              isTrue,
            );
          } finally {
            await manager.flush();
          }
        },
      );
    }

    test(
      'failed cache clearing preserves retirement for a later release retry',
      () async {
        final failingStore = _FailingDeleteStore(tempDir);
        final manager = CacheManager(store: failingStore, diskSpace: disk);
        try {
          await manager.initialize();
          final candidate = entry('retired-failure');
          final old = await manager.upsertDownloadEntry(candidate);
          await manager.retireDownloadRevisions(
            candidate.contentKeyHash,
            retainedEntryKeys: {},
          );
          failingStore.failedDeletesRemaining = 2;
          await old.ref.dispose();
          final result = await manager.clearPlaybackCache();
          expect(result.failed, 1);
          expect(result.deleted, 0);
          expect(await manager.getEntry(candidate.key), isNotNull);
          final retry = await manager.acquire(candidate.key);
          await retry.dispose();
          expect(await manager.getEntry(candidate.key), isNull);
        } finally {
          await manager.flush();
        }
      },
    );

    test('touch updates lastAccess for LRU ordering', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final first = await manager.upsertEntry(entry('1'));
      await manager.touch(first.key);
      await manager.upsertEntry(entry('2').copyWith(lastAccessMs: 1));
      final stats = await manager.stats();
      expect(stats.entries.first.title, '影片1');
      expect(stats.entries.last.title, '影片2');
    });

    test('markFailed records error summary', () async {
      final manager = CacheManager(store: store, diskSpace: disk);
      await manager.initialize();
      final created = await manager.upsertEntry(entry('1'));
      await manager.markFailed(created.key, '4096');
      final stats = await manager.stats();
      expect(stats.entries.single.status, CacheEntryStatus.failed);
      expect(stats.entries.single.errorSummary, '4096');
    });

    test(
      'committing the same resource twice does not double the count',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final created = await manager.upsertEntry(entry('1'));
        await manager.setExpectations(created.key, 2);
        final id = 'sha256:${'a' * 64}';
        for (var i = 0; i < 2; i++) {
          final lease = await manager.reserve(created.key, 100);
          await lease?.commitResource(resourceId: id, size: 100, ext: 'ts');
        }
        final stats = await manager.stats();
        expect(stats.entries.single.committedResourceCount, 1);
        expect(stats.entries.single.completeBytes, 100);
      },
    );

    test(
      'findOffline returns a fully cached entry matching the base url',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final created = await manager.upsertEntry(
          entry(
            '1',
          ).copyWith(manifestBaseUrl: 'https://cdn.example.com/a.m3u8'),
        );
        await manager.setExpectations(created.key, 1);
        final lease = await manager.reserve(created.key, 100);
        await lease?.commitResource(
          resourceId: 'sha256:${'a' * 64}',
          size: 100,
          ext: 'ts',
        );
        final hit = await manager.findOffline(
          created.contentKeyHash,
          'https://cdn.example.com/a.m3u8',
        );
        expect(hit, isNotNull);
        expect(hit!.offlinePlayable, isTrue);
        expect(
          await manager.findOffline(
            created.contentKeyHash,
            'https://other.example.com/x',
          ),
          isNull,
        );
      },
    );

    test(
      'reconcile fixes missing files and removes deleting leftovers',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final created = await manager.upsertEntry(entry('1'));
        await manager.setExpectations(created.key, 1);
        final lease = await manager.reserve(created.key, 100);
        await lease?.commitResource(
          resourceId: 'sha256:${'a' * 64}',
          size: 100,
          ext: 'ts',
        );
        // commitResource 只更新元数据，物理文件由缓存写入方创建，这里模拟。
        final resFile = store.resourceFile(
          'ck1',
          'rk1',
          'sha256:${'a' * 64}',
          'ts',
        );
        await resFile.parent.create(recursive: true);
        await resFile.writeAsBytes(List.filled(100, 0));
        expect((await manager.stats()).entries.single.offlinePlayable, isTrue);
        expect(resFile.existsSync(), isTrue);

        // 模拟文件被外部删除后重启恢复
        resFile.deleteSync();
        final restored = CacheManager(store: store, diskSpace: disk);
        await restored.initialize();
        final stats = await restored.stats();
        expect(stats.entries.single.offlinePlayable, isFalse);
        expect(stats.entries.single.committedResourceCount, 0);
        expect(stats.entries.single.completeBytes, 0);
      },
    );

    test(
      'initialize rejects a truncated download across restarts until replaced',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final download = await manager.upsertDownloadEntry(entry('1'));
        final key = download.entry.key;
        final id = 'sha256:${'a' * 64}';
        await store.saveSourceManifest('ck1', 'rk1', '#EXTM3U');
        await store.saveProxyManifest('ck1', 'rk1', '#EXTM3U');
        await manager.setExpectations(key, 1, requireFinalization: true);
        final file = store.resourceFile('ck1', 'rk1', id, 'ts');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(List.filled(100, 1));
        final lease = await manager.reserve(key, 100);
        await lease!.commitResource(resourceId: id, size: 100, ext: 'ts');
        expect(await manager.finalizeEntry(key), isTrue);
        await download.ref.dispose();
        await manager.flush();

        await file.writeAsBytes([1, 1, 1]);
        final part = store.partialFile('ck1', 'rk1', id);
        await part.parent.create(recursive: true);
        await part.writeAsBytes([2, 2]); // 同 ID 的无记录残留不能用于续传。

        final first = CacheManager(store: store, diskSpace: disk);
        final second = CacheManager(store: store, diskSpace: disk);
        for (final restored in [first, second]) {
          await restored.initialize();
          final current = (await restored.getEntry(key))!;
          expect(current.offlinePlayable, isFalse);
          expect(current.status, CacheEntryStatus.partial);
          expect(current.committedResourceCount, 0);
          expect(current.completeBytes, 0);
          expect(current.partialBytes, 0);
          expect(await restored.findOffline('ck1', ''), isNull);
          expect(await restored.cachedResourceExt(key, id), isNull);
          expect(await restored.finalizeEntry(key), isFalse);
          expect(await file.exists(), isFalse);
          expect(await part.exists(), isFalse);
        }

        final retry = await second.reserve(key, 100);
        await part.writeAsBytes(List.filled(100, 3));
        await part.rename(file.path);
        await retry!.commitResource(resourceId: id, size: 100, ext: 'ts');
        await second.flush();
        final repaired = (await second.findOffline('ck1', ''))!;
        expect(repaired.committedResourceCount, 1);
        expect(repaired.completeBytes, 100);
        expect(repaired.partialBytes, 0);
      },
    );

    test(
      'initialize rejects a persisted size mismatch but recovers a renamed part',
      () async {
        final created = entry('1').copyWith(downloadOrigin: true);
        final damagedId = 'sha256:${'a' * 64}';
        final renamedId = 'sha256:${'b' * 64}';
        // 旧版正向对账落盘后中断：损坏文件保留正式扩展名，续传记录为 part。
        await store.saveState(
          RevisionState.fromEntry(
            created,
            resources: {
              damagedId: CacheResourceRecord(
                resourceType: CacheResourceType.segment,
                status: CacheResourceStatus.partial,
                size: 3,
                ext: 'ts',
              ),
              renamedId: CacheResourceRecord(
                resourceType: CacheResourceType.segment,
                status: CacheResourceStatus.partial,
                size: 2,
                ext: 'part',
              ),
            },
          ),
        );
        final damaged = store.resourceFile('ck1', 'rk1', damagedId, 'ts');
        final renamed = store.resourceFile('ck1', 'rk1', renamedId, 'ts');
        await damaged.parent.create(recursive: true);
        await damaged.writeAsBytes([1, 1, 1]);
        await renamed.writeAsBytes([2, 2, 2, 2]);

        final restored = CacheManager(store: store, diskSpace: disk);
        await restored.initialize();
        expect(
          await restored.cachedResourceExt(created.key, damagedId),
          isNull,
        );
        expect(await damaged.exists(), isFalse);
        expect(await restored.cachedResourceExt(created.key, renamedId), 'ts');
        expect((await restored.stats()).usedBytes, 4);
      },
    );

    test(
      'initialize sweeps orphan dirs but isolates unknown-version states',
      () async {
        // 无 state.json 的孤儿目录（淘汰/删除中途崩溃残留）
        final noStateDir = store.entryDir('ckA', 'rkA');
        await noStateDir.create(recursive: true);
        final noStateResource = File(
          '${store.resourcesDir('ckA', 'rkA').path}/sha256:${'a' * 64}.ts',
        );
        await noStateResource.parent.create(recursive: true);
        await noStateResource.writeAsBytes(List.filled(10, 0));

        // state.json 损坏（JSON 无法解析）
        final corruptDir = store.entryDir('ckB', 'rkB');
        await corruptDir.create(recursive: true);
        await store.stateFile('ckB', 'rkB').writeAsString('{not json');

        // 未知版本 state.json：隔离保留，等待未来版本读取
        final futureDir = store.entryDir('ckC', 'rkC');
        await futureDir.create(recursive: true);
        final futureState = entry('C').toJson()..['schemaVersion'] = 999;
        await store
            .stateFile('ckC', 'rkC')
            .writeAsString(jsonEncode(futureState));

        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();

        expect(noStateDir.existsSync(), isFalse);
        expect(corruptDir.existsSync(), isFalse);
        expect(futureDir.existsSync(), isTrue);
        final stats = await manager.stats();
        expect(stats.entryCount, 0);
        expect(stats.usedBytes, 0);
      },
    );

    test(
      'initialize removes unrecorded .part files and keeps recorded ones',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final created = await manager.upsertEntry(entry('1'));
        final recordedId = 'sha256:${'a' * 64}';
        await manager.markPartial(created.key, recordedId, 64);
        final recordedPart = store.partialFile('ck1', 'rk1', recordedId);
        await recordedPart.parent.create(recursive: true);
        await recordedPart.writeAsBytes(List.filled(64, 1));
        // 写入中途杀进程留下的无记录 .part
        final orphanPart = File(
          '${store.partialsDir('ck1', 'rk1').path}/sha256:${'b' * 64}.part',
        );
        await orphanPart.writeAsBytes(List.filled(32, 2));
        await manager.flush();

        final restored = CacheManager(store: store, diskSpace: disk);
        await restored.initialize();
        expect(recordedPart.existsSync(), isTrue);
        expect(orphanPart.existsSync(), isFalse);
        final stats = await restored.stats();
        expect(stats.partialBytes, 64);
        expect(stats.usedBytes, 64);
      },
    );

    test(
      'initialize backfills records for unnamed-window complete files',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        final created = await manager.upsertEntry(entry('1'));
        await manager.setExpectations(created.key, 1);
        await manager.flush();
        // 提交崩溃窗：rename 成正式文件后、记录写入前崩溃
        final backfillId = 'sha256:${'c' * 64}';
        final resource = store.resourceFile('ck1', 'rk1', backfillId, 'ts');
        await resource.parent.create(recursive: true);
        await resource.writeAsBytes(List.filled(128, 3));
        // 命名无法解析的文件直接删除
        final junk = File('${store.resourcesDir('ck1', 'rk1').path}/notes.txt');
        await junk.writeAsString('junk');

        final restored = CacheManager(store: store, diskSpace: disk);
        await restored.initialize();
        expect(junk.existsSync(), isFalse);
        expect(resource.existsSync(), isTrue);
        final record = await restored.resourceRecord(created.key, backfillId);
        expect(record?.complete, isTrue);
        expect(record?.size, 128);
        expect(record?.ext, 'ts');
        final stats = await restored.stats();
        expect(stats.entries.single.committedResourceCount, 1);
        expect(stats.completeBytes, 128);
        expect(stats.usedBytes, 128);
      },
    );

    test(
      'reconcile drops phantom entries without rebuilding state.json',
      () async {
        final manager = CacheManager(store: store, diskSpace: disk);
        await manager.initialize();
        await manager.upsertEntry(entry('1'));
        await manager.flush();
        // 模拟目录被外部整体删除但 index.json 仍有记录
        await store.deleteEntryDir('ck1', 'rk1');

        final restored = CacheManager(store: store, diskSpace: disk);
        await restored.initialize();
        expect((await restored.stats()).entryCount, 0);
        // 不再重建目录写回 state.json
        expect(store.entryDir('ck1', 'rk1').existsSync(), isFalse);
        expect(await store.loadIndex(), isEmpty);
      },
    );

    test('evictExpired removes only entries older than the cutoff', () async {
      final now = DateTime.now();
      const maxAge = Duration(days: 3);
      final cutoff = now.millisecondsSinceEpoch - maxAge.inMilliseconds;
      final manager = CacheManager(
        store: store,
        diskSpace: disk,
        maxAge: maxAge,
      );
      await manager.initialize();
      final expired = await manager.upsertEntry(
        entry('expired').copyWith(lastAccessMs: cutoff - 1),
      );
      final boundary = await manager.upsertEntry(
        entry('boundary').copyWith(lastAccessMs: cutoff),
      );
      final fresh = await manager.upsertEntry(
        entry('fresh').copyWith(lastAccessMs: now.millisecondsSinceEpoch),
      );

      final result = await manager.evictExpired(maxAge: maxAge, now: now);
      expect(result.deleted, 1);
      expect(manager.expiredCleanupCount, 1);
      expect(await manager.getEntry(expired.key), isNull);
      expect(await manager.getEntry(boundary.key), isNotNull);
      expect(await manager.getEntry(fresh.key), isNotNull);
    });

    test('downloadOrigin entries are exempt from TTL cleanup', () async {
      final now = DateTime.now();
      const maxAge = Duration(days: 3);
      final cutoff = now.millisecondsSinceEpoch - maxAge.inMilliseconds;
      final manager = CacheManager(
        store: store,
        diskSpace: disk,
        maxAge: maxAge,
      );
      await manager.initialize();
      final download = await manager.upsertEntry(
        entry('download').copyWith(lastAccessMs: cutoff - 1),
      );
      await manager.markDownloadOrigin(download.key);
      final result = await manager.evictExpired(maxAge: maxAge, now: now);
      expect(result.deleted, 0);
      expect((await manager.getEntry(download.key))!.downloadOrigin, isTrue);
    });

    test('quota LRU preserves downloadOrigin entries', () async {
      disk = _FakeDiskSpace(1000, total: null);
      final manager = CacheManager(store: store, diskSpace: disk, maxAge: null);
      await manager.initialize();
      final old = await manager.upsertEntry(entry('old'));
      await manager.markDownloadOrigin(old.key);
      final oldLease = await manager.reserve(old.key, 600);
      await oldLease!.commitResource(
        resourceId: 'sha256:${'a' * 64}',
        size: 600,
        ext: 'ts',
      );
      final fresh = await manager.upsertEntry(entry('fresh'));
      final freshLease = await manager.reserve(fresh.key, 600);
      expect(freshLease, isNull);
      await freshLease?.cancel();
      expect(await manager.getEntry(old.key), isNotNull);
      expect(await manager.getEntry(fresh.key), isNotNull);
    });

    test('expired referenced entries are skipped until released', () async {
      final now = DateTime.now();
      const maxAge = Duration(days: 3);
      final cutoff = now.millisecondsSinceEpoch - maxAge.inMilliseconds;
      final manager = CacheManager(
        store: store,
        diskSpace: disk,
        maxAge: maxAge,
      );
      await manager.initialize();
      final busy = await manager.upsertEntry(
        entry('busy').copyWith(lastAccessMs: cutoff - 1),
      );
      final ref = await manager.acquire(busy.key);
      final skipped = await manager.evictExpired(maxAge: maxAge, now: now);
      expect(skipped.deleted, 0);
      expect(await manager.getEntry(busy.key), isNotNull);
      await ref.dispose();
      final cleaned = await manager.evictExpired(maxAge: maxAge, now: now);
      expect(cleaned.deleted, 1);
      expect(await manager.getEntry(busy.key), isNull);
    });

    test('disabled TTL keeps expired entries', () async {
      final now = DateTime.now();
      final manager = CacheManager(store: store, diskSpace: disk, maxAge: null);
      await manager.initialize();
      final old = await manager.upsertEntry(
        entry('old').copyWith(
          lastAccessMs: now
              .subtract(const Duration(days: 30))
              .millisecondsSinceEpoch,
        ),
      );
      final result = await manager.evictExpired(now: now);
      expect(result.deleted, 0);
      expect(await manager.getEntry(old.key), isNotNull);
    });

    test('initialize evicts expired entries after reconcile', () async {
      final manager = CacheManager(
        store: store,
        diskSpace: disk,
        maxAge: const Duration(days: 3),
      );
      await manager.initialize();
      final old = await manager.upsertEntry(
        entry('old').copyWith(
          lastAccessMs: DateTime.now()
              .subtract(const Duration(days: 4))
              .millisecondsSinceEpoch,
        ),
      );
      await manager.flush();

      final restored = CacheManager(
        store: store,
        diskSpace: disk,
        maxAge: const Duration(days: 3),
      );
      await restored.initialize();
      expect(await restored.getEntry(old.key), isNull);
      expect((await restored.stats()).entryCount, 0);
    });

    test(
      'restart preserves downloadOrigin and automatic cleanup protection',
      () async {
        final manager = CacheManager(
          store: store,
          diskSpace: disk,
          maxAge: const Duration(days: 3),
        );
        await manager.initialize();
        final oldDownload = entry('download').copyWith(
          lastAccessMs: DateTime.now()
              .subtract(const Duration(days: 4))
              .millisecondsSinceEpoch,
        );
        final protected = await manager.upsertDownloadEntry(oldDownload);
        await protected.ref.dispose();
        await manager.flush();

        final restored = CacheManager(
          store: store,
          diskSpace: disk,
          maxAge: const Duration(days: 3),
        );
        await restored.initialize();

        final entryAfterRestart = await restored.getEntry(protected.entry.key);
        expect(entryAfterRestart, isNotNull);
        expect(entryAfterRestart!.downloadOrigin, isTrue);
        expect(
          await restored.deletePlaybackEntry(protected.entry.key),
          DeleteResult.blocked,
        );
      },
    );
  });
}
