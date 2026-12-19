import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../shared/app_states.dart';
import '../shared/app_toast.dart';
import '../shared/app_update_dialog.dart';
import '../shared/double_back_exit_scope.dart';
import '../shared/screen_awake_controller.dart';
import '../data/content/content_filter_policy.dart';
import '../data/download/download_providers.dart';
import '../data/download/android_download.dart';
import '../data/download/ios_download.dart';
import '../data/download/ios_download_presentation.dart';
import '../data/library_repository.dart';
import '../data/theme_mode_preferences.dart';
import '../data/update/app_update_service.dart';
import '../data/vod_source/vod_source_preferences.dart';
import '../data/vod_source/vod_source_customization_provider.dart';
import '../data/vod_source/vod_source_config.dart';
import '../features/download/download_management_page.dart';
import '../features/settings/local_source_import.dart';
import '../features/settings/source_management_page.dart';
import '../data/vod_source/vod_source_registry.dart';
import '../features/home/home_page.dart';
import '../features/home/widgets/home_hot_banners.dart';
import '../features/profile/profile_page.dart';
import '../features/search/search_page.dart';
import '../features/search/search_launch_request.dart';
import '../features/splash/splash_page.dart';
import '../features/player/playback_compatibility_restore.dart';
import '../data/playback/playback_compatibility.dart';
import 'theme.dart';
import 'widgets/floating_nav_bar.dart';

final _navigatorKeyProvider = Provider((_) => GlobalKey<NavigatorState>());
final iosDownloadPresentationEnabledProvider = Provider(
  (_) => IosDownload.enabled,
);

class JiveApp extends ConsumerWidget {
  const JiveApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    return _DownloadLifecycle(
      child: MaterialApp(
        navigatorKey: ref.watch(_navigatorKeyProvider),
        title: 'Jive',
        debugShowCheckedModeBanner: false,
        theme: buildLightTheme(),
        darkTheme: buildDarkTheme(),
        themeMode: themeMode,
        navigatorObservers: [
          ref.watch(screenAwakeRouteObserverProvider),
          ref.watch(homeDiscoveryRouteObserverProvider),
        ],
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: Theme.of(context).brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const _StartupGate(),
        routes: {
          if (ref.watch(iosDownloadPresentationEnabledProvider))
            DownloadManagementPage.routeName: (_) =>
                const DownloadManagementPage(),
        },
      ),
    );
  }
}

/// 源就绪且满最短展示后才进首页，避免 pop 回闪屏。
class _StartupGate extends ConsumerStatefulWidget {
  const _StartupGate();

  @override
  ConsumerState<_StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends ConsumerState<_StartupGate> {
  bool _holdElapsed = false;
  Timer? _holdTimer;

  @override
  void initState() {
    super.initState();
    // Resolve the feed cache policy and source order alongside startup.
    ref.read(contentFilterEnabledProvider);
    ref.read(vodSourceCustomizationsProvider);
    _holdTimer = Timer(splashMinHold, () {
      if (mounted) setState(() => _holdElapsed = true);
    });
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sourceState = ref.watch(selectedVodSourceProvider);
    final skipHold = MediaQuery.disableAnimationsOf(context);
    final registry = ref.watch(vodSourceRegistryProvider).value;
    final allOff =
        registry != null &&
        registry.allSources.isNotEmpty &&
        registry.enabledSources.isEmpty;
    return sourceState.when(
      loading: () => SplashPage(),
      error: (error, _) => Scaffold(
        backgroundColor: context.appColors.background,
        bottomNavigationBar: const SafeArea(child: LocalSourceImportButton()),
        body: AppErrorView(
          message: allOff ? '还没有开启的来源' : '$error',
          retryLabel: allOff ? '选择要开启的来源' : '重试',
          onRetry: () {
            if (allOff) {
              SourceManagementPage.show(context);
              return;
            }
            ref.invalidate(vodSourceConfigProvider);
            ref.invalidate(vodSourceRegistryProvider);
          },
          secondaryLabel: '查看离线下载',
          secondaryAction: () =>
              Navigator.of(context).push(DownloadManagementPage.route()),
        ),
      ),
      data: (_) => (skipHold || _holdElapsed)
          ? const PlaybackCompatibilityRestore(child: AppShell())
          : SplashPage(),
    );
  }
}

class _DownloadLifecycle extends ConsumerStatefulWidget {
  const _DownloadLifecycle({required this.child});
  final Widget child;

  @override
  ConsumerState<_DownloadLifecycle> createState() => _DownloadLifecycleState();
}

class _DownloadLifecycleState extends ConsumerState<_DownloadLifecycle>
    with WidgetsBindingObserver {
  AndroidDownload? _android;
  IosDownloadPresentation? _ios;

  void _openDownloads() {
    if (!mounted) return;
    final navigator = ref.read(_navigatorKeyProvider).currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(_navigatorKeyProvider).currentState != null) {
          _openDownloads();
        }
      });
      return;
    }
    // didPush 同步更新栈顶，连续通知不会重复入栈。原下载页被播放器覆盖时，
    // 保留播放页及其画中画会话，返回时仍能继续观看。
    final observer = ref.read(screenAwakeRouteObserverProvider);
    if (observer is AppPageObserver &&
        observer.currentPage?.settings.name ==
            DownloadManagementPage.routeName) {
      return;
    }
    navigator.push(DownloadManagementPage.route());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (AndroidDownload.supported) {
      _android = AndroidDownload(
        onOpen: _openDownloads,
        onUnavailable: () {
          if (!mounted) return;
          final overlay = ref.read(_navigatorKeyProvider).currentState?.overlay;
          if (overlay != null) {
            showAppToastVia(overlay, '系统暂不允许后台下载，请保持应用在前台');
          }
        },
      );
      ref.listenManual(downloadManagerProvider, (_, next) {
        final manager = next.value;
        if (manager != null) _android!.attach(manager);
      }, fireImmediately: true);
    } else if (ref.read(iosDownloadPresentationEnabledProvider)) {
      _ios = IosDownloadPresentation(onOpen: _openDownloads);
      ref.listenManual(downloadManagerProvider, (_, next) {
        final manager = next.value;
        if (manager != null) _ios!.attach(manager);
        final state = WidgetsBinding.instance.lifecycleState;
        if (state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) {
          unawaited(next.value?.pauseForBackground());
        }
      }, fireImmediately: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _android?.dispose();
    _ios?.dispose();
    super.dispose();
  }

  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    if (_ios != null &&
        routeInformation.uri == Uri.parse('jive-downloads://app/downloads')) {
      _openDownloads();
      return true;
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        ref.read(favoriteControllerProvider.notifier).checkForUpdates(),
      );
    } else if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached) {
      return;
    }
    final visible = state == AppLifecycleState.resumed;
    if (_android != null) {
      _android!.setVisible(visible);
      return;
    }
    if (visible && _ios != null) {
      unawaited(_ios!.resumeFromForeground());
      return;
    }
    final manager = ref.read(downloadManagerProvider).value;
    if (visible) {
      unawaited(manager?.resumeFromForeground());
    } else {
      unawaited(manager?.pauseForBackground());
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});
  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  var index = 0;
  var _updateCheckStarted = false;
  late final List<Widget?> pages;
  final _searchFocusNode = FocusNode();
  final _homeActive = ValueNotifier<bool>(true);
  ProviderSubscription<SearchLaunchRequest?>? _searchLaunchSubscription;

  @override
  void initState() {
    super.initState();
    pages = List<Widget?>.filled(3, null);
    pages[0] = HomePage(active: _homeActive);
    // 预建搜索页：首次构建开销挪到启动阶段，避免首次切换 tab 时
    // 在同一帧内建整棵子树造成卡顿。
    pages[1] = SearchPage(focusNode: _searchFocusNode);
    _searchLaunchSubscription = ref.listenManual(searchLaunchRequestProvider, (
      _,
      request,
    ) {
      if (request == null || !mounted) return;
      _homeActive.value = false;
      setState(() {
        index = 1;
        pages[1] ??= _createPage(1);
      });
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        if (mounted && index == 1) _searchFocusNode.requestFocus();
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkForAppUpdate());
      unawaited(
        ref.read(favoriteControllerProvider.notifier).checkForUpdates(),
      );
    });
  }

  Future<void> _checkForAppUpdate() async {
    await ref.read(playbackRestoreGateProvider).ready;
    if (_updateCheckStarted ||
        !mounted ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _updateCheckStarted = true;
    final gateway = ref.read(appUpdateGatewayProvider);
    final update = await gateway.checkForUpdate();
    if (!mounted || update == null) return;
    await showAppUpdateDialog(context, update: update, gateway: gateway);
  }

  @override
  void dispose() {
    _searchLaunchSubscription?.close();
    _searchFocusNode.dispose();
    _homeActive.dispose();
    super.dispose();
  }

  Widget _createPage(int value) => switch (value) {
    0 => HomePage(active: _homeActive),
    1 => SearchPage(focusNode: _searchFocusNode),
    2 => ProfilePage(onBrowse: () => _onSelect(0)),
    _ => SizedBox.shrink(),
  };

  void _onSelect(int value) {
    _homeActive.value = value == 0;
    setState(() {
      index = value;
      pages[value] ??= _createPage(value);
      if (value == 1) {
        // 等 tab 切换动画结束再弹键盘，避免键盘动画与首帧绘制抢资源。
        Future.delayed(Duration(milliseconds: 300), () {
          if (mounted && index == 1) _searchFocusNode.requestFocus();
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    final scaffold = Scaffold(
      extendBody: true,
      body: IndexedStack(
        index: index,
        children: List.generate(
          3,
          (value) => TickerMode(
            enabled: index == value,
            child: pages[value] ?? const SizedBox.shrink(),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth:
                      MediaQuery.orientationOf(context) == Orientation.landscape
                      ? 600
                      : 480,
                ),
                child: Padding(
                  padding: isTablet
                      ? EdgeInsets.fromLTRB(16, 0, 16, 12)
                      : EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: FloatingNavBar(
                    selectedIndex: index,
                    onSelect: _onSelect,
                    showUpdateDot:
                        ref.watch(unreadFollowUpdateCountProvider) > 0,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    return isAndroid ? DoubleBackExitScope(child: scaffold) : scaffold;
  }
}
