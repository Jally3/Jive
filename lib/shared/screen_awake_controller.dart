import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

typedef ScreenAwakeSetter = Future<void> Function(bool enabled);

final screenAwakeControllerProvider = Provider<ScreenAwakeController>((ref) {
  final controller = ScreenAwakeController();
  ref.onDispose(() => unawaited(controller.dispose()));
  return controller;
});

final screenAwakeRouteObserverProvider =
    Provider<RouteObserver<PageRoute<dynamic>>>((ref) => AppPageObserver());

/// A menu or sheet leaves the page visible. If another page is pushed while
/// the menu is open, notify the page underneath it, too.
class AppPageObserver extends RouteObserver<PageRoute<dynamic>> {
  final _pages = <PageRoute<dynamic>>[];

  PageRoute<dynamic>? get currentPage => _pages.lastOrNull;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PageRoute<dynamic>) return;
    if (previousRoute == null) _pages.clear();
    final previousPage = currentPage;
    _pages.add(route);
    super.didPush(route, previousPage);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final wasCurrent = route == currentPage;
    _pages.remove(route);
    if (wasCurrent) super.didPop(route, currentPage);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    didPop(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute is PageRoute<dynamic>
        ? _pages.indexOf(oldRoute)
        : -1;
    if (index >= 0 && newRoute is PageRoute<dynamic>) {
      _pages[index] = newRoute;
      if (newRoute == currentPage) super.didPush(newRoute, oldRoute);
    } else if (oldRoute != null && index >= 0) {
      didPop(oldRoute, null);
    } else if (newRoute is PageRoute<dynamic>) {
      didPush(newRoute, oldRoute);
    }
  }
}

/// Combines requests from visible pages so one page cannot release another's
/// screen-awake request. This controls the display only, not background work.
class ScreenAwakeController with WidgetsBindingObserver {
  ScreenAwakeController({ScreenAwakeSetter? setEnabled})
    : _setEnabled = setEnabled ?? _toggleWakelock {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  static Future<void> _toggleWakelock(bool enabled) =>
      WakelockPlus.toggle(enable: enabled);

  final ScreenAwakeSetter _setEnabled;
  final Set<Object> _owners = HashSet<Object>.identity();
  Future<void> _tail = Future<void>.value();
  Timer? _heartbeat;
  bool _foreground = true;
  bool? _lastApplied;
  bool _disposed = false;

  bool get _desired => _foreground && _owners.isNotEmpty;

  Future<void> setRequested(Object owner, bool requested) {
    if (_disposed) return Future<void>.value();
    if (requested) {
      _owners.add(owner);
    } else {
      _owners.remove(owner);
    }
    _updateHeartbeat();
    return _enqueue();
  }

  Future<void> release(Object owner) => setRequested(owner, false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateHeartbeat();
    unawaited(_enqueue());
  }

  void _updateHeartbeat() {
    if (_desired && _heartbeat == null) {
      _heartbeat = Timer.periodic(
        const Duration(seconds: 10),
        (_) => unawaited(_enqueue(force: true)),
      );
    } else if (!_desired) {
      _heartbeat?.cancel();
      _heartbeat = null;
    }
  }

  Future<void> _enqueue({bool force = false}) {
    _tail = _tail.then((_) async {
      if (_disposed) return;
      final desired = _desired;
      if (!force && _lastApplied == desired) return;
      try {
        await _setEnabled(desired);
        _lastApplied = desired;
      } catch (_) {
        // A platform wakelock error must not interrupt playback or downloads.
      }
    });
    return _tail;
  }

  Future<void> dispose() {
    if (_disposed) return _tail;
    _disposed = true;
    _heartbeat?.cancel();
    _heartbeat = null;
    _owners.clear();
    WidgetsBinding.instance.removeObserver(this);
    _tail = _tail.then((_) async {
      try {
        await _setEnabled(false);
      } catch (_) {}
    });
    return _tail;
  }
}
