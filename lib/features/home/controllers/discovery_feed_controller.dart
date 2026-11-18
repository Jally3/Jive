import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../data/catalog/home_discovery_repository.dart';
import '../../../domain/home_discovery.dart';

class DiscoveryFeedController extends ChangeNotifier {
  DiscoveryFeedController(this.repository, {DateTime Function()? clock})
    : clock = clock ?? DateTime.now;
  final HomeDiscoveryRepository repository;
  final DateTime Function() clock;
  HomeDiscoveryBundle? bundle;
  DiscoveryScope scope = DiscoveryScope.all;
  bool loading = false;
  bool _disposed = false;
  Timer? _expiry;
  Future<void>? _flight;
  HomeDiscoveryView? get view => bundle?.visibleAt(clock());
  List<HomeDiscoveryItem> get visibleItems => view?.itemsFor(scope) ?? [];
  void selectScope(DiscoveryScope value) {
    scope = value;
    notifyListeners();
  }

  Future<void> load({bool forceRefresh = false}) =>
      _flight ??= _load(forceRefresh).whenComplete(() => _flight = null);
  Future<void> _load(bool force) async {
    loading = true;
    _emit();
    bundle = await repository.fetch(forceRefresh: force);
    if (_disposed) return;
    loading = false;
    _emit();
    _scheduleExpiry();
    if (!force && bundle != null) {
      bundle = await repository.revalidate();
      if (_disposed) return;
      _emit();
      _scheduleExpiry();
    }
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void _scheduleExpiry() {
    _expiry?.cancel();
    final deadlines =
        bundle?.categories.values
            .expand(
              (c) => [c.staleDeadline, c.hideDeadline, c.staleAt, c.hideAt],
            )
            .whereType<DateTime>()
            .where((t) => t.isAfter(clock()))
            .toList() ??
        [];
    deadlines.addAll(
      bundle?.bannerFeed?.items
              .expand((i) => [i.staleAt, i.expiresAt])
              .whereType<DateTime>()
              .where((t) => t.isAfter(clock())) ??
          <DateTime>[],
    );
    if (deadlines.isEmpty) return;
    deadlines.sort();
    _expiry = Timer(deadlines.first.difference(clock()), () {
      _emit();
      _scheduleExpiry();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _expiry?.cancel();
    super.dispose();
  }
}
