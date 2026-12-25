import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/utils/app_logger.dart';
import 'presentation/routes/router.dart';
import 'presentation/theme/light_mode.dart';
import 'presentation/theme/dark_mode.dart';
import 'presentation/viewmodels/system/theme_viewmodel.dart';
import 'presentation/widgets/common/network_status_listener.dart';
import 'services/download_integrity_service.dart';
import 'services/background_audio_service.dart';
import 'presentation/viewmodels/player/playback_viewmodel.dart';
import 'data/repositories/repository_providers.dart';

/// App 入口，由 ProviderScope 包裹
class App extends ConsumerStatefulWidget {
  const App({super.key});

  /// 全局 ScaffoldMessenger Key，供 ViewModel 等无 Context 的层显示 SnackBar
  static final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();

  @override
  ConsumerState<App> createState() => _AppState();
}

class _AppState extends ConsumerState<App> {
  DownloadIntegrityService? _downloadIntegrityService;
  DateTime? _lastPositionEventAt;

  @override
  void initState() {
    super.initState();
    // 启动下载完整性服务（本地优先播放策略的基础）
    // Web 平台不支持本地文件系统下载目录校验，跳过避免启动报错。
    if (!kIsWeb) {
      _downloadIntegrityService = DownloadIntegrityService(
        ref.read(trackDaoProvider),
      );
      _downloadIntegrityService!.start();
      AppLogger.info('App', 'DownloadIntegrityService 已启动');
    }
  }

  @override
  void dispose() {
    _downloadIntegrityService?.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(themeViewModelProvider);
    final background = ref.watch(backgroundAudioServiceProvider);

    void syncBackgroundState(PlaybackState fullState) {
      _lastPositionEventAt = DateTime.now();
      background.update({
        'hasContent': fullState.currentPlayable != null,
        'title': fullState.title,
        'artist': fullState.artist,
        'album': fullState.albumTitle,
        'playing': fullState.isPlaying,
        'loading': fullState.isLoading,
        'position': fullState.position.inMilliseconds,
        'duration': fullState.duration?.inMilliseconds ?? 0,
        'speed': fullState.speed,
      });
    }

    // 仅在离散播放状态变化时同步系统通知，避免每秒刷屏触发原生服务更新。
    ref.listen(
      playbackViewModelProvider.select(
        (s) => (
          id: s.currentPlayable?.id,
          title: s.title,
          artist: s.artist,
          album: s.albumTitle,
          playing: s.isPlaying,
          loading: s.isLoading,
          duration: s.duration?.inMilliseconds ?? 0,
          speed: s.speed,
          error: s.errorMessage,
        ),
      ),
      (_, _) {
        syncBackgroundState(ref.read(playbackViewModelProvider));
      },
    );

    // 仅在播放进度发生超过 2 秒的跳转（如手动拖动进度条或断点恢复）时同步位置。
    ref.listen(
      playbackViewModelProvider.select(
        (s) =>
            (id: s.currentPlayable?.id, positionMs: s.position.inMilliseconds),
      ),
      (previous, next) {
        final now = DateTime.now();
        final lastAt = _lastPositionEventAt;
        _lastPositionEventAt = now;
        if (previous == null || next.id == null || previous.id != next.id) {
          return;
        }
        final fullState = ref.read(playbackViewModelProvider);
        final elapsedMs = lastAt != null
            ? now.difference(lastAt).inMilliseconds
            : 0;
        final expectedDeltaMs = fullState.isPlaying
            ? (elapsedMs * fullState.speed).round()
            : 0;
        final actualDeltaMs = next.positionMs - previous.positionMs;
        if ((actualDeltaMs - expectedDeltaMs).abs() > 2000) {
          syncBackgroundState(fullState);
        }
      },
    );

    // 监听主题变化日志
    ref.listen<AppThemeMode>(themeViewModelProvider, (previous, next) {
      AppLogger.debug(
        'App',
        'Theme changed: ${previous?.name} -> ${next.name}',
      );
    });

    return MaterialApp.router(
      title: 'ListenVision',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: App.scaffoldMessengerKey,
      themeMode: themeMode.flutterThemeMode,
      theme: lightMode,
      darkTheme: darkMode,
      routerConfig: routerConfig,
      builder: (context, child) {
        return NetworkStatusListener(child: child ?? const SizedBox());
      },
    );
  }
}
