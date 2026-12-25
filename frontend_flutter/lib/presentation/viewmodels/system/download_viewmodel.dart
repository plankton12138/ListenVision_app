import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:listenvision/core/state/state_utils.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/app_logger.dart';
import '../../../core/utils/local_track_id.dart';
import '../../../data/repositories/download_repository.dart';
import '../../../data/repositories/repository_providers.dart';
import '../../../data/repositories/track_repository.dart'
    show DownloadProgressEvent;
import '../../../models/download_task.dart';

part 'download_viewmodel.freezed.dart';
part 'download_viewmodel.g.dart';

/// 下载任务异常
class DownloadTaskException implements Exception {
  final String message;
  DownloadTaskException(this.message);

  @override
  String toString() => message;
}

/// 下载状态
@freezed
abstract class DownloadModelState with _$DownloadModelState {
  /// 初始状态
  const factory DownloadModelState.initial() = DownloadModelStateInitial;

  /// 已加载
  const factory DownloadModelState.loaded({
    required List<DownloadTask> downloads,
    @Default(<int>{}) Set<int> operatingTaskIds,
  }) = DownloadModelStateLoaded;

  /// 错误
  const factory DownloadModelState.error({required String message}) =
      DownloadModelStateError;
}

/// 下载管理 ViewModel（Riverpod 3.0 AsyncNotifier 模式）
///
/// 新特性：
/// 1. 任务持久化到数据库（重启后仍可恢复）
/// 2. 监听 Repository 的进度流
/// 3. 真正的暂停/恢复（通过 CancelToken）
/// 4. 自动恢复未完成的任务
/// 5. 每个任务独立显示进度和队列位置
/// 6. UI 反馈：操作状态追踪（loading/error 提示）
@Riverpod(keepAlive: true)
class DownloadViewModel extends _$DownloadViewModel {
  DownloadRepository? _repository;
  StreamSubscription<DownloadProgressEvent>? _progressSub;
  StreamSubscription<int>? _queueSub;
  Timer? _debounceTimer;
  final Map<int, Timer> _progressCleanupTimers = {};

  // 单任务进度缓存（taskId -> progress）
  final Map<int, int> _taskProgress = {};

  // 队列位置缓存（taskId -> queuePosition）
  final Map<int, int> _queuePositions = {};

  // 正在执行操作中的任务 ID 集合（同步写入 DownloadModelStateLoaded，避免被 Freezed 相等性吞掉）
  final Set<int> _operatingTaskIds = {};

  @override
  Future<DownloadModelState> build() async {
    try {
      _repository = ref.watch(downloadRepositoryProvider);

      // 设置清理回调
      ref.onDispose(() {
        _debounceTimer?.cancel();
        for (final timer in _progressCleanupTimers.values) {
          timer.cancel();
        }
        _progressCleanupTimers.clear();
        _progressSub?.cancel();
        _queueSub?.cancel();
      });

      // 监听进度流
      _progressSub = _repository!.progressStream.listen(
        _onProgressUpdate,
        onError: (e) => AppLogger.error('DownloadViewModel', '进度流错误: $e'),
      );

      _queueSub = _repository!.queueStream.listen(
        (_) => _updateQueuePositions(),
        onError: (e) => AppLogger.error('DownloadViewModel', '队列流错误: $e'),
      );

      // 从数据库重建内存状态（应用重启后调用）
      // 捕获异常，防止导致整个 build 失败
      try {
        await _repository!.rebuildState();
      } catch (e) {
        AppLogger.error('DownloadViewModel', 'rebuildState 失败: $e');
      }
      if (!ref.mounted) {
        return const DownloadModelState.loaded(downloads: []);
      }

      // 加载任务
      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) {
        return const DownloadModelState.loaded(downloads: []);
      }
      _updateQueuePositions();

      // 恢复未完成的任务（捕获异常，防止导致整个 build 失败）
      try {
        await _resumeIncompleteTasks();
      } catch (e) {
        AppLogger.error('DownloadViewModel', '恢复任务失败: $e');
      }
      if (!ref.mounted) {
        return const DownloadModelState.loaded(downloads: []);
      }

      return _buildLoadedState(tasks);
    } catch (e, stack) {
      AppLogger.error('DownloadViewModel', 'build 失败: $e\n$stack');
      // 返回空列表而不是抛出异常，让 UI 能正常显示
      return const DownloadModelState.loaded(downloads: []);
    }
  }

  DownloadModelState _buildLoadedState(List<DownloadTask> tasks) {
    return DownloadModelState.loaded(
      downloads: List<DownloadTask>.unmodifiable(tasks),
      operatingTaskIds: Set<int>.unmodifiable(_operatingTaskIds),
    );
  }

  void _emitLoaded(List<DownloadTask> tasks) {
    if (!ref.mounted) return;
    state = AsyncData(_buildLoadedState(tasks));
  }

  void _invalidateDownloadProviders({
    String? bvid,
    int? cid,
    int? trackId,
  }) {
    if (!ref.mounted) return;
    if (bvid != null && bvid.isNotEmpty) {
      ref.invalidate(trackByBvidProvider(bvid));
      ref.invalidate(isTrackDownloadedProvider(bvid));
      if (cid != null && cid > 0) {
        final sourceId = bilibiliTrackSourceId(bvid, cid: cid);
        ref.invalidate(trackByBvidProvider(sourceId));
        ref.invalidate(isTrackDownloadedProvider(sourceId));
      }
    }
    if (trackId != null) {
      ref.invalidate(downloadTaskByTrackIdProvider(trackId));
    }
    ref.invalidate(downloadedTracksProvider);
  }

  /// 恢复未完成的任务（pending + paused + downloading）
  ///
  /// 改进版：验证文件状态，处理崩溃恢复，校验文件完整性。
  /// - pending: 恢复等待中的任务
  /// - paused: 检查临时文件是否存在，存在则可恢复
  /// - downloading: 崩溃前在下载，检查临时文件状态后决定是否恢复
  Future<void> _resumeIncompleteTasks() async {
    final tasks = await _repository!.getIncompleteTasks();
    if (!ref.mounted) return;
    for (final task in tasks) {
      if (!ref.mounted) return;
      if (task.id == null ||
          task.userPaused ||
          task.status == DownloadStatus.paused) {
        continue;
      }
      if (task.status == DownloadStatus.pending ||
          task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.stalled) {
        await _repository!.resumeDownload(task.id!);
        if (!ref.mounted) return;
      }
    }
  }

  /// 处理进度更新
  Future<void> _onProgressUpdate(DownloadProgressEvent event) async {
    if (!ref.mounted) return;
    _taskProgress[event.taskId] = event.progress;

    if (event.progress >= 100 || event.stage == 'completed') {
      _progressCleanupTimers[event.taskId]?.cancel();
      _progressCleanupTimers[event.taskId] = Timer(
        const Duration(seconds: 2),
        () {
          _progressCleanupTimers.remove(event.taskId);
          _taskProgress.remove(event.taskId);
        },
      );
    }

    if (event.stage == 'completed') {
      final matchedTask = state.valueOrNull?.downloads
          .cast<DownloadTask?>()
          .firstWhere((t) => t?.id == event.taskId, orElse: () => null);
      _invalidateDownloadProviders(
        bvid: event.bvid,
        cid: matchedTask?.cid,
        trackId: event.trackId,
      );
    }

    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () async {
      if (!ref.mounted) return;
      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) return;
      _updateQueuePositions();
      _emitLoaded(tasks);
    });
  }

  /// 更新队列位置缓存
  void _updateQueuePositions() {
    _queuePositions.clear();
    final queuedIds = _repository?.getQueuedTaskIds() ?? [];
    for (int i = 0; i < queuedIds.length; i++) {
      _queuePositions[queuedIds[i]] = i + 1;
    }
  }

  /// 获取任务进度（0-100）
  int getTaskProgress(int taskId) => _taskProgress[taskId] ?? 0;

  /// 获取队列位置（1-based, null 表示不在队列中）
  int? getQueuePosition(int taskId) => _queuePositions[taskId];

  /// 检查任务是否在队列中
  bool isInQueue(int taskId) => _repository?.isInQueue(taskId) ?? false;

  /// 检查任务是否正在操作（用于 UI 反馈）
  bool isOperating(int taskId) => _operatingTaskIds.contains(taskId);

  /// 添加下载任务（新架构 - 持久化到数据库）
  Future<DownloadTask?> addDownload({
    required String bvid,
    int? cid,
    required String savePath,
    String? title,
    String? artist,
    String? coverUrl,
    String? albumTitle,
  }) async {
    try {
      AppLogger.info('DownloadViewModel', '添加下载任务: $bvid, cid: $cid');

      final existingTask = await _repository!.getTaskByBvid(bvid, cid: cid);
      if (!ref.mounted) return null;
      if (existingTask != null) {
        AppLogger.info(
          'DownloadViewModel',
          '任务已存在: $bvid cid=$cid, 状态: ${existingTask.status}',
        );

        final completedFileExists =
            kIsWeb ||
            (existingTask.savePath.isNotEmpty &&
                File(existingTask.savePath).existsSync());

        if (existingTask.isCompleted && completedFileExists) {
          throw DownloadTaskException('任务已完成，保存在: ${existingTask.savePath}');
        } else if (existingTask.isActive) {
          throw DownloadTaskException('任务已在下载队列中');
        } else if (existingTask.status == DownloadStatus.paused ||
            existingTask.status == DownloadStatus.stalled) {
          if (existingTask.id != null) {
            await resumeDownload(existingTask.id!);
            if (!ref.mounted) return null;
            return await _repository!.getTaskByBvid(bvid, cid: cid);
          }
        } else if (existingTask.isFailed && existingTask.id != null) {
          await _repository!.deleteDownloadTask(existingTask.id!);
          if (!ref.mounted) return null;
        }
      }

      final taskId = await _repository!.addDownloadTask(
        bvid: bvid,
        cid: cid,
        savePath: savePath,
        title: title,
        artist: artist,
        coverUrl: coverUrl,
        albumTitle: albumTitle,
      );
      if (!ref.mounted) return null;

      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) return null;
      _updateQueuePositions();
      unawaited(_repository!.startDownload(taskId));

      _emitLoaded(tasks);

      return await _repository!.getTaskByBvid(bvid, cid: cid);
    } catch (e) {
      AppLogger.error('DownloadViewModel', '添加下载任务失败: $e');
      rethrow;
    }
  }

  /// 暂停下载
  Future<void> pauseDownload(int taskId) async {
    _operatingTaskIds.add(taskId);
    _emitLoaded(state.valueOrNull?.downloads ?? []);

    try {
      await _repository!.pauseDownload(taskId);
      _progressCleanupTimers.remove(taskId)?.cancel();
      _taskProgress.remove(taskId);

      AppLogger.info('DownloadViewModel', '已暂停任务: $taskId');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '暂停任务失败: $e');
      rethrow;
    } finally {
      _operatingTaskIds.remove(taskId);
      if (ref.mounted) {
        final tasks = await _repository!.getAllTasks();
        if (ref.mounted) {
          _updateQueuePositions();
          _emitLoaded(tasks);
        }
      }
    }
  }

  /// 恢复下载
  Future<void> resumeDownload(int taskId) async {
    _operatingTaskIds.add(taskId);
    _emitLoaded(state.valueOrNull?.downloads ?? []);

    try {
      await _repository!.resumeDownload(taskId);

      AppLogger.info('DownloadViewModel', '已恢复任务: $taskId');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '恢复任务失败: $e');
      rethrow;
    } finally {
      _operatingTaskIds.remove(taskId);
      if (ref.mounted) {
        final tasks = await _repository!.getAllTasks();
        if (ref.mounted) {
          _updateQueuePositions();
          _emitLoaded(tasks);
        }
      }
    }
  }

  /// 强制恢复下载（忽略卡死/失败状态）
  Future<void> forceResume(int taskId) async {
    _operatingTaskIds.add(taskId);
    _emitLoaded(state.valueOrNull?.downloads ?? []);

    try {
      await _repository!.forceResume(taskId);
      AppLogger.info('DownloadViewModel', '已强制恢复任务: $taskId');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '强制恢复任务失败: $e');
      rethrow;
    } finally {
      _operatingTaskIds.remove(taskId);
      if (ref.mounted) {
        final tasks = await _repository!.getAllTasks();
        if (ref.mounted) {
          _updateQueuePositions();
          _emitLoaded(tasks);
        }
      }
    }
  }

  /// 删除下载任务
  Future<void> deleteDownload(int taskId, {bool deleteFile = false}) async {
    final existingTask = state.valueOrNull?.downloads
        .cast<DownloadTask?>()
        .firstWhere((t) => t?.id == taskId, orElse: () => null);
    _operatingTaskIds.add(taskId);
    _emitLoaded(state.valueOrNull?.downloads ?? []);

    try {
      await _repository!.deleteDownloadTask(taskId, deleteFile: deleteFile);
      _progressCleanupTimers.remove(taskId)?.cancel();
      _taskProgress.remove(taskId);
      _queuePositions.remove(taskId);

      if (ref.mounted) {
        _invalidateDownloadProviders(
          bvid: existingTask?.bvid,
          cid: existingTask?.cid,
          trackId: existingTask?.trackId,
        );
      }

      AppLogger.info('DownloadViewModel', '已删除任务: $taskId');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '删除任务失败: $e');
      rethrow;
    } finally {
      _operatingTaskIds.remove(taskId);
      if (ref.mounted) {
        final tasks = await _repository!.getAllTasks();
        if (ref.mounted) {
          _updateQueuePositions();
          _emitLoaded(tasks);
        }
      }
    }
  }

  /// 取消下载
  Future<void> cancelDownload(int taskId) async {
    final existingTask = state.valueOrNull?.downloads
        .cast<DownloadTask?>()
        .firstWhere((t) => t?.id == taskId, orElse: () => null);
    _operatingTaskIds.add(taskId);
    _emitLoaded(state.valueOrNull?.downloads ?? []);

    try {
      await _repository!.cancelDownload(taskId);
      _progressCleanupTimers.remove(taskId)?.cancel();
      _taskProgress.remove(taskId);
      _queuePositions.remove(taskId);

      if (ref.mounted) {
        _invalidateDownloadProviders(
          bvid: existingTask?.bvid,
          cid: existingTask?.cid,
          trackId: existingTask?.trackId,
        );
      }

      AppLogger.info('DownloadViewModel', '已取消任务: $taskId');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '取消任务失败: $e');
      rethrow;
    } finally {
      _operatingTaskIds.remove(taskId);
      if (ref.mounted) {
        final tasks = await _repository!.getAllTasks();
        if (ref.mounted) {
          _updateQueuePositions();
          _emitLoaded(tasks);
        }
      }
    }
  }

  /// 清空已完成任务
  Future<void> clearCompleted() async {
    try {
      await _repository!.clearCompleted();

      if (!ref.mounted) return;
      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) return;

      _emitLoaded(tasks);
      AppLogger.info('DownloadViewModel', '清空已完成任务');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '清空任务失败: $e');
    }
  }

  /// 重试失败的任务
  Future<void> retryFailed() async {
    try {
      await _repository!.retryFailed();

      if (!ref.mounted) return;
      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) return;

      _emitLoaded(tasks);
      AppLogger.info('DownloadViewModel', '重试失败任务');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '重试失败: $e');
    }
  }

  /// 重试卡死的任务
  Future<void> retryStalledAll() async {
    try {
      await _repository!.retryStalledAll();

      if (!ref.mounted) return;
      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) return;

      _emitLoaded(tasks);
      AppLogger.info('DownloadViewModel', '重试卡死任务');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '重试卡死任务失败: $e');
    }
  }

  /// 暂停所有下载
  Future<void> pauseAll() async {
    try {
      await _repository!.pauseAll();

      if (!ref.mounted) return;
      final tasks = await _repository!.getAllTasks();
      if (!ref.mounted) return;
      _updateQueuePositions();

      _emitLoaded(tasks);
      AppLogger.info('DownloadViewModel', '暂停所有任务');
    } catch (e) {
      AppLogger.error('DownloadViewModel', '暂停所有任务失败: $e');
    }
  }

  /// 从 URL 提取 BVID
  String? extractBvid(String url) {
    final bvidRegex = RegExp(r'(BV[a-zA-Z0-9]{10})');
    final match = bvidRegex.firstMatch(url);
    return match?.group(1);
  }

  /// 清理标题字符串（移除非法字符）
  String sanitizeTitle(String input) {
    const pattern =
        r'[^\u4e00-\u9fa5a-zA-Z0-9\s（）\(\)【】\[\]{}《》《》""'
        '·！？，。：；、—…]';
    final sanitized = input.replaceAll(RegExp(pattern), '');
    return sanitized.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

/// DownloadModelState 扩展方法
extension DownloadModelStateX on DownloadModelState {
  /// 获取下载任务列表
  List<DownloadTask> get downloads =>
      maybeWhen(loaded: (tasks, _) => tasks, orElse: () => const []);

  /// 获取正在操作中的任务 ID 集合
  Set<int> get operatingTaskIds => maybeWhen(
    loaded: (_, operating) => operating,
    orElse: () => const <int>{},
  );
}
