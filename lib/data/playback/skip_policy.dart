import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 按影片缓存跳过片头/片尾时长。未设置时默认关闭。
const skipPolicyStoreKey = 'skip_policy_by_video_v1';

/// 片头/片尾跳过预设（秒）。0 表示关闭。
const skipDurationPresets = [30, 60, 90];
const skipDurationMin = 1;
const skipDurationMax = 600;
const skipPolicyMaxEntries = 200;

/// 单个影片的片头、片尾跳过配置，所有时长均以秒为单位。
class SkipPolicy {
  /// [introSeconds]/[outroSeconds] 为 0 时表示关闭对应跳过功能。
  const SkipPolicy({this.introSeconds = 0, this.outroSeconds = 0});

  final int introSeconds;
  final int outroSeconds;

  bool get introEnabled => introSeconds > 0;
  bool get outroEnabled => outroSeconds > 0;
  bool get isOff => !introEnabled && !outroEnabled;

  Map<String, int> toJson() => {
    'introSeconds': introSeconds,
    'outroSeconds': outroSeconds,
  };

  /// 从持久化数据恢复配置；脏数据会被归零或限制在合法范围内。
  factory SkipPolicy.fromJson(Object? raw) {
    if (raw is! Map) return const SkipPolicy();
    return SkipPolicy(
      introSeconds: clampSkipSeconds(_int(raw['introSeconds'])),
      outroSeconds: clampSkipSeconds(_int(raw['outroSeconds'])),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SkipPolicy &&
          introSeconds == other.introSeconds &&
          outroSeconds == other.outroSeconds;

  @override
  int get hashCode => Object.hash(introSeconds, outroSeconds);
}

int _int(Object? value) => value is int ? value : int.tryParse('$value') ?? 0;

/// 将用户输入限制到 0（关闭）或 [skipDurationMin]～[skipDurationMax]。
int clampSkipSeconds(int seconds) {
  if (seconds <= 0) return 0;
  if (seconds < skipDurationMin) return skipDurationMin;
  if (seconds > skipDurationMax) return skipDurationMax;
  return seconds;
}

bool isSkipPreset(int seconds) => skipDurationPresets.contains(seconds);

/// 生成人类可读的跳过时长标签。
String skipDurationLabel(int seconds) {
  if (seconds <= 0) return '关闭';
  if (isSkipPreset(seconds)) return '$seconds 秒';
  return '自定义 · $seconds 秒';
}

/// 当前位置仍在片头窗口内，起播或续播时应跳到片头结束点。
///
/// [position] 是本次判断使用的播放位置，[duration] 是完整片长。
bool shouldSkipIntro({
  required int introSeconds,
  required Duration position,
  required Duration duration,
}) {
  if (introSeconds <= 0 || duration <= Duration.zero) return false;
  final intro = Duration(seconds: introSeconds);
  if (duration <= intro) return false;
  return position < intro - const Duration(seconds: 1);
}

/// 片头判断用续播锚点，避免起播瞬间 native position 仍为 0 而误跳。
/// 返回 [resumePosition] 与 [playerPosition] 中更靠后的一个。
Duration skipIntroDecisionPosition({
  required Duration resumePosition,
  required Duration playerPosition,
}) => resumePosition > playerPosition ? resumePosition : playerPosition;

/// 剩余时长落入片尾窗口，应跳到片尾结束或下一集。
///
/// 最后 2 秒不再触发跳转，避免播放器即将自然结束时反复 seek。
bool shouldSkipOutro({
  required int outroSeconds,
  required Duration position,
  required Duration duration,
}) {
  if (outroSeconds <= 0 || duration <= Duration.zero) return false;
  final outro = Duration(seconds: outroSeconds);
  if (duration <= outro) return false;
  final remaining = duration - position;
  return remaining <= outro && remaining > const Duration(seconds: 2);
}

/// A persisted single-field edit. Undo only applies while this revision is current.
class SkipPolicyEdit {
  const SkipPolicyEdit._(
    this.videoGlobalId,
    this.isIntro,
    this.previousSeconds,
    this.seconds,
    this._revision,
  );
  final String videoGlobalId;
  final bool isIntro;
  final int previousSeconds;
  final int seconds;
  final int _revision;
}

/// Unknown durations may be edited numerically; a known clip must retain content.
bool skipPolicyFitsDuration(SkipPolicy policy, Duration duration) =>
    duration > Duration.zero &&
    Duration(seconds: policy.introSeconds + policy.outroSeconds) <
        duration - const Duration(seconds: 2);

final skipPreferencesProvider = Provider<Future<SharedPreferences>>(
  (ref) => SharedPreferences.getInstance(),
);

/// All whole-table operations share this queue, including different videos.
abstract final class SkipPolicyStore {
  static Future<void>? _tail;
  static final Map<String, int> _revisions = {};
  static int _revision = 0;
  static String _fieldKey(String id, bool intro) => '$id:${intro ? 'i' : 'o'}';

  static Future<T> _transaction<T>(Future<T> Function() action) {
    final result = _tail == null ? action() : _tail!.then((_) => action());
    late final Future<void> tail;
    void done() {
      if (identical(_tail, tail)) _tail = null;
    }

    tail = result.then<void>(
      (_) => done(),
      onError: (Object _, StackTrace _) => done(),
    );
    _tail = tail;
    return result;
  }

  static Map<String, dynamic> _loadMap(SharedPreferences prefs) {
    final raw = prefs.getString(skipPolicyStoreKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
    } catch (_) {
      return {};
    }
  }

  static Future<SkipPolicy> load(
    String videoGlobalId, {
    SharedPreferences? preferences,
  }) => _transaction(() async {
    if (videoGlobalId.isEmpty) return const SkipPolicy();
    final prefs = preferences ?? await SharedPreferences.getInstance();
    return SkipPolicy.fromJson(_loadMap(prefs)[videoGlobalId]);
  });

  static Future<void> _persist(
    SharedPreferences prefs,
    Map<String, dynamic> map,
    String id,
    SkipPolicy policy,
  ) async {
    map.remove(id);
    final evicted = <String>[];
    if (!policy.isOff) {
      map[id] = policy.toJson();
      while (map.length > skipPolicyMaxEntries) {
        final oldest = map.keys.first;
        map.remove(oldest);
        evicted.add(oldest);
      }
    }
    // An explicit empty JSON table also gives failed writes the same semantics.
    try {
      if (!await prefs.setString(skipPolicyStoreKey, jsonEncode(map))) {
        throw StateError('保存失败，请重试');
      }
    } catch (_) {
      // Legacy SharedPreferences mutates its cache even when disk writes fail.
      await prefs.reload();
      rethrow;
    }
    for (final removed in evicted) {
      _revisions[_fieldKey(removed, true)] = ++_revision;
      _revisions[_fieldKey(removed, false)] = ++_revision;
    }
  }

  static Future<void> save(
    String videoGlobalId,
    SkipPolicy policy, {
    SharedPreferences? preferences,
  }) => _transaction(() async {
    if (videoGlobalId.isEmpty) return;
    _validateSeconds(policy.introSeconds);
    _validateSeconds(policy.outroSeconds);
    final prefs = preferences ?? await SharedPreferences.getInstance();
    await _persist(prefs, _loadMap(prefs), videoGlobalId, policy);
    _revisions[_fieldKey(videoGlobalId, true)] = ++_revision;
    _revisions[_fieldKey(videoGlobalId, false)] = ++_revision;
  });

  static void _validateSeconds(int seconds) {
    if (seconds < 0 || seconds > skipDurationMax) {
      throw ArgumentError('请输入 $skipDurationMin–$skipDurationMax 秒');
    }
  }

  static Future<(SkipPolicy, SkipPolicyEdit)> update(
    String id,
    bool intro,
    int seconds, {
    Duration? duration,
    SharedPreferences? preferences,
  }) => _transaction(() async {
    _validateSeconds(seconds);
    if (id.isEmpty) throw ArgumentError('影片标识不能为空');
    final prefs = preferences ?? await SharedPreferences.getInstance();
    final map = _loadMap(prefs);
    final old = SkipPolicy.fromJson(map[id]);
    final next = SkipPolicy(
      introSeconds: intro ? seconds : old.introSeconds,
      outroSeconds: intro ? old.outroSeconds : seconds,
    );
    if (seconds > 0 &&
        duration != null &&
        !next.isOff &&
        !skipPolicyFitsDuration(next, duration)) {
      throw ArgumentError('片头与片尾时长冲突，请至少保留 2 秒正片');
    }
    await _persist(prefs, map, id, next);
    final revision = ++_revision;
    _revisions[_fieldKey(id, intro)] = revision;
    return (
      next,
      SkipPolicyEdit._(
        id,
        intro,
        intro ? old.introSeconds : old.outroSeconds,
        seconds,
        revision,
      ),
    );
  });

  static Future<SkipPolicy?> undo(
    SkipPolicyEdit edit, {
    SharedPreferences? preferences,
  }) => _transaction(() async {
    final key = _fieldKey(edit.videoGlobalId, edit.isIntro);
    if (_revisions[key] != edit._revision) return null;
    final prefs = preferences ?? await SharedPreferences.getInstance();
    final map = _loadMap(prefs);
    final old = SkipPolicy.fromJson(map[edit.videoGlobalId]);
    if ((edit.isIntro ? old.introSeconds : old.outroSeconds) != edit.seconds) {
      return null;
    }
    final next = SkipPolicy(
      introSeconds: edit.isIntro ? edit.previousSeconds : old.introSeconds,
      outroSeconds: edit.isIntro ? old.outroSeconds : edit.previousSeconds,
    );
    await _persist(prefs, map, edit.videoGlobalId, next);
    _revisions[key] = ++_revision;
    return next;
  });
}

final skipPolicyProvider =
    AsyncNotifierProvider.family<SkipPolicyNotifier, SkipPolicy, String>(
      SkipPolicyNotifier.new,
    );

class SkipPolicyNotifier extends AsyncNotifier<SkipPolicy> {
  SkipPolicyNotifier(this.videoGlobalId);
  final String videoGlobalId;

  @override
  Future<SkipPolicy> build() async => SkipPolicyStore.load(
    videoGlobalId,
    preferences: await ref.watch(skipPreferencesProvider),
  );

  Future<SkipPolicyEdit> setIntroSeconds(int seconds, {Duration? duration}) =>
      _save(true, seconds, duration);

  Future<SkipPolicyEdit> setOutroSeconds(int seconds, {Duration? duration}) =>
      _save(false, seconds, duration);

  Future<SkipPolicyEdit> _save(
    bool intro,
    int seconds,
    Duration? duration,
  ) async {
    await future;
    final result = await SkipPolicyStore.update(
      videoGlobalId,
      intro,
      seconds,
      duration: duration,
      preferences: await ref.read(skipPreferencesProvider),
    );
    if (ref.mounted) state = AsyncData(result.$1);
    return result.$2;
  }

  Future<bool> undo(SkipPolicyEdit edit) async {
    if (edit.videoGlobalId != videoGlobalId) return false;
    final policy = await SkipPolicyStore.undo(
      edit,
      preferences: await ref.read(skipPreferencesProvider),
    );
    if (policy == null) return false;
    if (ref.mounted) state = AsyncData(policy);
    return true;
  }
}
