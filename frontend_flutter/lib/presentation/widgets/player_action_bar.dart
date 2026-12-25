import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:listenvision/core/utils/app_logger.dart';
import 'package:listenvision/core/utils/image_helper.dart';
import 'package:listenvision/core/utils/local_track_id.dart';
import 'package:listenvision/models/online_playable.dart';
import 'package:listenvision/models/playable_audio.dart';
import 'package:listenvision/models/playlist.dart';
import 'package:listenvision/presentation/providers.dart';
import 'package:listenvision/presentation/widgets/audio/audio_action_menu.dart';

/// 播放器底部操作栏
///
/// 包含收藏、添加到歌单、更多等操作按钮
class PlayerActionBar extends ConsumerWidget {
  const PlayerActionBar({super.key});

  String _canonicalTrackId(PlayableAudio playable) {
    if (!playable.isOnline) return playable.id;
    if (playable is OnlinePlayable) return playable.bvid;
    return extractBvid(playable.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentId = ref.watch(
      playbackViewModelProvider.select((s) {
        final playable = s.currentPlayable;
        if (playable == null) return '';
        return _canonicalTrackId(playable);
      }),
    );

    if (currentId.isEmpty) {
      return const Text('暂无播放内容', style: TextStyle(color: Colors.grey));
    }

    // 收藏状态由 FavoriteTracksNotifier 管理
    final isFavorited = ref.watch(
      favoriteTracksProvider.select(
        (async) =>
            async.whenOrNull(data: (ids) => ids.contains(currentId)) ?? false,
      ),
    );

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _ActionButton(
          icon: isFavorited ? Icons.favorite : Icons.favorite_border,
          label: '收藏',
          iconColor: isFavorited ? Theme.of(context).colorScheme.error : null,
          onTap: () => _handleFavorite(context, ref),
        ),
        _ActionButton(
          icon: Icons.playlist_add,
          label: '添加',
          onTap: () => _handleAddToPlaylist(context, ref),
        ),
        _ActionButton(
          icon: Icons.more_horiz,
          label: '更多',
          onTap: () => _handleMore(context, ref),
        ),
      ],
    );
  }

  /// 处理收藏按钮点击
  ///
  /// 切换当前播放歌曲的收藏状态（本地操作，无需登录）。
  /// 使用 FavoriteTracksNotifier 管理收藏状态。
  Future<void> _handleFavorite(BuildContext context, WidgetRef ref) async {
    final playerState = ref.read(playbackViewModelProvider);

    final currentPlayable = playerState.currentPlayable;
    if (currentPlayable == null) return;

    final bvid = _canonicalTrackId(currentPlayable);

    AppLogger.logButtonClick(
      '收藏',
      'PlayerActionBar',
      parameters: {'bvid': bvid, 'title': currentPlayable.title},
    );

    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final favoriteNotifier = ref.read(favoriteTracksProvider.notifier);
      final target = await favoriteNotifier.toggle(
        bvid,
        title: currentPlayable.title,
        artist: currentPlayable.artist,
        duration: currentPlayable.duration,
        coverUrl: currentPlayable.coverUrl,
      );

      _showSnackBarWithMessenger(
        messenger,
        target ? '已添加到我喜欢' : '已从我喜欢移除',
        Colors.green,
      );
    } catch (e) {
      AppLogger.error('PlayerActionBar', '收藏操作失败: $e');
      _showSnackBarWithMessenger(messenger, '操作失败: $e', Colors.red);
    }
  }

  /// 处理添加到歌单
  void _handleAddToPlaylist(BuildContext context, WidgetRef ref) {
    final playerState = ref.read(playbackViewModelProvider);
    final currentPlayable = playerState.currentPlayable;

    if (currentPlayable == null) {
      _showSnackBar(context, '当前没有播放内容', Colors.orange);
      return;
    }

    final bvid = _canonicalTrackId(currentPlayable);
    AppLogger.logButtonClick('添加到歌单', 'PlayerActionBar');

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _PlaylistSelectorForPlayer(
        bvid: bvid,
        title: currentPlayable.title,
        artist: currentPlayable.artist,
        coverUrl: currentPlayable.coverUrl,
        duration: currentPlayable.duration,
      ),
    );
  }

  /// 处理更多选项
  void _handleMore(BuildContext context, WidgetRef ref) {
    final playerState = ref.read(playbackViewModelProvider);
    final currentPlayable = playerState.currentPlayable;

    if (currentPlayable == null) {
      _showSnackBar(context, '当前没有播放内容', Colors.orange);
      return;
    }

    final bvid = _canonicalTrackId(currentPlayable);
    AppLogger.logButtonClick('更多选项', 'PlayerActionBar');

    AudioActionMenu.show(
      context,
      bvid: bvid,
      title: currentPlayable.title,
      artist: currentPlayable.artist,
      coverUrl: currentPlayable.coverUrl,
      duration: currentPlayable.duration,
      showDownload: currentPlayable.isOnline,
      showOpenInBrowser: currentPlayable.isOnline,
    );
  }

  /// 显示提示消息
  ///
  /// 参数:
  /// - [context] BuildContext
  /// - [message] 要显示的消息内容
  /// - [backgroundColor] 消息背景颜色
  void _showSnackBar(
    BuildContext context,
    String message,
    Color backgroundColor,
  ) {
    _showSnackBarWithMessenger(
      ScaffoldMessenger.maybeOf(context),
      message,
      backgroundColor,
    );
  }

  void _showSnackBarWithMessenger(
    ScaffoldMessengerState? messenger,
    String message,
    Color backgroundColor,
  ) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: backgroundColor.withAlpha(200),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}

/// 操作按钮组件
///
/// 用于显示播放器操作栏中的单个按钮（图标+文字）。
class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? iconColor;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: iconColor),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

/// 歌单选择器（用于播放器添加到歌单）
class _PlaylistSelectorForPlayer extends ConsumerStatefulWidget {
  final String bvid;
  final String title;
  final String? artist;
  final String? coverUrl;
  final int? duration;

  const _PlaylistSelectorForPlayer({
    required this.bvid,
    required this.title,
    this.artist,
    this.coverUrl,
    this.duration,
  });

  @override
  ConsumerState<_PlaylistSelectorForPlayer> createState() =>
      _PlaylistSelectorForPlayerState();
}

class _PlaylistSelectorForPlayerState
    extends ConsumerState<_PlaylistSelectorForPlayer> {
  final TextEditingController _nameController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playlistState = ref.watch(playlistListProvider);

    return playlistState.when(
      data: (playlists) {
        final userPlaylists = playlists.where((p) => p.isUserPlaylist).toList();
        return _buildContent(context, userPlaylists);
      },
      loading: () => _buildContent(context, <Playlist>[]),
      error: (_, _) => _buildContent(context, <Playlist>[]),
    );
  }

  Widget _buildContent(BuildContext context, List<Playlist> userPlaylists) {
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.symmetric(vertical: 12),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).dividerColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Text('选择歌单', style: Theme.of(context).textTheme.titleLarge),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.add),
                      onPressed: _showCreatePlaylistDialog,
                      tooltip: '创建新歌单',
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: userPlaylists.isEmpty
                    ? const Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.playlist_add,
                              size: 48,
                              color: Colors.grey,
                            ),
                            SizedBox(height: 16),
                            Text('暂无歌单，点击 + 创建'),
                          ],
                        ),
                      )
                    : ListView.builder(
                        controller: scrollController,
                        itemCount: userPlaylists.length,
                        itemBuilder: (context, index) {
                          final playlist = userPlaylists[index];
                          return ListTile(
                            leading: Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: playlist.hasCover
                                    ? null
                                    : Theme.of(
                                        context,
                                      ).colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: playlist.hasCover
                                  ? ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: ImageHelper.networkImage(
                                        playlist.coverUrl!,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) =>
                                            const Icon(Icons.playlist_play),
                                      ),
                                    )
                                  : const Icon(Icons.playlist_play),
                            ),
                            title: Text(playlist.name),
                            subtitle: Text('${playlist.itemCount} 首歌曲'),
                            onTap: () => _addToPlaylist(playlist.id),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _showCreatePlaylistDialog() {
    _nameController.clear();
    final messenger = ScaffoldMessenger.maybeOf(context);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('创建新歌单'),
        content: TextField(
          controller: _nameController,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '歌单名称',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () async {
              final name = _nameController.text.trim();
              if (name.isEmpty) {
                _showSnackBarWithMessenger(messenger, '请输入歌单名称', Colors.orange);
                return;
              }

              Navigator.pop(dialogContext);

              final playlistNotifier = ref.read(playlistListProvider.notifier);
              final newPlaylist = await playlistNotifier.createPlaylist(
                name: name,
              );

              if (newPlaylist != null && mounted) {
                _addToPlaylist(newPlaylist.id);
              }
            },
            child: const Text('创建'),
          ),
        ],
      ),
    );
  }

  Future<void> _addToPlaylist(String playlistId) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final playlistNotifier = ref.read(playlistListProvider.notifier);
    try {
      AppLogger.info('PlayerActionBar', '添加到歌单: ${widget.bvid} -> $playlistId');

      final success = await playlistNotifier.addItem(
        playlistId,
        widget.bvid,
        title: widget.title,
        artist: widget.artist,
        duration: widget.duration,
        coverUrl: widget.coverUrl,
      );

      if (mounted) {
        Navigator.pop(context);
      }

      if (success) {
        _showSnackBarWithMessenger(messenger, '已添加到歌单', Colors.green);
      } else {
        _showSnackBarWithMessenger(messenger, '添加失败', Colors.red);
      }
    } catch (e) {
      AppLogger.error('PlayerActionBar', '添加到歌单失败: $e');
      if (mounted) {
        Navigator.pop(context);
      }
      _showSnackBarWithMessenger(messenger, '操作失败: $e', Colors.red);
    }
  }

  void _showSnackBarWithMessenger(
    ScaffoldMessengerState? messenger,
    String message,
    Color backgroundColor,
  ) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: backgroundColor.withAlpha(200),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}
