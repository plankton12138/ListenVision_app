import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:listenvision/core/utils/permission_helper.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/state/state_utils.dart';
import '../../../core/utils/app_logger.dart';
import '../../../data/repositories/playlist_repository.dart';
import '../../../data/repositories/repository_providers.dart';
import '../../../models/audio.dart';
import '../../../models/cached_track.dart'; // TrackAvailability
import '../../../models/local_audio.dart';
import '../../../models/local_playable.dart';
import '../../../models/online_playable.dart';
import '../../../models/playable_audio.dart';
import '../../../models/playlist.dart';
import '../player/playback_viewmodel.dart';
import '../player/queue_viewmodel.dart';
import '../system/download_viewmodel.dart';
import 'favorite_tracks_notifier.dart';
import 'local_music_viewmodel.dart';
import 'playlist_viewmodel.dart';

part 'playlist_detail_viewmodel.freezed.dart';
part 'playlist_detail_viewmodel.g.dart';

/// 歌单详情状态
@freezed
abstract class PlaylistDetailState with _$PlaylistDetailState {
  /// 初始状态
  const factory PlaylistDetailState.initial() = PlaylistDetailStateInitial;

  /// 加载中
  const factory PlaylistDetailState.loading() = PlaylistDetailStateLoading;

  /// 已加载
  const factory PlaylistDetailState.loaded({
    required Playlist playlist,
    required List<PlaylistItem> items,
    @Default(false) bool isOwner,
  }) = PlaylistDetailStateLoaded;

  /// 错误
  const factory PlaylistDetailState.error({required String message}) =
      PlaylistDetailStateError;
}

/// 批量操作状态
@freezed
abstract class BatchOperationState with _$BatchOperationState {
  const factory BatchOperationState({
    @Default(false) bool isInBatchMode,
    @Default({}) Set<String> selectedBvids,
    @Default(0) int totalItems,
  }) = _BatchOperationState;

  const BatchOperationState._();

  bool get hasSelection => selectedBvids.isNotEmpty;
  int get selectedCount => selectedBvids.length;
  bool get isAllSelected => selectedCount == totalItems && totalItems > 0;
}

/// 批量操作结果
@freezed
abstract class BatchOperationResult with _$BatchOperationResult {
  const factory BatchOperationResult({
    required int success,
    required int failed,
    @Default([]) List<String> failedItems,
  }) = _BatchOperationResult;

  const BatchOperationResult._();

  bool get isAllSuccess => failed == 0;
  bool get isPartialSuccess => success > 0 && failed > 0;
  bool get isAllFailed => success == 0 && failed > 0;
}

/// 歌单详情 ViewModel（Riverpod 3.0 AsyncNotifier 模式）
///
/// 负责单个歌单的详情展示和管理
@riverpod
class PlaylistDetailViewModel extends _$PlaylistDetailViewModel {
  PlaylistRepository? _repository;

  // Undo 删除相关字段（按 bvid 跟踪，支持并发删除与撤销）
  final Map<
    String,
    ({Timer timer, PlaylistItem item, int index, Future<void> Function() commit})
  >
  _pendingRemovals = {};
  final List<String> _pendingRemovalOrder = [];

  // 批量操作状态
  final _batchState = ValueNotifier<BatchOperationState>(
    const BatchOperationState(),
  );

  /// 已失效条目的 BVID 集合
  final _expiredBvids = ValueNotifier<Set<String>>({});

  /// 获取失效条目状态监听器
  ValueNotifier<Set<String>> get expiredBvidsNotifier => _expiredBvids;

  /// 获取当前失效条目 BVID 集合
  Set<String> get expiredBvids => _expiredBvids.value;

  /// 获取批量操作状态监听器
  ValueNotifier<BatchOperationState> get batchStateNotifier => _batchState;

  /// 获取当前批量操作状态
  BatchOperationState get batchState => _batchState.value;

  @override
  Future<PlaylistDetailState> build(String playlistId) async {
    _repository = ref.watch(playlistRepositoryProvider);
    ref.onDispose(() {
      final pendingCommits = <Future<void> Function()>[];
      for (final entry in _pendingRemovals.values) {
        entry.timer.cancel();
        pendingCommits.add(entry.commit);
      }
      _pendingRemovals.clear();
      _pendingRemovalOrder.clear();
      _batchState.dispose();
      _expiredBvids.dispose();
      for (final commit in pendingCommits) {
        unawaited(Future.microtask(commit));
      }
    });
    return await _fetchDetail(playlistId);
  }

  /// 计算已失效条目的 BVID 集合
  ///
  /// 根据 CachedTrack.availability 判断哪些条目已完全不可用。
  Future<void> _computeExpiredBvids(List<PlaylistItem> items) async {
    try {
      final trackDao = ref.read(trackDaoProvider);
      final tracks = await trackDao.getBySourceIds(
        items.map((item) => item.bvid),
      );
      if (!ref.mounted) return;
      final expired = <String>{};
      for (final item in items) {
        if (item.bvid.isEmpty) continue;
        final track = tracks[item.bvid];
        if (track != null &&
            track.availability == TrackAvailability.completelyUnavailable) {
          expired.add(item.bvid);
        }
      }
      _expiredBvids.value = expired;
    } catch (error) {
      AppLogger.warn('PlaylistDetailViewModel', '检测曲目状态失败: $error');
    }
  }

  /// 拉取歌单详情（不直接修改 state，便于 build() 与 refresh() 共用）
  Future<PlaylistDetailState> _fetchDetail(String playlistId) async {
    // favorites 系统歌单：优先使用本地 tracks.is_favorite 数据
    // 因为收藏是本地优先的，后端 playlist_items 表可能与本地不一致
    if (playlistId == Playlist.favorites.id) {
      try {
        AppLogger.info('PlaylistDetailViewModel', '加载我喜欢歌单（本地优先）: $playlistId');
        final trackDao = ref.read(trackDaoProvider);
        final tracks = await trackDao.getFavoriteTracks();
        final items = <PlaylistItem>[];
        for (var i = 0; i < tracks.length; i++) {
          final t = tracks[i];
          final bvid = t.bvid ?? t.sourceId;

          // 改进本地音频的元数据显示：如果标题是默认值，尝试从文件名提取
          var title = t.title;
          var artist = t.artist;
          if (t.localPath != null && t.localPath!.isNotEmpty) {
            if (title == '未知标题' || title.isEmpty) {
              // 从文件路径提取文件名（不含扩展名）作为标题
              final fileName = path.basenameWithoutExtension(t.localPath!);
              title = fileName.isNotEmpty ? fileName : '未知标题';
            }
            if (artist == null || artist.isEmpty || artist == '未知艺术家') {
              artist = '未知艺术家';
            }
          }

          items.add(
            PlaylistItem(
              playlistId: playlistId,
              bvid: bvid,
              title: title,
              artist: artist,
              duration: t.duration,
              coverUrl: t.coverUrl,
              localPath: t.localPath,
              position: i,
              addedAt: t.addedAt,
            ),
          );
        }

        final newState = PlaylistDetailState.loaded(
          playlist: Playlist.favorites.copyWith(itemCount: items.length),
          items: items,
          isOwner: false,
        );

        await _computeExpiredBvids(items);
        AppLogger.info('PlaylistDetailViewModel', '加载我喜欢成功: ${items.length}首');
        return newState;
      } catch (e) {
        AppLogger.error('PlaylistDetailViewModel', '加载我喜欢失败: $e');
        return PlaylistDetailState.error(message: e.toString());
      }
    }

    // 其他歌单：从本地数据库获取
    try {
      AppLogger.info('PlaylistDetailViewModel', '加载歌单详情: $playlistId');

      final playlistDetail = await _repository!.getPlaylistDetail(playlistId);
      final playlist = playlistDetail.playlist;
      final items = playlistDetail.items;

      // 检查所有权（用户歌单即为所有者）
      final isOwner = playlist.isUserPlaylist;

      final newState = PlaylistDetailState.loaded(
        playlist: playlist,
        items: items,
        isOwner: isOwner,
      );

      await _computeExpiredBvids(items);

      AppLogger.info('PlaylistDetailViewModel', '加载歌单详情成功: ${items.length}首');
      return newState;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '加载歌单详情失败: $e');
      return PlaylistDetailState.error(message: e.toString());
    }
  }

  /// 刷新详情
  Future<void> refresh() async {
    if (!ref.mounted) return;
    state = const AsyncLoading();
    final result = await _fetchDetail(playlistId);
    if (!ref.mounted) return;
    state = AsyncData(result);
  }

  /// 移除歌单项（延迟 3 秒持久化，支持撤销）
  Future<bool> removeItem(String bvid) async {
    final currentPlaylistId = state.valueOrNull?.maybeWhen(
      loaded: (playlist, _, _) => playlist.id,
      orElse: () => null,
    );
    if (currentPlaylistId == null) return false;

    try {
      AppLogger.info('PlaylistDetailViewModel', '移除歌单项: $bvid');

      final currentState = state.valueOrNull;
      if (currentState is! PlaylistDetailStateLoaded) return false;

      final index = currentState.items.indexWhere((item) => item.bvid == bvid);
      if (index == -1) return false;

      final removedItem = currentState.items[index];

      // 取消同 bvid 旧的延迟任务（如有）
      _pendingRemovals.remove(bvid)?.timer.cancel();
      _pendingRemovalOrder.remove(bvid);

      // 乐观更新：立即从本地列表移除
      final updatedItems = currentState.items
          .where((item) => item.bvid != bvid)
          .toList();
      final updatedPlaylist = currentState.playlist.copyWith(
        itemCount: updatedItems.length,
      );

      if (!ref.mounted) return false;
      state = AsyncData(
        currentState.copyWith(playlist: updatedPlaylist, items: updatedItems),
      );

      final isFavorites = currentPlaylistId == Playlist.favorites.id;
      final repo = _repository;
      final trackDao = isFavorites ? ref.read(trackDaoProvider) : null;
      final trackRepo = isFavorites ? ref.read(trackRepositoryProvider) : null;
      final favoriteNotifier = isFavorites
          ? ref.read(favoriteTracksProvider.notifier)
          : null;

      Future<void> commit() async {
        try {
          if (isFavorites) {
            if (favoriteNotifier != null && favoriteNotifier.ref.mounted) {
              await favoriteNotifier.setFavorite(bvid, false);
            } else if (trackDao != null && trackRepo != null) {
              final track = await trackDao.getBySourceId(bvid);
              if (track != null) {
                await trackRepo.toggleFavorite(track.id, false);
              }
            }
            AppLogger.info('PlaylistDetailViewModel', '已从我喜欢移除曲目：$bvid');
          } else if (repo != null) {
            await repo.removePlaylistItem(
              playlistId: currentPlaylistId,
              bvid: bvid,
            );
            if (ref.mounted) {
              ref.invalidate(playlistListProvider);
            }
            AppLogger.info('PlaylistDetailViewModel', '已持久化删除歌单项：$bvid');
          }
        } catch (e) {
          AppLogger.error('PlaylistDetailViewModel', '持久化移除歌单项失败: $bvid, $e');
        }
      }

      AppLogger.info('PlaylistDetailViewModel', '标记删除歌单项（3s后持久化）：$bvid');

      final timer = Timer(const Duration(seconds: 3), () async {
        _pendingRemovals.remove(bvid);
        _pendingRemovalOrder.remove(bvid);
        await commit();
      });

      _pendingRemovals[bvid] = (
        timer: timer,
        item: removedItem,
        index: index,
        commit: commit,
      );
      _pendingRemovalOrder.add(bvid);

      return true;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '移除歌单项失败: $e');
      return false;
    }
  }

  /// 撤销最近一次删除（歌单项）
  void undoRemove([String? bvid]) {
    final targetBvid =
        bvid ??
        (_pendingRemovalOrder.isNotEmpty ? _pendingRemovalOrder.last : null);
    if (targetBvid == null) return;

    final pending = _pendingRemovals.remove(targetBvid);
    _pendingRemovalOrder.remove(targetBvid);
    if (pending == null) return;

    pending.timer.cancel();

    final currentState = state.valueOrNull;
    if (currentState is! PlaylistDetailStateLoaded) return;

    final updatedItems = List<PlaylistItem>.from(currentState.items);
    final insertIndex = pending.index.clamp(0, updatedItems.length);
    updatedItems.insert(insertIndex, pending.item);

    // 修复 position
    for (var i = 0; i < updatedItems.length; i++) {
      updatedItems[i] = updatedItems[i].copyWith(position: i);
    }

    final updatedPlaylist = currentState.playlist.copyWith(
      itemCount: updatedItems.length,
    );

    if (!ref.mounted) return;
    state = AsyncData(
      currentState.copyWith(playlist: updatedPlaylist, items: updatedItems),
    );

    AppLogger.info('PlaylistDetailViewModel', '已撤销删除歌单项: $targetBvid');
  }

  /// 播放全部
  ///
  /// 返回 `Future<bool>` 便于页面显示加载状态：
  /// ```dart
  /// onPressed: () async {
  ///   final success = await viewModel.playAll();
  ///   if (!success) {
  ///     ScaffoldMessenger.of(context).showSnackBar(
  ///       const SnackBar(content: Text('播放失败')),
  ///     );
  ///   }
  /// }
  /// ```
  Future<bool> playAll() async {
    final items = state.valueOrNull?.maybeWhen(
      loaded: (_, items, _) => items,
      orElse: () => null,
    );
    if (items == null || items.isEmpty) return false;

    try {
      AppLogger.info('PlaylistDetailViewModel', '播放全部: ${items.length}首');

      // 构建队列（过滤掉本地音乐，只处理在线音频）
      final queueItems = <PlayableAudio>[];

      for (final item in items) {
        final bvid = item.bvid;
        final localPath = item.localPath;

        // 如果有本地路径，跳过（本地音乐由另一套逻辑处理）
        if (localPath != null && localPath.isNotEmpty) {
          continue;
        }

        // 如果有 bvid，创建在线可播放对象
        if (bvid.isNotEmpty) {
          // 创建 Audio 对象
          final audio = Audio(
            id: bvid,
            title: item.title ?? '未知标题',
            artist: item.artist,
            albumTitle: item.albumTitle,
            duration: item.duration,
            coverUrl: item.coverUrl,
          );

          final playable = OnlinePlayable.withProxyUrl(audio);
          queueItems.add(playable);
        }
      }

      if (queueItems.isEmpty) {
        AppLogger.warn('PlaylistDetailViewModel', '没有可播放的在线音频');
        return false;
      }

      // 替换队列
      await ref
          .read(queueViewModelProvider.notifier)
          .setQueue(queueItems, initialIndex: 0);

      // 开始播放第一首
      final firstItem = queueItems.first;
      await ref
          .read(playbackViewModelProvider.notifier)
          .play(firstItem, index: 0);

      return true;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '播放全部失败: $e');
      return false;
    }
  }

  /// 点击单首歌曲播放
  ///
  /// 返回 `Future<bool>` 便于页面显示加载状态：
  /// ```dart
  /// onTap: () async {
  ///   final success = await viewModel.playItem(item.bvid);
  ///   if (!success) {
  ///     // 处理失败情况
  ///   }
  /// }
  /// ```
  Future<bool> playItem(String bvid) async {
    final currentState = state.valueOrNull;
    if (currentState == null) return false;

    final items = currentState.maybeWhen(
      loaded: (_, items, _) => items,
      orElse: () => null,
    );
    if (items == null || items.isEmpty) return false;

    // 找到当前点击歌曲的索引
    final startIndex = items.indexWhere((item) => item.bvid == bvid);
    if (startIndex == -1) {
      AppLogger.warn('PlaylistDetailViewModel', '未找到歌曲: bvid=$bvid');
      return false;
    }

    final clickedItem = items[startIndex];

    // 如果是本地音乐，返回 false（由页面层处理）
    if (clickedItem.localPath != null && clickedItem.localPath!.isNotEmpty) {
      AppLogger.debug('PlaylistDetailViewModel', '跳过本地音乐，由页面层处理');
      return false;
    }

    try {
      AppLogger.info(
        'PlaylistDetailViewModel',
        '播放歌曲: bvid=$bvid, 索引=$startIndex',
      );

      // 获取本地音乐列表（用于匹配本地路径）
      final localMusicState = ref.read(localMusicViewModelProvider);

      // 构建完整队列（包含所有歌曲），同时追踪目标曲目在过滤后队列中的索引
      final queueItems = <PlayableAudio>[];
      int targetIndex = -1;
      for (int i = 0; i < items.length; i++) {
        final item = items[i];
        final itemBvid = item.bvid;
        final localPath = item.localPath;

        // 本地音乐：转换为 LocalPlayable
        if (localPath != null && localPath.isNotEmpty) {
          // 从本地音乐库查找对应的 LocalAudio
          final localAudio = localMusicState.whenOrNull(
            data: (data) => data.map(
              initial: (_) => null as LocalAudio?,
              loading: (_) => null as LocalAudio?,
              loaded: (data) {
                // 手动查找匹配的音频
                for (final audio in data.audios) {
                  if (audio.filePath == localPath) {
                    return audio;
                  }
                }
                return null as LocalAudio?;
              },
              importing: (_) => null as LocalAudio?,
              error: (_) => null as LocalAudio?,
            ),
          );

          if (localAudio != null) {
            if (i == startIndex) {
              targetIndex = queueItems.length;
            }
            queueItems.add(LocalPlayable.fromAudio(localAudio));
          }
          continue;
        }

        // 在线音乐：创建 OnlinePlayable
        if (itemBvid.isNotEmpty) {
          final audio = Audio(
            id: itemBvid,
            title: item.title ?? '未知标题',
            artist: item.artist,
            albumTitle: item.albumTitle,
            duration: item.duration,
            coverUrl: item.coverUrl,
            cid: item.cid,
          );

          if (i == startIndex) {
            targetIndex = queueItems.length;
          }
          final playable = OnlinePlayable.withProxyUrl(audio);
          queueItems.add(playable);
        }
      }

      if (queueItems.isEmpty ||
          targetIndex < 0 ||
          targetIndex >= queueItems.length) {
        AppLogger.warn('PlaylistDetailViewModel', '没有可播放的音频或目标歌曲不在队列中');
        return false;
      }

      // 替换队列（从过滤后队列中的目标索引开始）
      await ref
          .read(queueViewModelProvider.notifier)
          .setQueue(queueItems, initialIndex: targetIndex);

      if (!ref.mounted) return false;

      // 播放点击的歌曲（使用 targetIndex）
      final clickedPlayable = queueItems[targetIndex];
      await ref
          .read(playbackViewModelProvider.notifier)
          .play(clickedPlayable, index: targetIndex);

      return true;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '播放歌曲失败: $e');
      return false;
    }
  }

  /// 批量下载歌单中的音频
  ///
  /// 返回成功添加的下载任务数量
  Future<int> downloadAllItems() async {
    final items = state.valueOrNull?.maybeWhen(
      loaded: (_, items, _) => items,
      orElse: () => null,
    );
    if (items == null || items.isEmpty) return 0;

    int addedCount = 0;
    int skippedLocal = 0;
    int skippedNoBvid = 0;

    try {
      AppLogger.info('PlaylistDetailViewModel', '批量下载: ${items.length}首');

      final downloadDir = await _getDownloadDirectory();
      if (!ref.mounted) return 0;
      final downloadNotifier = ref.read(downloadViewModelProvider.notifier);

      for (final item in items) {
        // 跳过本地音乐
        if (item.localPath?.isNotEmpty == true) {
          skippedLocal++;
          continue;
        }

        // 跳过没有 bvid 的项
        if (item.bvid.isEmpty) {
          skippedNoBvid++;
          continue;
        }

        // 添加到下载队列
        try {
          final sanitizedTitle = _sanitizeTitle(item.title ?? '未知');
          final savePath = '$downloadDir$sanitizedTitle.mp3';

          await downloadNotifier.addDownload(
            bvid: item.bvid,
            savePath: savePath,
            title: item.title,
            artist: item.artist,
            coverUrl: item.coverUrl,
          );
          addedCount++;
        } catch (e) {
          // 任务已存在或其他错误，继续处理下一项
          AppLogger.debug('PlaylistDetailViewModel', '跳过下载: ${item.bvid} - $e');
        }
      }

      AppLogger.info(
        'PlaylistDetailViewModel',
        '批量下载完成: 添加$addedCount, 跳过本地$skippedLocal, 跳过无BVID$skippedNoBvid',
      );

      return addedCount;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '批量下载失败: $e');
      return addedCount;
    }
  }

  Future<String> _getDownloadDirectory() async {
    try {
      if (!await PermissionHelper.requestManageStoragePermission()) {
        throw const FileSystemException('需要存储权限才能保存到下载目录');
      }
      final downloadDir = await getDownloadsDirectory();
      if (downloadDir == null) {
        throw Exception('系统下载目录不可用');
      }

      final appDownloadDir = Directory(
        '${downloadDir.path}${path.separator}ListenVision',
      );
      if (!await appDownloadDir.exists()) {
        await appDownloadDir.create(recursive: true);
      }

      return '${appDownloadDir.path}${path.separator}';
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '获取下载目录失败: $e');
      try {
        final docDir = await getApplicationDocumentsDirectory();
        final fallbackDir = Directory(
          '${docDir.path}${path.separator}Downloads',
        );
        if (!await fallbackDir.exists()) {
          await fallbackDir.create(recursive: true);
        }
        return '${fallbackDir.path}${path.separator}';
      } catch (e) {
        AppLogger.error('PlaylistDetailViewModel', '获取备用目录失败: $e');
        return '';
      }
    }
  }

  String _sanitizeTitle(String input) {
    const pattern =
        r'[^\u4e00-\u9fa5a-zA-Z0-9\s（）\(\)【】\[\]{}《》《》""'
        '·！？，。：；、—…]';
    final sanitized = input.replaceAll(RegExp(pattern), '');
    return sanitized.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 更新歌单信息
  Future<bool> updatePlaylist({
    String? name,
    String? description,
    String? coverUrl,
  }) async {
    final currentPlaylistId = state.valueOrNull?.maybeWhen(
      loaded: (playlist, _, _) => playlist.id,
      orElse: () => null,
    );
    if (currentPlaylistId == null) return false;

    try {
      AppLogger.info('PlaylistDetailViewModel', '更新歌单: $currentPlaylistId');

      final updatedPlaylist = await _repository!.updatePlaylist(
        id: currentPlaylistId,
        name: name,
        description: description,
        coverUrl: coverUrl,
      );

      if (updatedPlaylist != null) {
        if (!ref.mounted) return true;
        final currentState = state.valueOrNull;
        if (currentState is PlaylistDetailStateLoaded) {
          final newState = currentState.copyWith(playlist: updatedPlaylist);
          state = AsyncData(newState);
        }

        // 触发 PlaylistListNotifier 刷新以同步歌单库列表
        ref.invalidate(playlistListProvider);
        AppLogger.info('PlaylistDetailViewModel', '更新歌单成功');
        return true;
      }
      return false;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '更新歌单失败: $e');
      return false;
    }
  }

  /// 删除歌单
  Future<bool> deletePlaylist() async {
    final currentPlaylistId = state.valueOrNull?.maybeWhen(
      loaded: (playlist, _, _) => playlist.id,
      orElse: () => null,
    );
    if (currentPlaylistId == null) return false;

    try {
      AppLogger.info('PlaylistDetailViewModel', '删除歌单: $currentPlaylistId');

      await _repository!.deletePlaylist(currentPlaylistId);

      // 触发 PlaylistListNotifier 刷新以同步歌单库列表
      if (ref.mounted) {
        ref.invalidate(playlistListProvider);
      }
      AppLogger.info('PlaylistDetailViewModel', '删除歌单成功');
      return true;
    } catch (e) {
      AppLogger.error('PlaylistDetailViewModel', '删除歌单失败: $e');
      return false;
    }
  }

  // ==================== 批量操作功能 ====================

  /// 进入批量操作模式
  void enterBatchMode() {
    final items =
        state.valueOrNull?.maybeWhen(
          loaded: (_, items, _) => items,
          orElse: () => <PlaylistItem>[],
        ) ??
        [];

    _batchState.value = BatchOperationState(
      isInBatchMode: true,
      totalItems: items.length,
    );
    AppLogger.info('PlaylistDetailViewModel', '进入批量模式: ${items.length}项');
  }

  /// 退出批量操作模式
  void exitBatchMode() {
    _batchState.value = const BatchOperationState();
    AppLogger.info('PlaylistDetailViewModel', '退出批量模式');
  }

  /// 切换项目的选中状态
  void toggleSelection(String bvid) {
    final current = _batchState.value;
    final selected = Set<String>.from(current.selectedBvids);

    if (selected.contains(bvid)) {
      selected.remove(bvid);
    } else {
      selected.add(bvid);
    }

    _batchState.value = current.copyWith(selectedBvids: selected);
  }

  /// 全选/取消全选
  void toggleSelectAll() {
    final current = _batchState.value;

    if (current.isAllSelected) {
      // 取消全选
      _batchState.value = current.copyWith(selectedBvids: {});
    } else {
      // 全选
      final items =
          state.valueOrNull?.maybeWhen(
            loaded: (_, items, _) => items,
            orElse: () => <PlaylistItem>[],
          ) ??
          [];
      final allBvids = items.map((i) => i.bvid).toSet();
      _batchState.value = current.copyWith(selectedBvids: allBvids);
    }
  }

  /// 批量移除选中的项目
  Future<BatchOperationResult> batchRemoveItems(List<String> bvids) async {
    final currentPlaylistId = state.valueOrNull?.maybeWhen(
      loaded: (playlist, _, _) => playlist.id,
      orElse: () => null,
    );

    if (currentPlaylistId == null) {
      return BatchOperationResult(
        success: 0,
        failed: bvids.length,
        failedItems: bvids,
      );
    }

    final isFavorites = currentPlaylistId == Playlist.favorites.id;
    final trackDao = isFavorites ? ref.read(trackDaoProvider) : null;
    final favoriteNotifier = isFavorites
        ? ref.read(favoriteTracksProvider.notifier)
        : null;

    int success = 0;
    int failed = 0;
    final failedItems = <String>[];
    final succeededItems = <String>{};

    AppLogger.info('PlaylistDetailViewModel', '开始批量移除: ${bvids.length}项');

    for (final bvid in bvids) {
      try {
        bool result;
        if (isFavorites) {
          final track = await trackDao!.getBySourceId(bvid);
          if (track != null) {
            await favoriteNotifier!.setFavorite(bvid, false);
            result = true;
          } else {
            result = false;
          }
        } else {
          result = await _repository!.removePlaylistItem(
            playlistId: currentPlaylistId,
            bvid: bvid,
          );
        }

        if (result) {
          success++;
          succeededItems.add(bvid);
        } else {
          failed++;
          failedItems.add(bvid);
        }
      } catch (e) {
        failed++;
        failedItems.add(bvid);
        AppLogger.error('PlaylistDetailViewModel', '批量移除失败: $bvid, $e');
      }
    }

    if (!ref.mounted) {
      return BatchOperationResult(
        success: success,
        failed: failed,
        failedItems: failedItems,
      );
    }

    // 更新本地状态 - 仅移除成功项，保留失败项
    if (success > 0) {
      final currentState = state.valueOrNull;
      int remainingCount = (_batchState.value.totalItems - success).clamp(
        0,
        _batchState.value.totalItems,
      );
      if (currentState is PlaylistDetailStateLoaded) {
        final updatedItems = currentState.items
            .where((item) => !succeededItems.contains(item.bvid))
            .toList();
        remainingCount = updatedItems.length;
        final updatedPlaylist = currentState.playlist.copyWith(
          itemCount: updatedItems.length,
        );

        state = AsyncData(
          currentState.copyWith(playlist: updatedPlaylist, items: updatedItems),
        );
      }

      // 同步更新批量状态中的总数和清空选中
      _batchState.value = _batchState.value.copyWith(
        totalItems: remainingCount,
        selectedBvids: {},
      );

      // 触发歌单列表刷新
      if (!isFavorites) {
        ref.invalidate(playlistListProvider);
      }
    }

    AppLogger.info('PlaylistDetailViewModel', '批量移除完成: 成功$success, 失败$failed');

    return BatchOperationResult(
      success: success,
      failed: failed,
      failedItems: failedItems,
    );
  }

  // ==================== 排序与重排功能 ====================

  /// 拖拽重排
  Future<void> reorderItems(int oldIndex, int newIndex) async {
    final current = state.valueOrNull?.maybeWhen(
      loaded: (_, items, _) => items,
      orElse: () => null,
    );
    if (current == null) return;

    final reordered = List<PlaylistItem>.from(current);
    final item = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, item);

    // 乐观更新
    _updateItems(reordered);

    // 持久化
    await _persistReorder(reordered);
    AppLogger.info('PlaylistDetailViewModel', '重排歌单项完成');
  }

  /// 自动排序
  Future<void> sortItems(SortField field) async {
    final current = state.valueOrNull?.maybeWhen(
      loaded: (_, items, _) => items,
      orElse: () => null,
    );
    if (current == null) return;

    List<PlaylistItem> sorted;
    switch (field) {
      case SortField.title:
        sorted = List<PlaylistItem>.from(current)
          ..sort((a, b) => (a.title ?? '').compareTo(b.title ?? ''));
      case SortField.artist:
        sorted = List<PlaylistItem>.from(current)
          ..sort((a, b) => (a.artist ?? '').compareTo(b.artist ?? ''));
      case SortField.duration:
        sorted = List<PlaylistItem>.from(current)
          ..sort((a, b) => (a.duration ?? 0).compareTo(b.duration ?? 0));
      case SortField.addedAt:
        sorted = List<PlaylistItem>.from(current)
          ..sort(
            (a, b) =>
                (b.addedAt ?? DateTime(0)).compareTo(a.addedAt ?? DateTime(0)),
          );
    }
    _updateItems(sorted);
    await _persistReorder(sorted);
    AppLogger.info('PlaylistDetailViewModel', '排序歌单项完成: $field');
  }

  /// 乐观更新本地 items 列表
  void _updateItems(List<PlaylistItem> items) {
    final currentState = state.valueOrNull;
    if (currentState is! PlaylistDetailStateLoaded) return;
    // 修复 position
    for (var i = 0; i < items.length; i++) {
      items[i] = items[i].copyWith(position: i);
    }
    if (!ref.mounted) return;
    state = AsyncData(currentState.copyWith(items: items));
  }

  /// 持久化排序结果到数据库
  Future<void> _persistReorder(List<PlaylistItem> items) async {
    await _repository!.reorderItems(items);
  }
}

/// 排序字段枚举
enum SortField { title, artist, duration, addedAt }
