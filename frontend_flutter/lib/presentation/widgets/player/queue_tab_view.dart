import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:listenvision/core/utils/image_helper.dart';

import '../../../core/utils/app_logger.dart';
import '../../../models/play_mode.dart';
import '../../../models/queue_source.dart';
import '../../viewmodels/player/queue_viewmodel.dart';
import 'queue_item_tile.dart';

/// 正在播放 Tab
///
/// 显示当前播放队列，支持点击播放、删除等操作
class QueueTabView extends ConsumerStatefulWidget {
  final ScrollController? scrollController;

  const QueueTabView({super.key, this.scrollController});

  @override
  ConsumerState<QueueTabView> createState() => _QueueTabViewState();
}

class _QueueTabViewState extends ConsumerState<QueueTabView> {
  static const double _estimatedItemHeight = 72.0;

  ScrollController? _fallbackController;

  ScrollController get _effectiveScrollController {
    if (widget.scrollController != null) {
      return widget.scrollController!;
    }
    return _fallbackController ??= ScrollController();
  }

  @override
  void dispose() {
    _fallbackController?.dispose();
    super.dispose();
  }

  void _scrollToCurrentTrack(int currentIndex) {
    final controller = _effectiveScrollController;
    if (!controller.hasClients) return;
    final maxExtent = controller.position.maxScrollExtent;
    final targetOffset = (currentIndex * _estimatedItemHeight).clamp(
      0.0,
      maxExtent,
    );
    controller.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final queueState = ref.watch(queueViewModelProvider);
    final queue = queueState.queue;
    final tracks = queue?.tracks;
    final currentIndex = queue?.currentIndex;
    final isEmpty = tracks?.isEmpty ?? true;

    if (isEmpty) {
      return _buildEmptyState(context);
    }

    return Column(
      children: [
        // 来源信息栏
        _buildSourceInfo(context, ref, queueState),

        // 播放模式栏
        _buildPlayModeBar(context, ref, queueState),

        Expanded(
          child: ListView.builder(
            controller: _effectiveScrollController,
            padding: const EdgeInsets.only(bottom: 100),
            itemCount: tracks!.length,
            itemBuilder: (context, index) {
              final playable = tracks[index];
              final isCurrent = currentIndex == index;

              return QueueItemTile(
                key: ValueKey('${playable.id}_$index'),
                playable: playable,
                index: index,
                isCurrent: isCurrent,
              );
            },
          ),
        ),

        // 底部操作栏
        _buildBottomActions(context, ref, queueState),
      ],
    );
  }

  /// 构建来源信息栏
  Widget _buildSourceInfo(
    BuildContext context,
    WidgetRef ref,
    QueueState queueState,
  ) {
    final source = queueState.queue?.source;
    if (source == null) return const SizedBox.shrink();

    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor, width: 1)),
      ),
      child: Row(
        children: [
          const Icon(Icons.playlist_play, size: 18),
          const SizedBox(width: 8),
          const Text('来自: ', style: TextStyle(fontSize: 14)),
          Expanded(
            child: GestureDetector(
              onTap: () {
                AppLogger.logButtonClick('来源信息', 'QueueTabView');
                _handleSourceTap(context, source);
              },
              child: Text(
                source.name,
                style: TextStyle(
                  color: theme.colorScheme.primary,
                  fontSize: 14,
                  decoration: TextDecoration.underline,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (source.coverUrl != null) ...[
            const SizedBox(width: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: ImageHelper.networkImage(
                source.coverUrl!,
                width: 32,
                height: 32,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) {
                  return Container(
                    width: 32,
                    height: 32,
                    color: Colors.grey[300],
                    child: const Icon(Icons.album, size: 16),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 构建播放模式栏
  Widget _buildPlayModeBar(
    BuildContext context,
    WidgetRef ref,
    QueueState queueState,
  ) {
    final theme = Theme.of(context);
    final playMode = queueState.queue?.playMode ?? PlayMode.sequence;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: theme.dividerColor.withValues(alpha: 0.5),
            width: 1,
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            '${queueState.queue?.tracks.length ?? 0} 首歌曲',
            style: TextStyle(color: Colors.grey[600], fontSize: 13),
          ),
          // 播放模式切换按钮
          InkWell(
            onTap: () {
              AppLogger.logButtonClick(
                '切换播放模式',
                'QueueTabView',
                parameters: {'currentMode': playMode.name},
              );
              ref.read(queueViewModelProvider.notifier).togglePlayMode();
            },
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    playMode.icon,
                    style: const TextStyle(fontSize: 14),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    playMode.displayName,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 处理来源点击
  void _handleSourceTap(BuildContext context, QueueSource source) {
    switch (source.type) {
      case SourceType.userPlaylist:
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('即将跳转到歌单: ${source.name}')));
        break;
      case SourceType.favorites:
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('即将跳转到收藏页')));
        break;
      case SourceType.history:
      case SourceType.search:
      case SourceType.manual:
        break;
    }
  }

  /// 构建空状态
  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.queue_music, size: 64, color: Colors.grey[400]),
          const SizedBox(height: 16),
          const Text('播放列表为空', style: TextStyle(fontSize: 16)),
        ],
      ),
    );
  }

  /// 构建底部操作栏
  Widget _buildBottomActions(
    BuildContext context,
    WidgetRef ref,
    QueueState queueState,
  ) {
    final currentIndex = queueState.queue?.currentIndex ?? -1;
    final trackCount = queueState.queue?.tracks.length ?? 0;
    final canLocate = currentIndex >= 0 && currentIndex < trackCount;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Theme.of(context).dividerColor, width: 1),
        ),
      ),
      child: Row(
        children: [
          // 定位按钮
          TextButton.icon(
            onPressed: canLocate
                ? () {
                    AppLogger.logButtonClick('定位当前歌曲', 'QueueTabView');
                    _scrollToCurrentTrack(currentIndex);
                  }
                : null,
            icon: const Icon(Icons.location_on),
            label: const Text('定位'),
          ),
          const SizedBox(width: 16),
          // 清空按钮
          TextButton.icon(
            onPressed: trackCount == 0
                ? null
                : () => _showClearConfirmDialog(context, ref),
            icon: const Icon(Icons.clear_all),
            label: const Text('清空'),
          ),
        ],
      ),
    );
  }

  /// 显示清空确认对话框
  void _showClearConfirmDialog(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空播放列表'),
        content: const Text('确定要清空播放列表吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              ref.read(queueViewModelProvider.notifier).clear();
              Navigator.pop(context);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }
}
