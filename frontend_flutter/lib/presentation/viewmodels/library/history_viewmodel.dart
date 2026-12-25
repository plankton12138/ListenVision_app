import 'dart:async';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/state/state_utils.dart';
import '../../../core/utils/app_logger.dart';
import '../../../data/repositories/history_repository.dart';
import '../../../data/repositories/repository_providers.dart';
import '../../../models/play_history.dart';
import '../../../models/audio.dart';

part 'history_viewmodel.freezed.dart';
part 'history_viewmodel.g.dart';

/// 播放历史状态
@freezed
abstract class HistoryState with _$HistoryState {
  /// 初始状态
  const factory HistoryState.initial() = HistoryStateInitial;

  /// 加载中
  const factory HistoryState.loading() = HistoryStateLoading;

  /// 已加载
  const factory HistoryState.loaded({
    required List<PlayHistory> history,
    PlayHistoryStats? stats,
  }) = HistoryStateLoaded;

  /// 错误
  const factory HistoryState.error({
    required String message,
  }) = HistoryStateError;
}

/// 播放历史统计
@freezed
abstract class PlayHistoryStats with _$PlayHistoryStats {
  const factory PlayHistoryStats({
    @Default(0) int totalPlays,
    @Default(0) int uniqueTracks,
    @Default(0) int totalDuration,
    PlayHistory? lastPlayed,
  }) = _PlayHistoryStats;

  factory PlayHistoryStats.fromJson(Map<String, dynamic> json) =>
      _$PlayHistoryStatsFromJson(json);
}

/// 播放历史 ViewModel
///
/// 负责播放历史记录的状态管理，直接从 SQLite 加载并监听 Stream 增量更新。
@Riverpod(keepAlive: true)
class HistoryViewModel extends _$HistoryViewModel {
  static const int _defaultPageSize = 50;

  PlayHistoryRepository? _repository;
  StreamSubscription<List<PlayHistory>>? _historySubscription;

  // Undo 删除相关字段（每条记录独立定时器，避免并发撤销竞争）
  final Map<String, ({Timer timer, List<PlayHistory> items})> _pendingDeletes =
      {};
  final List<String> _pendingDeleteOrder = [];

  // 分页相关
  int _currentPage = 1;
  bool _hasMore = true;
  bool _isLoadingMore = false;

  /// 是否还有更多历史可分页加载
  bool get hasMore => _hasMore;

  @override
  Future<HistoryState> build() async {
    _repository = ref.watch(playHistoryRepositoryProvider);

    ref.onDispose(() {
      _historySubscription?.cancel();
      _historySubscription = null;
      _cancelAllPendingDeletes();
    });

    try {
      // 从 SQLite 加载首屏数据
      _currentPage = 1;
      final history = await _repository!.getPlayHistory(
        page: 1,
        pageSize: _defaultPageSize,
      );
      _hasMore = history.length >= _defaultPageSize;

      if (!ref.mounted) {
        return HistoryState.loaded(history: history);
      }

      // 订阅 Stream 做增量更新（保存订阅以便 dispose 取消）
      await _historySubscription?.cancel();
      _historySubscription = _repository!.watchHistory().listen((updated) {
        if (!ref.mounted) return;
        final visible = _pendingDeletes.isEmpty
            ? updated
            : updated
                  .where((item) => !_pendingDeletes.containsKey(item.id))
                  .toList();
        final currentStats = state.valueOrNull?.maybeWhen(
          loaded: (_, stats) => stats,
          orElse: () => null,
        );
        state = AsyncData(
          HistoryState.loaded(history: visible, stats: currentStats),
        );
      });

      return HistoryState.loaded(history: history);
    } catch (e) {
      AppLogger.error('HistoryViewModel', '初始化失败：$e');
      return HistoryState.error(message: e.toString());
    }
  }

  /// 从 SQLite 加载播放历史
  Future<void> loadHistory({int limit = _defaultPageSize}) async {
    try {
      AppLogger.info('HistoryViewModel', '加载播放历史：limit=$limit');

      _currentPage = 1;
      final history = await _repository!.getPlayHistory(
        page: 1,
        pageSize: limit,
      );
      _hasMore = history.length >= limit;

      final currentStats = state.valueOrNull?.maybeWhen(
        loaded: (_, stats) => stats,
        orElse: () => null,
      );

      if (!ref.mounted) return;
      final visible = _pendingDeletes.isEmpty
          ? history
          : history
                .where((item) => !_pendingDeletes.containsKey(item.id))
                .toList();
      state = AsyncData(HistoryState.loaded(
        history: visible,
        stats: currentStats,
      ));

      AppLogger.info('HistoryViewModel', '加载播放历史成功：${visible.length}条');
    } catch (e) {
      AppLogger.error('HistoryViewModel', '加载播放历史失败：$e');
      if (!ref.mounted) return;
      final fallback = await _loadHistoryFromFallback();
      if (!ref.mounted) return;
      state = AsyncData(fallback);
    }
  }

  /// 加载所有历史（不分页）
  Future<void> loadAllHistory() async {
    try {
      AppLogger.info('HistoryViewModel', '加载所有播放历史');

      _currentPage = 1;
      final history = await _repository!.getPlayHistory(
        page: 1,
        pageSize: 1000,
      );
      _hasMore = false;

      final currentStats = state.valueOrNull?.maybeWhen(
        loaded: (_, stats) => stats,
        orElse: () => null,
      );

      if (!ref.mounted) return;
      state = AsyncData(HistoryState.loaded(
        history: history,
        stats: currentStats,
      ));

      AppLogger.info('HistoryViewModel', '加载所有播放历史成功：${history.length}条');
    } catch (e) {
      AppLogger.error('HistoryViewModel', '加载所有播放历史失败：$e');
    }
  }

  /// 记录播放
  ///
  /// 支持在线音频（bvid）和本地音频（localPath）
  Future<void> recordPlay({
    String? bvid,
    int? cid,
    String? localPath,
    String? title,
    String? artist,
    String? albumTitle,
    int? duration,
    String? coverUrl,
    String? streamUrl,
    int progress = 0,
    String? sourceType,
    String? sourceId,
  }) async {
    // 确定音频标识符（本地音频使用文件路径作为 ID）
    final identifier = bvid ?? localPath ?? '';
    if (identifier.isEmpty) {
      AppLogger.debug('HistoryViewModel', 'bvid 和 localPath 都为空，无法记录播放');
      return;
    }

    try {
      // 先更新本地列表（乐观更新）
      final currentHistory = state.valueOrNull?.maybeWhen(
        loaded: (history, stats) => history,
        orElse: () => <PlayHistory>[],
      ) ?? <PlayHistory>[];

      final existingIndex =
          currentHistory.indexWhere((item) => item.audio.id == identifier);

      // 创建新的 Audio 对象
      final audio = Audio(
        id: identifier,
        title: title ?? '',
        artist: artist,
        albumTitle: albumTitle,
        duration: duration,
        coverUrl: coverUrl,
        streamUrl: streamUrl,
      );

      final newItem = PlayHistory(
        id: '', // 新建时 ID 由数据库生成
        userId: '',
        audio: audio,
        playedAt: DateTime.now(),
        progress: progress,
      );

      List<PlayHistory> updatedHistory;
      if (existingIndex >= 0) {
        // 更新现有记录
        updatedHistory = List<PlayHistory>.from(currentHistory);
        updatedHistory[existingIndex] = newItem;
        updatedHistory.sort((a, b) => b.playedAt.compareTo(a.playedAt));
      } else {
        // 添加新记录到开头
        updatedHistory = [newItem, ...currentHistory];
      }

      // 更新统计
      final currentStats = state.valueOrNull?.maybeWhen(
        loaded: (_, stats) => stats,
        orElse: () => null,
      );

      final updatedStats = currentStats?.copyWith(
        totalPlays: currentStats.totalPlays + 1,
      );

      if (!ref.mounted) return;
      state = AsyncData(HistoryState.loaded(
        history: updatedHistory,
        stats: updatedStats,
      ));

      // 同步写入 SQLite
      await _repository!.recordPlay(
        bvid: identifier,
        cid: cid,
        title: title,
        artist: artist,
        duration: duration,
        coverUrl: coverUrl,
        progress: progress,
        sourceType: sourceType,
        sourceId: sourceId,
      );

      AppLogger.info('HistoryViewModel', '记录播放成功：$identifier');
    } catch (e) {
      AppLogger.error('HistoryViewModel', '记录播放失败：$e');
    }
  }

  /// 删除指定记录（同步持久化到数据库）
  Future<bool> removeHistoryItem(String bvid) async {
    try {
      AppLogger.info('HistoryViewModel', '删除播放记录：$bvid');

      final currentHistory = state.valueOrNull?.maybeWhen(
        loaded: (history, stats) => history,
        orElse: () => <PlayHistory>[],
      ) ?? <PlayHistory>[];

      final idsToDelete = <int>[];
      for (final item in currentHistory) {
        if (item.audio.id == bvid) {
          final parsed = int.tryParse(item.id);
          if (parsed != null) {
            idsToDelete.add(parsed);
          }
          final pending = _pendingDeletes.remove(item.id);
          pending?.timer.cancel();
          _pendingDeleteOrder.remove(item.id);
        }
      }

      if (idsToDelete.isNotEmpty) {
        await _repository!.deleteByIds(idsToDelete);
      }

      if (!ref.mounted) return false;

      final latestHistory = state.valueOrNull?.maybeWhen(
        loaded: (history, _) => history,
        orElse: () => currentHistory,
      ) ?? currentHistory;
      final updatedHistory =
          latestHistory.where((item) => item.audio.id != bvid).toList();

      final currentStats = state.valueOrNull?.maybeWhen(
        loaded: (_, stats) => stats,
        orElse: () => null,
      );

      state = AsyncData(HistoryState.loaded(
        history: updatedHistory,
        stats: currentStats,
      ));

      return true;
    } catch (e) {
      AppLogger.error('HistoryViewModel', '删除播放记录失败：$e');
      return false;
    }
  }

  /// 按 ID 删除记录（延迟 3 秒持久化，支持并发删除与逐条撤销）
  Future<void> removeHistoryById(String id) async {
    final current = state.valueOrNull?.maybeWhen(
      loaded: (h, _) => h,
      orElse: () => <PlayHistory>[],
    ) ?? <PlayHistory>[];

    final removed = current.where((item) => item.id == id).toList();
    if (removed.isEmpty) return;

    // 取消同 ID 旧的延迟任务（如有）
    _pendingDeletes.remove(id)?.timer.cancel();
    _pendingDeleteOrder.remove(id);

    // 乐观更新：立即从本地列表移除
    final updated = current.where((item) => item.id != id).toList();
    final currentStats = state.valueOrNull?.maybeWhen(
      loaded: (_, stats) => stats,
      orElse: () => null,
    );
    if (!ref.mounted) return;
    state = AsyncData(HistoryState.loaded(history: updated, stats: currentStats));

    AppLogger.info('HistoryViewModel', '标记删除播放记录（3s后持久化）：$id');

    final repo = _repository;
    final timer = Timer(const Duration(seconds: 3), () async {
      _pendingDeletes.remove(id);
      _pendingDeleteOrder.remove(id);
      final idInt = int.tryParse(id);
      if (idInt != null && repo != null) {
        try {
          await repo.deleteById(idInt);
          AppLogger.info('HistoryViewModel', '已持久化删除播放记录：$id');
        } catch (e) {
          AppLogger.error('HistoryViewModel', '持久化删除播放记录失败：$id, $e');
        }
      }
    });

    _pendingDeletes[id] = (timer: timer, items: removed);
    _pendingDeleteOrder.add(id);
  }

  /// 撤销删除操作（默认撤销最近一次，也可指定具体记录 ID）
  void undoRemove([String? id]) {
    final targetId =
        id ?? (_pendingDeleteOrder.isNotEmpty ? _pendingDeleteOrder.last : null);
    if (targetId == null) return;

    final pending = _pendingDeletes.remove(targetId);
    _pendingDeleteOrder.remove(targetId);
    if (pending == null) return;

    pending.timer.cancel();

    if (!ref.mounted) return;
    final current = state.valueOrNull?.maybeWhen(
      loaded: (h, _) => h,
      orElse: () => <PlayHistory>[],
    ) ?? <PlayHistory>[];
    final restored = [...pending.items, ...current]
      ..sort((a, b) => b.playedAt.compareTo(a.playedAt));
    final currentStats = state.valueOrNull?.maybeWhen(
      loaded: (_, stats) => stats,
      orElse: () => null,
    );
    state = AsyncData(HistoryState.loaded(history: restored, stats: currentStats));
    AppLogger.info('HistoryViewModel', '已撤销删除操作：$targetId');
  }

  /// 清空历史
  Future<bool> clearHistory() async {
    try {
      AppLogger.info('HistoryViewModel', '清空播放历史');
      _cancelAllPendingDeletes();

      await _repository!.clearAll();

      if (!ref.mounted) return false;
      _currentPage = 1;
      _hasMore = false;
      state = AsyncData(const HistoryState.loaded(
        history: [],
        stats: null,
      ));

      return true;
    } catch (e) {
      AppLogger.error('HistoryViewModel', '清空播放历史失败：$e');
      return false;
    }
  }

  /// 获取去重后的历史（按 bvid）
  List<PlayHistory> get uniqueHistory {
    return state.valueOrNull?.maybeWhen(
      loaded: (history, stats) {
        final seen = <String>{};
        return history.where((item) {
          if (seen.contains(item.audio.id)) {
            return false;
          }
          seen.add(item.audio.id);
          return true;
        }).toList();
      },
      orElse: () => [],
    ) ?? [];
  }

  /// 根据 bvid 查找历史记录
  PlayHistory? findByBvid(String bvid) {
    return state.valueOrNull?.maybeWhen(
      loaded: (history, stats) {
        try {
          return history.firstWhere((item) => item.audio.id == bvid);
        } catch (_) {
          return null;
        }
      },
      orElse: () => null,
    );
  }

  /// 清空数据（登出时调用）
  Future<void> clear() async {
    _cancelAllPendingDeletes();
    _currentPage = 1;
    _hasMore = true;
    if (!ref.mounted) return;
    state = AsyncData(const HistoryState.initial());
    AppLogger.info('HistoryViewModel', '已清空数据');
  }

  /// 加载更多历史（分页）
  Future<void> loadMoreHistory() async {
    if (!_hasMore || _isLoadingMore) return;
    _isLoadingMore = true;
    final nextPage = _currentPage + 1;
    try {
      final more = await _repository!.getPlayHistory(
        page: nextPage,
        pageSize: _defaultPageSize,
      );
      if (!ref.mounted) return;
      if (more.isEmpty) {
        _hasMore = false;
        return;
      }

      _currentPage = nextPage;
      if (more.length < _defaultPageSize) {
        _hasMore = false;
      }

      final current = state.valueOrNull?.maybeWhen(
        loaded: (h, _) => h,
        orElse: () => <PlayHistory>[],
      ) ?? <PlayHistory>[];
      final currentStats = state.valueOrNull?.maybeWhen(
        loaded: (_, stats) => stats,
        orElse: () => null,
      );

      final visibleMore = _pendingDeletes.isEmpty
          ? more
          : more
                .where((item) => !_pendingDeletes.containsKey(item.id))
                .toList();

      state = AsyncData(HistoryState.loaded(
        history: [...current, ...visibleMore],
        stats: currentStats,
      ));

      AppLogger.info('HistoryViewModel', '加载更多历史: page=$_currentPage, +${visibleMore.length}条');
    } catch (e) {
      AppLogger.error('HistoryViewModel', '加载更多历史失败: $e');
    } finally {
      _isLoadingMore = false;
    }
  }

  // ==================== 私有方法 ====================

  void _cancelAllPendingDeletes() {
    for (final pending in _pendingDeletes.values) {
      pending.timer.cancel();
    }
    _pendingDeletes.clear();
    _pendingDeleteOrder.clear();
  }

  Future<HistoryState> _loadHistoryFromFallback() async {
    try {
      final history = await _repository!.getPlayHistory(pageSize: _defaultPageSize);
      return HistoryState.loaded(history: history);
    } catch (e) {
      AppLogger.error('HistoryViewModel', '回退加载失败：$e');
      return const HistoryState.initial();
    }
  }
}

/// 历史状态 Provider - 用于 UI 层监听状态
@riverpod
HistoryState historyState(Ref ref) {
  return ref.watch(historyViewModelProvider).valueOrNull ?? const HistoryState.initial();
}
