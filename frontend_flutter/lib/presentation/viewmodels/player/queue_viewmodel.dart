import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/constants/storage_constants.dart';
import '../../../core/storage/shared_storage_service.dart';
import '../../../core/utils/app_logger.dart';
import '../../../data/repositories/repository_providers.dart'
    show sharedStorageServiceProvider;
import '../../../models/local_audio.dart';
import '../../../models/playable_audio.dart';
import '../../../models/local_playable.dart';
import '../../../models/play_queue.dart';
import '../../../models/play_mode.dart';
import '../../../models/queue_source.dart';
import 'playback_viewmodel.dart';

part 'queue_viewmodel.freezed.dart';
part 'queue_viewmodel.g.dart';

/// 播放队列状态
@freezed
abstract class QueueState with _$QueueState {
  const factory QueueState({
    /// 播放队列
    PlayQueue? queue,
    /// 本地音频列表
    @Default([]) List<LocalAudio> localAudios,
    /// 是否正在加载
    @Default(false) bool isLoading,
    /// 错误消息
    String? errorMessage,
  }) = _QueueState;
}

/// 播放队列 ViewModel（Riverpod 3.0 Notifier 模式）
///
/// 职责：
/// 1. 播放队列管理（添加、删除、清空）
/// 2. 当前播放索引管理
/// 3. 播放模式管理（含随机播放顺序）
/// 4. 持久化播放队列
///
/// 注意：播放控制逻辑已移至 PlaybackViewModel
@Riverpod(keepAlive: true)
class QueueViewModel extends _$QueueViewModel {
  SharedStorageService? _storage;
  bool _didFinishInitialRestore = false;
  bool _skipInitialRestore = false;
  final Random _random = Random();

  /// 队列恢复完成回调列表
  final List<void Function()> _onQueueRestoredCallbacks = [];

  @override
  QueueState build() {
    _storage = ref.watch(sharedStorageServiceProvider);

    // 延迟初始化
    Future.microtask(_init);

    return const QueueState();
  }

  /// 初始化
  Future<void> _init() async {
    try {
      await _loadFromStorage();
      AppLogger.info('QueueViewModel', '初始化完成，队列长度: ${state.queue?.tracks.length ?? 0}');
    } catch (e) {
      AppLogger.error('QueueViewModel', '初始化失败: $e');
    }
  }

  /// 注册队列恢复完成回调
  ///
  /// 如果队列已恢复完成，回调会立即执行
  /// 否则回调会在队列恢复完成后执行
  void onQueueRestored(void Function() callback) {
    if (_didFinishInitialRestore) {
      if (ref.mounted) callback();
    } else {
      _onQueueRestoredCallbacks.add(callback);
    }
  }

  // ==================== 随机播放顺序辅助 ====================

  bool _isValidShuffleOrder(List<int> order, int length) {
    if (order.length != length) return false;
    final seen = <int>{};
    for (final idx in order) {
      if (idx < 0 || idx >= length || !seen.add(idx)) return false;
    }
    return true;
  }

  List<int> _generateShuffleOrder(int length, {int? currentIndex}) {
    if (length <= 0) return const [];
    final indices = List<int>.generate(length, (i) => i);
    if (currentIndex != null && currentIndex >= 0 && currentIndex < length) {
      indices.remove(currentIndex);
      indices.shuffle(_random);
      indices.insert(0, currentIndex);
    } else {
      indices.shuffle(_random);
    }
    return indices;
  }

  /// 获取当前有效的随机播放顺序；如果处于 shuffle 模式且顺序未初始化/失效，立即生成并写回 state。
  List<int> _ensureShuffleOrder(PlayQueue q) {
    if (_isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      return q.shuffleOrder;
    }
    final generated = _generateShuffleOrder(
      q.tracks.length,
      currentIndex: q.currentIndex,
    );
    state = state.copyWith(queue: q.copyWith(shuffleOrder: generated));
    unawaited(_saveToStorage());
    return generated;
  }

  List<int> _shuffleOrderForQueue(
    PlayMode mode,
    int length, {
    int? currentIndex,
  }) {
    if (mode != PlayMode.shuffle || length <= 0) return const [];
    return _generateShuffleOrder(length, currentIndex: currentIndex);
  }

  List<int> _remapShuffleOrderOnRemove(
    PlayQueue q,
    int removedIndex,
    int newLength,
    int newCurrentIndex,
  ) {
    if (q.playMode != PlayMode.shuffle || newLength <= 0) return const [];
    if (!_isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      return _generateShuffleOrder(newLength, currentIndex: newCurrentIndex);
    }
    final remapped = <int>[];
    for (final idx in q.shuffleOrder) {
      if (idx == removedIndex) continue;
      remapped.add(idx > removedIndex ? idx - 1 : idx);
    }
    return _isValidShuffleOrder(remapped, newLength)
        ? remapped
        : _generateShuffleOrder(newLength, currentIndex: newCurrentIndex);
  }

  List<int> _remapShuffleOrderOnReorder(
    PlayQueue q,
    int oldIndex,
    int newIndex,
    int newCurrentIndex,
  ) {
    if (q.playMode != PlayMode.shuffle || q.tracks.isEmpty) return const [];
    if (!_isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      return _generateShuffleOrder(
        q.tracks.length,
        currentIndex: newCurrentIndex,
      );
    }
    final remapped = q.shuffleOrder.map((idx) {
      if (idx == oldIndex) return newIndex;
      if (oldIndex < newIndex && idx > oldIndex && idx <= newIndex) {
        return idx - 1;
      }
      if (oldIndex > newIndex && idx >= newIndex && idx < oldIndex) {
        return idx + 1;
      }
      return idx;
    }).toList();
    return _isValidShuffleOrder(remapped, q.tracks.length)
        ? remapped
        : _generateShuffleOrder(q.tracks.length, currentIndex: newCurrentIndex);
  }

  // ==================== Getters ====================

  /// 当前可播放音频
  PlayableAudio? get currentPlayable {
    final q = state.queue;
    if (q == null) return null;
    if (q.currentIndex >= 0 && q.currentIndex < q.tracks.length) {
      return q.tracks[q.currentIndex];
    }
    return null;
  }

  /// 队列是否为空
  bool get isEmpty => state.queue?.tracks.isEmpty ?? true;

  /// 队列长度
  int get length => state.queue?.tracks.length ?? 0;

  /// 是否有下一首
  bool get hasNext {
    final q = state.queue;
    if (q == null || q.tracks.isEmpty) return false;
    if (q.playMode == PlayMode.shuffle &&
        _isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      final pos = q.shuffleOrder.indexOf(q.currentIndex);
      if (pos == -1) return true;
      return pos < q.shuffleOrder.length - 1;
    }
    return q.currentIndex < q.tracks.length - 1;
  }

  /// 是否有上一首
  bool get hasPrevious {
    final q = state.queue;
    if (q == null || q.tracks.isEmpty) return false;
    if (q.playMode == PlayMode.shuffle &&
        _isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      final pos = q.shuffleOrder.indexOf(q.currentIndex);
      return pos > 0;
    }
    return q.currentIndex > 0;
  }

  /// 下一首索引（队列为空时返回 -1）
  int get nextIndex {
    final q = state.queue;
    if (q == null || q.tracks.isEmpty) return -1;
    if (q.playMode == PlayMode.shuffle &&
        _isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      final pos = q.shuffleOrder.indexOf(q.currentIndex);
      if (pos == -1) return q.shuffleOrder.first;
      return pos < q.shuffleOrder.length - 1
          ? q.shuffleOrder[pos + 1]
          : q.shuffleOrder.first;
    }
    return q.currentIndex < q.tracks.length - 1 ? q.currentIndex + 1 : 0;
  }

  /// 上一首索引（队列为空时返回 -1）
  int get previousIndex {
    final q = state.queue;
    if (q == null || q.tracks.isEmpty) return -1;
    if (q.playMode == PlayMode.shuffle &&
        _isValidShuffleOrder(q.shuffleOrder, q.tracks.length)) {
      final pos = q.shuffleOrder.indexOf(q.currentIndex);
      if (pos <= 0) return q.shuffleOrder.last;
      return q.shuffleOrder[pos - 1];
    }
    return q.currentIndex > 0 ? q.currentIndex - 1 : q.tracks.length - 1;
  }

  /// 解析下一首索引（在随机模式下会自动确保 shuffleOrder 有效）
  int resolveNextIndex() {
    final q = state.queue;
    if (q == null || q.tracks.isEmpty) return -1;
    if (q.playMode == PlayMode.shuffle) {
      final order = _ensureShuffleOrder(q);
      final pos = order.indexOf(q.currentIndex);
      if (pos == -1) return order.first;
      return pos < order.length - 1 ? order[pos + 1] : order.first;
    }
    return q.currentIndex < q.tracks.length - 1 ? q.currentIndex + 1 : 0;
  }

  /// 解析上一首索引（在随机模式下会自动确保 shuffleOrder 有效）
  int resolvePreviousIndex() {
    final q = state.queue;
    if (q == null || q.tracks.isEmpty) return -1;
    if (q.playMode == PlayMode.shuffle) {
      final order = _ensureShuffleOrder(q);
      final pos = order.indexOf(q.currentIndex);
      if (pos <= 0) return order.last;
      return order[pos - 1];
    }
    return q.currentIndex > 0 ? q.currentIndex - 1 : q.tracks.length - 1;
  }

  // ==================== 队列操作 ====================

  /// 设置播放队列
  Future<void> setQueue(
    List<PlayableAudio> queue, {
    int initialIndex = -1,
  }) async {
    _markQueueMutated();
    final playMode = state.queue?.playMode ?? PlayMode.sequence;
    state = state.copyWith(
      queue: PlayQueue(
        tracks: queue,
        currentIndex: initialIndex,
        playMode: playMode,
        shuffleOrder: _shuffleOrderForQueue(
          playMode,
          queue.length,
          currentIndex: initialIndex,
        ),
        source: state.queue?.source,
      ),
    );

    await _saveToStorage();
    AppLogger.debug('QueueViewModel', '设置播放队列，长度: ${queue.length}');
  }

  /// 设置播放队列（带来源）
  ///
  /// 从歌单、收藏等来源设置播放队列，记录来源信息便于追溯
  Future<void> setQueueFromPlaylist(
    List<PlayableAudio> queue,
    QueueSource source, {
    int initialIndex = -1,
  }) async {
    _markQueueMutated();
    final playMode = state.queue?.playMode ?? PlayMode.sequence;
    state = state.copyWith(
      queue: PlayQueue(
        tracks: queue,
        currentIndex: initialIndex,
        playMode: playMode,
        shuffleOrder: _shuffleOrderForQueue(
          playMode,
          queue.length,
          currentIndex: initialIndex,
        ),
        source: source,
      ),
    );

    await _saveToStorage();
    AppLogger.info(
      'QueueViewModel',
      '设置播放队列: ${queue.length}首, 来源: ${source.name}',
    );
  }

  /// 切换播放模式
  void togglePlayMode() {
    final q = state.queue;
    if (q == null) return;
    setPlayMode(q.playMode.next());
  }

  /// 设置播放模式
  void setPlayMode(PlayMode mode) {
    final q = state.queue;
    if (q == null) return;
    _markQueueMutated();
    final shuffleOrder = mode == PlayMode.shuffle
        ? _generateShuffleOrder(q.tracks.length, currentIndex: q.currentIndex)
        : const <int>[];
    state = state.copyWith(
      queue: q.copyWith(playMode: mode, shuffleOrder: shuffleOrder),
    );
    unawaited(_saveToStorage());
    AppLogger.info('QueueViewModel', '设置播放模式: ${mode.displayName}');
  }

  /// 添加到播放队列
  ///
  /// [playable] 要添加的音频
  /// [playImmediately] 是否立即播放（设置为当前音频）
  ///
  /// 立即播放的音频会移除已有重复项后插入列表首位，使正在播放的音乐
  /// 显示在播放列表第一项。
  Future<void> add(
    PlayableAudio playable, {
    bool playImmediately = false,
  }) async {
    _markQueueMutated();

    final q = state.queue ?? const PlayQueue(tracks: [], currentIndex: -1);
    final newTracks = List<PlayableAudio>.from(q.tracks);

    int newIndex = q.currentIndex;

    if (playImmediately) {
      // 立即播放：移除重复项后插入首位，当前播放项即列表第一项
      newTracks.removeWhere((p) => p.id == playable.id);
      newTracks.insert(0, playable);
      newIndex = 0;
    } else {
      // 不立即播放，添加到末尾（如果不存在）
      if (!newTracks.any((p) => p.id == playable.id)) {
        newTracks.add(playable);
      }
    }

    final newShuffleOrder = q.playMode == PlayMode.shuffle
        ? _generateShuffleOrder(newTracks.length, currentIndex: newIndex)
        : const <int>[];

    state = state.copyWith(
      queue: q.copyWith(
        tracks: newTracks,
        currentIndex: newIndex,
        shuffleOrder: newShuffleOrder,
      ),
    );

    await _saveToStorage();
    AppLogger.info(
      'QueueViewModel',
      '添加音频: ${playable.title}, 总数: ${newTracks.length}',
    );
  }

  /// 批量添加到播放队列
  Future<void> addAll(List<PlayableAudio> playables) async {
    _markQueueMutated();

    final q = state.queue ?? const PlayQueue(tracks: [], currentIndex: -1);
    final newTracks = List<PlayableAudio>.from(q.tracks);
    final existingIds = q.tracks.map((p) => p.id).toSet();

    for (final playable in playables) {
      if (existingIds.add(playable.id)) {
        newTracks.add(playable);
      }
    }

    final newShuffleOrder = q.playMode == PlayMode.shuffle
        ? _generateShuffleOrder(newTracks.length, currentIndex: q.currentIndex)
        : const <int>[];

    state = state.copyWith(
      queue: q.copyWith(tracks: newTracks, shuffleOrder: newShuffleOrder),
    );

    await _saveToStorage();
    AppLogger.info('QueueViewModel', '批量添加 ${playables.length} 首音频');
  }

  /// 批量添加并立即播放第一首
  ///
  /// 整组音频保持原有顺序插入列表首位，当前播放索引指向第一首，
  /// 确保正在播放的音乐显示在播放列表第一项。
  Future<void> addAllAndPlayFirst(List<PlayableAudio> playables) async {
    if (playables.isEmpty) return;

    _markQueueMutated();

    final q = state.queue ?? const PlayQueue(tracks: [], currentIndex: -1);

    // 组内去重，避免同一音频重复入列
    final addedIds = <String>{};
    final insertedTracks = <PlayableAudio>[
      for (final playable in playables)
        if (addedIds.add(playable.id)) playable,
    ];

    final newTracks = <PlayableAudio>[
      ...insertedTracks,
      ...q.tracks.where((p) => !addedIds.contains(p.id)),
    ];

    final newShuffleOrder = q.playMode == PlayMode.shuffle
        ? _generateShuffleOrder(newTracks.length, currentIndex: 0)
        : const <int>[];

    state = state.copyWith(
      queue: q.copyWith(
        tracks: newTracks,
        currentIndex: 0,
        shuffleOrder: newShuffleOrder,
      ),
    );

    await _saveToStorage();
    AppLogger.info(
      'QueueViewModel',
      '批量添加并播放 ${insertedTracks.length} 首音频，置于列表首位',
    );
  }

  /// 从队列移除指定索引的项
  ///
  /// [index] 要移除的索引
  Future<void> removeAt(int index) async {
    final q = state.queue;
    if (q == null) return;
    if (index < 0 || index >= q.tracks.length) return;

    _markQueueMutated();
    final newTracks = List<PlayableAudio>.from(q.tracks);
    newTracks.removeAt(index);

    final hasPlayback = ref.exists(playbackViewModelProvider);
    final wasPlaying =
        hasPlayback && ref.read(playbackViewModelProvider).isPlaying;

    if (newTracks.isEmpty) {
      state = state.copyWith(queue: null);
      await _saveToStorage();
      if (ref.mounted && ref.exists(playbackViewModelProvider)) {
        await ref.read(playbackViewModelProvider.notifier).stop();
      }
      AppLogger.info('QueueViewModel', '移除索引 $index 后队列为空');
      return;
    }

    int newIndex = q.currentIndex;
    bool shouldPlayReplacement = false;
    bool shouldStopPlayback = false;
    bool indexShifted = false;

    final remappedShuffle = _remapShuffleOrderOnRemove(
      q,
      index,
      newTracks.length,
      newIndex,
    );

    if (q.currentIndex == index) {
      if (wasPlaying) {
        if (q.playMode == PlayMode.shuffle && remappedShuffle.isNotEmpty) {
          final oldPos = q.shuffleOrder.indexOf(index);
          newIndex = (oldPos >= 0 && oldPos < remappedShuffle.length)
              ? remappedShuffle[oldPos]
              : remappedShuffle.first;
        } else {
          newIndex = index < newTracks.length ? index : 0;
        }
        shouldPlayReplacement = true;
      } else {
        newIndex = -1;
        shouldStopPlayback = true;
      }
    } else if (q.currentIndex > index) {
      // 删除的是当前项之前的项，索引前移
      newIndex--;
      indexShifted = true;
    }

    state = state.copyWith(
      queue: q.copyWith(
        tracks: newTracks,
        currentIndex: newIndex,
        shuffleOrder: remappedShuffle,
      ),
    );

    await _saveToStorage();
    if (!ref.mounted) return;

    if (ref.exists(playbackViewModelProvider)) {
      final playbackNotifier = ref.read(playbackViewModelProvider.notifier);
      if (shouldPlayReplacement && newIndex >= 0 && newIndex < newTracks.length) {
        await playbackNotifier.play(newTracks[newIndex], index: newIndex);
      } else if (shouldStopPlayback) {
        await playbackNotifier.stop();
      } else if (indexShifted) {
        playbackNotifier.syncCurrentIndex(newIndex);
      }
    }

    AppLogger.info('QueueViewModel', '移除索引 $index 的音频');
  }

  /// 根据ID从队列移除
  ///
  /// [id] 音频ID
  Future<void> removeById(String id) async {
    final q = state.queue;
    if (q == null) return;
    final index = q.tracks.indexWhere((p) => p.id == id);
    if (index != -1) {
      await removeAt(index);
    }
  }

  /// 清空播放队列
  Future<void> clear() async {
    _markQueueMutated();
    state = state.copyWith(queue: null);

    await _saveToStorage();

    // 通知播放器停止，回到无播放内容状态
    if (ref.mounted && ref.exists(playbackViewModelProvider)) {
      await ref.read(playbackViewModelProvider.notifier).stop();
    }

    AppLogger.info('QueueViewModel', '清空播放队列');
  }

  /// 设置当前索引
  ///
  /// [index] 新的索引
  void setCurrentIndex(int index) {
    final q = state.queue;
    if (q == null) return;
    if (index < 0 || index >= q.tracks.length) {
      AppLogger.warn(
        'QueueViewModel',
        '无效的索引: $index, 队列长度: ${q.tracks.length}',
      );
      return;
    }

    _markQueueMutated();
    state = state.copyWith(queue: q.copyWith(currentIndex: index));
    unawaited(_saveToStorage());
    AppLogger.debug('QueueViewModel', '设置当前索引: $index');
  }

  /// 拖拽排序
  ///
  /// 将 [oldIndex] 位置的项移动到 [newIndex]
  Future<void> reorder(int oldIndex, int newIndex) async {
    final q = state.queue;
    if (q == null) return;
    if (oldIndex < 0 || oldIndex >= q.tracks.length) return;
    if (newIndex < 0 || newIndex >= q.tracks.length) return;
    if (oldIndex == newIndex) return;

    _markQueueMutated();
    final newTracks = List<PlayableAudio>.from(q.tracks);
    final item = newTracks.removeAt(oldIndex);
    newTracks.insert(newIndex, item);

    // 调整当前播放索引
    int newCurrentIndex = q.currentIndex;
    if (q.currentIndex == oldIndex) {
      newCurrentIndex = newIndex;
    } else if (oldIndex < q.currentIndex && newIndex >= q.currentIndex) {
      newCurrentIndex--;
    } else if (oldIndex > q.currentIndex && newIndex <= q.currentIndex) {
      newCurrentIndex++;
    }

    final newShuffleOrder = _remapShuffleOrderOnReorder(
      q,
      oldIndex,
      newIndex,
      newCurrentIndex,
    );

    state = state.copyWith(
      queue: q.copyWith(
        tracks: newTracks,
        currentIndex: newCurrentIndex,
        shuffleOrder: newShuffleOrder,
      ),
    );

    await _saveToStorage();
    if (ref.mounted &&
        newCurrentIndex != q.currentIndex &&
        ref.exists(playbackViewModelProvider)) {
      ref
          .read(playbackViewModelProvider.notifier)
          .syncCurrentIndex(newCurrentIndex);
    }
    AppLogger.info('QueueViewModel', '拖拽排序: $oldIndex -> $newIndex');
  }

  /// 插队播放（下一首播放）
  ///
  /// 将 [playable] 插入到当前播放位置的下一首
  Future<void> insertNext(PlayableAudio playable) async {
    _markQueueMutated();
    if (isEmpty) {
      // 队列为空，直接添加并播放
      await add(playable, playImmediately: true);
      return;
    }

    final q = state.queue!;
    final existingIndex = q.tracks.indexWhere((p) => p.id == playable.id);

    // 如果要插队的就是当前正在播放的曲目，保持原位不动，避免索引越界
    if (existingIndex != -1 && existingIndex == q.currentIndex) {
      AppLogger.debug('QueueViewModel', '曲目已在当前播放位置，跳过插队: ${playable.title}');
      return;
    }

    final newTracks = List<PlayableAudio>.from(q.tracks);
    int newCurrentIndex = q.currentIndex;

    if (existingIndex != -1) {
      newTracks.removeAt(existingIndex);
      if (newCurrentIndex >= 0 && existingIndex < newCurrentIndex) {
        newCurrentIndex--;
      }
    }

    final targetInsertIndex =
        newCurrentIndex >= 0 ? newCurrentIndex + 1 : 0;
    newTracks.insert(targetInsertIndex, playable);

    List<int> newShuffleOrder = const [];
    if (q.playMode == PlayMode.shuffle) {
      newShuffleOrder = _generateShuffleOrder(
        newTracks.length,
        currentIndex: newCurrentIndex,
      );
      // 在随机模式下也将插队曲目放到当前播放曲目的下一位
      if (newCurrentIndex >= 0 && newShuffleOrder.length > 1) {
        newShuffleOrder.remove(targetInsertIndex);
        final currentPos = newShuffleOrder.indexOf(newCurrentIndex);
        newShuffleOrder.insert(
          currentPos >= 0 ? currentPos + 1 : 0,
          targetInsertIndex,
        );
      }
    }

    state = state.copyWith(
      queue: q.copyWith(
        tracks: newTracks,
        currentIndex: newCurrentIndex,
        shuffleOrder: newShuffleOrder,
      ),
    );

    await _saveToStorage();
    if (ref.mounted &&
        newCurrentIndex != q.currentIndex &&
        ref.exists(playbackViewModelProvider)) {
      ref
          .read(playbackViewModelProvider.notifier)
          .syncCurrentIndex(newCurrentIndex);
    }
    AppLogger.info('QueueViewModel', '插队播放: ${playable.title}');
  }

  // ==================== 本地音频管理 ====================

  /// 添加本地音频到队列
  Future<void> addLocalAudio(
    LocalAudio audio, {
    bool playImmediately = false,
  }) async {
    _markQueueMutated();
    final playable = LocalPlayable(audio);
    await add(playable, playImmediately: playImmediately);
    if (!ref.mounted) return;

    // 更新本地音频列表
    final newLocalAudios = List<LocalAudio>.from(state.localAudios);
    if (!newLocalAudios.any((a) => a.filePath == audio.filePath)) {
      newLocalAudios.add(audio);
      state = state.copyWith(localAudios: newLocalAudios);
    }

    AppLogger.info('QueueViewModel', '添加本地音频: ${audio.title}');
  }

  /// 移除本地音频
  Future<void> removeLocalAudio(String filePath) async {
    _markQueueMutated();
    final newLocalAudios = state.localAudios
        .where((a) => a.filePath != filePath)
        .toList();

    // 同时从队列中移除
    final q = state.queue;
    bool removedCurrent = false;
    int? shiftedIndex;

    if (q != null) {
      final newTracks = <PlayableAudio>[];
      int removedBeforeCurrent = 0;

      for (int i = 0; i < q.tracks.length; i++) {
        final track = q.tracks[i];
        if (track.url == filePath) {
          if (i == q.currentIndex) {
            removedCurrent = true;
          } else if (q.currentIndex >= 0 && i < q.currentIndex) {
            removedBeforeCurrent++;
          }
        } else {
          newTracks.add(track);
        }
      }

      int newIndex;
      if (newTracks.isEmpty || removedCurrent) {
        newIndex = -1;
      } else if (q.currentIndex >= 0) {
        newIndex = (q.currentIndex - removedBeforeCurrent).clamp(
          0,
          newTracks.length - 1,
        );
        if (newIndex != q.currentIndex) {
          shiftedIndex = newIndex;
        }
      } else {
        newIndex = -1;
      }

      final newShuffleOrder = q.playMode == PlayMode.shuffle && newTracks.isNotEmpty
          ? _generateShuffleOrder(newTracks.length, currentIndex: newIndex)
          : const <int>[];

      state = state.copyWith(
        localAudios: newLocalAudios,
        queue: newTracks.isEmpty
            ? null
            : q.copyWith(
                tracks: newTracks,
                currentIndex: newIndex,
                shuffleOrder: newShuffleOrder,
              ),
      );
    } else {
      state = state.copyWith(localAudios: newLocalAudios);
    }

    await _saveToStorage();
    if (!ref.mounted) return;

    if (ref.exists(playbackViewModelProvider)) {
      if (removedCurrent) {
        await ref.read(playbackViewModelProvider.notifier).stop();
      } else if (shiftedIndex != null) {
        ref
            .read(playbackViewModelProvider.notifier)
            .syncCurrentIndex(shiftedIndex);
      }
    }

    AppLogger.info('QueueViewModel', '移除本地音频: $filePath');
  }

  /// 从本地数据库同步
  Future<void> syncFromLocal() async {
    AppLogger.debug('QueueViewModel', '从本地数据库同步（暂未实现）');
    // 后续可接入 PlaylistManager 统一管理队列来源
  }

  // ==================== 持久化 ====================

  /// 保存到存储（单 JSON key）
  Future<void> _saveToStorage() async {
    try {
      if (state.queue == null) {
        // 队列为空时清除持久化数据
        await _storage!.remove(StorageKeys.unifiedPlaylist);
        return;
      }
      final json = jsonEncode(state.queue!.toJson());
      await _storage!.setString(StorageKeys.unifiedPlaylist, json);

      AppLogger.debug(
        'QueueViewModel',
        '保存播放队列: 索引=${state.queue!.currentIndex}, 长度=${state.queue!.tracks.length}, 模式=${state.queue!.playMode.name}',
      );
    } catch (e) {
      AppLogger.error('QueueViewModel', '保存播放队列失败: $e');
    }
  }

  /// 从存储加载
  Future<void> _loadFromStorage() async {
    try {
      final json = _storage!.getString(StorageKeys.unifiedPlaylist);
      if (json == null || json.isEmpty) return;

      if (_skipInitialRestore) {
        AppLogger.info('QueueViewModel', '检测到初始化期间已有用户操作，跳过本地队列恢复');
        return;
      }

      try {
        final queue = PlayQueue.fromJson(jsonDecode(json));

        if (_skipInitialRestore) {
          AppLogger.info('QueueViewModel', '本地队列恢复过程中检测到用户操作，取消覆盖当前队列');
          return;
        }

        if (!ref.mounted) return;
        state = state.copyWith(queue: queue);

        AppLogger.info(
          'QueueViewModel',
          '加载播放队列: 索引=${queue.currentIndex}, 长度=${queue.tracks.length}, 模式=${queue.playMode.name}, 来源=${queue.source?.name ?? "无"}',
        );
      } catch (e) {
        AppLogger.error('QueueViewModel', '恢复队列失败: $e');
      }
    } catch (e) {
      AppLogger.error('QueueViewModel', '加载播放队列失败: $e');
    } finally {
      _didFinishInitialRestore = true;

      if (ref.mounted) {
        final callbacks = List<void Function()>.from(_onQueueRestoredCallbacks);
        _onQueueRestoredCallbacks.clear();
        for (final callback in callbacks) {
          if (!ref.mounted) break;
          callback();
        }
      } else {
        _onQueueRestoredCallbacks.clear();
      }
    }
  }

  void _markQueueMutated() {
    if (!_didFinishInitialRestore) {
      _skipInitialRestore = true;
    }
  }

  /// 保存播放位置
  Future<void> savePosition(int position) async {
    try {
      await _storage!.setInt(StorageKeys.currentPlaybackPosition, position);
      AppLogger.debug('QueueViewModel', '保存播放位置: $position秒');
    } catch (e) {
      AppLogger.error('QueueViewModel', '保存播放位置失败: $e');
    }
  }

  /// 恢复播放位置
  Future<int?> restorePosition() async {
    try {
      final position = _storage!.getInt(StorageKeys.currentPlaybackPosition);
      AppLogger.debug('QueueViewModel', '恢复播放位置: $position秒');
      return position;
    } catch (e) {
      AppLogger.error('QueueViewModel', '恢复播放位置失败: $e');
      return null;
    }
  }
}
