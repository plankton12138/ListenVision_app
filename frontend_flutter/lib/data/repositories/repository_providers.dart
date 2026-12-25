import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/dio_client.dart';
import '../../core/storage/shared_storage_service.dart';
import '../../core/utils/file_picker_helper.dart';
import '../../models/cached_track.dart';
import '../../models/download_task.dart';
import '../../services/bilibili_api_service.dart';
import '../database/app_database.dart';
import '../database/download_task_dao.dart';
import '../database/local_music_database.dart';
import '../database/play_history_dao.dart';
import '../database/playlist_dao.dart';
import '../database/track_dao.dart';
import 'download_repository.dart';
import 'history_repository.dart';
import 'local_music_repository.dart';
import 'playlist_repository.dart';
import 'track_repository.dart';

// ==================== 数据库与存储 Providers ====================

/// AppDatabase Provider（单例）
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  return AppDatabase.instance;
});

/// LocalMusicDatabase Provider（单例）
final localMusicDatabaseProvider = Provider<LocalMusicDatabase>((ref) {
  return LocalMusicDatabase.instance;
});

/// TrackDao Provider
final trackDaoProvider = Provider<TrackDao>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return TrackDao(db);
});

/// DownloadTaskDao Provider
final downloadTaskDaoProvider = Provider<DownloadTaskDao>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return DownloadTaskDao(db);
});

/// PlayHistoryDao Provider
final playHistoryDaoProvider = Provider<PlayHistoryDao>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return PlayHistoryDao(db);
});

/// PlaylistDao Provider
final playlistDaoProvider = Provider<PlaylistDao>((ref) {
  final db = ref.watch(appDatabaseProvider);
  return PlaylistDao(db);
});

/// SharedStorageService Provider（全局唯一规范定义）
final sharedStorageServiceProvider = Provider<SharedStorageService>((ref) {
  return SharedStorageService.instance;
});

// ==================== Repository Providers ====================

/// TrackRepository Provider
///
/// 核心仓库，实现"本地优先，网络回源"原则。
/// 所有音频数据的读取都应通过此 Provider。
final trackRepositoryProvider = Provider<TrackRepository>((ref) {
  final repository = TrackRepository(
    db: ref.watch(appDatabaseProvider),
    bilibiliApi: ref.watch(bilibiliApiServiceProvider),
    trackDao: ref.watch(trackDaoProvider),
    downloadTaskDao: ref.watch(downloadTaskDaoProvider),
  );

  // 当 Provider 被销毁时释放资源
  ref.onDispose(repository.dispose);

  return repository;
});

/// DownloadRepository Provider
///
/// 下载仓库，管理下载任务的创建、执行和状态同步。
final downloadRepositoryProvider = Provider<DownloadRepository>((ref) {
  final repository = DownloadRepository(
    db: ref.watch(appDatabaseProvider),
    bilibiliApi: ref.watch(bilibiliApiServiceProvider),
    trackDao: ref.watch(trackDaoProvider),
    downloadTaskDao: ref.watch(downloadTaskDaoProvider),
  );

  // 当 Provider 被销毁时释放资源
  ref.onDispose(repository.dispose);

  return repository;
});

/// PlayHistoryRepository Provider
final playHistoryRepositoryProvider = Provider<PlayHistoryRepository>((ref) {
  final repository = PlayHistoryRepository(
    db: ref.watch(appDatabaseProvider),
    dao: ref.watch(playHistoryDaoProvider),
  );
  ref.onDispose(repository.dispose);
  return repository;
});

/// PlaylistRepository Provider
final playlistRepositoryProvider = Provider<PlaylistRepository>((ref) {
  return PlaylistRepository(
    db: ref.watch(appDatabaseProvider),
    playlistDao: ref.watch(playlistDaoProvider),
    dio: ref.watch(apiDioProvider),
  );
});

/// LocalMusicRepository Provider
final localMusicRepositoryProvider = Provider<LocalMusicRepository>((ref) {
  return LocalMusicRepository(
    database: ref.watch(localMusicDatabaseProvider),
  );
});

// ==================== Stream Providers ====================

/// 下载进度事件流 Provider
///
/// 用于监听所有下载任务的进度变化。
/// UI 可以监听此 Provider 来更新下载进度。
final downloadProgressStreamProvider = StreamProvider.autoDispose((ref) {
  final repository = ref.watch(downloadRepositoryProvider);
  return repository.progressStream;
});

// ==================== Future Providers（便捷查询） ====================

/// 获取 Track by BVID
///
/// 使用 family 修饰符支持参数化查询。
/// 示例: ref.watch(trackByBvidProvider('BVxxx'))
final trackByBvidProvider = FutureProvider.autoDispose
    .family<CachedTrack?, String>((ref, bvid) async {
      final repository = ref.watch(trackRepositoryProvider);
      return await repository.getTrackBySourceId(bvid);
    });

/// 获取所有已下载的 Tracks
final downloadedTracksProvider = FutureProvider.autoDispose((ref) async {
  final repository = ref.watch(trackRepositoryProvider);
  return await repository.getDownloadedTracks();
});

/// 获取所有收藏的 CachedTrack 实体列表（与 FavoriteTracksNotifier 的 favoriteTracksProvider 区分）
final favoriteCachedTracksProvider = FutureProvider.autoDispose((ref) async {
  final repository = ref.watch(trackRepositoryProvider);
  return await repository.getFavoriteTracks();
});

/// 获取最近播放的 Tracks
final recentlyPlayedTracksProvider = FutureProvider.autoDispose((ref) async {
  final repository = ref.watch(trackRepositoryProvider);
  return await repository.getRecentlyPlayed();
});

/// 获取所有下载任务
final downloadTasksProvider = FutureProvider.autoDispose((ref) async {
  final repository = ref.watch(downloadRepositoryProvider);
  return await repository.getAllTasks();
});

/// 获取活跃下载任务
final activeDownloadTasksProvider = FutureProvider.autoDispose((ref) async {
  final repository = ref.watch(downloadRepositoryProvider);
  return await repository.getActiveTasks();
});

/// 检查指定 BVID 是否已下载
final isTrackDownloadedProvider = FutureProvider.autoDispose
    .family<bool, String>((ref, bvid) async {
      final repository = ref.watch(trackRepositoryProvider);
      return await repository.isDownloaded(bvid);
    });

/// 根据 Track ID 获取下载任务
final downloadTaskByTrackIdProvider = FutureProvider.autoDispose
    .family<DownloadTask?, int>((ref, trackId) async {
      final repository = ref.watch(downloadRepositoryProvider);
      return await repository.getTaskByTrackId(trackId);
    });

// ==================== Utility Providers ====================

/// FilePickerService Provider
///
/// 文件选择服务，用于选择本地音频文件
final filePickerServiceProvider = Provider<FilePickerService>((ref) {
  return FilePickerService();
});
