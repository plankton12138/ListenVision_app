import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/app_logger.dart';
import '../../../data/repositories/repository_providers.dart';
import '../../../models/audio.dart';

part 'favorite_tracks_notifier.g.dart';

/// 收藏状态 Notifier
///
/// 独立管理收藏曲目 ID 集合，返回 `Set<String>`。
@Riverpod(keepAlive: true)
class FavoriteTracksNotifier extends _$FavoriteTracksNotifier {
  @override
  Future<Set<String>> build() async {
    final repo = ref.watch(playlistRepositoryProvider);
    return repo.getFavoriteTrackIds();
  }

  /// 切换收藏状态，返回操作后的状态
  Future<bool> toggle(
    String bvid, {
    String? title,
    String? artist,
    int? duration,
    String? coverUrl,
    String? localPath,
  }) async {
    final isFav = state.value?.contains(bvid) ?? false;
    final target = !isFav;
    return setFavorite(
      bvid,
      target,
      title: title,
      artist: artist,
      duration: duration,
      coverUrl: coverUrl,
      localPath: localPath,
    );
  }

  /// 显式设置收藏状态，返回操作后的状态
  Future<bool> setFavorite(
    String bvid,
    bool target, {
    String? title,
    String? artist,
    int? duration,
    String? coverUrl,
    String? localPath,
  }) async {
    final trackRepo = ref.read(trackRepositoryProvider);
    final trackDao = ref.read(trackDaoProvider);

    // 切换 tracks.is_favorite；若记录不存在则自动写入
    var track = await trackDao.getBySourceId(bvid);
    if (track == null) {
      if (!target) {
        if (!ref.mounted) return target;
        final current = Set<String>.from(state.value ?? {});
        current.remove(bvid);
        state = AsyncData(current);
        AppLogger.info('FavoriteTracksNotifier', '取消收藏(无本地记录): $bvid');
        return target;
      }
      track = await trackDao.saveFromAudio(
        Audio(
          id: bvid,
          title: (title != null && title.isNotEmpty) ? title : '未知标题',
          artist: artist,
          duration: duration,
          coverUrl: coverUrl,
          localPath: localPath,
        ),
      );
    }

    await trackRepo.toggleFavorite(
      track.id,
      target,
      title: title ?? track.title,
      artist: artist ?? track.artist,
      duration: duration ?? track.duration,
      coverUrl: coverUrl ?? track.coverUrl,
    );

    if (!ref.mounted) return target;

    // 乐观更新内存状态
    final current = Set<String>.from(state.value ?? {});
    if (target) {
      current.add(bvid);
    } else {
      current.remove(bvid);
    }
    state = AsyncData(current);

    AppLogger.info('FavoriteTracksNotifier', '收藏切换: $bvid -> $target');
    return target;
  }

  /// 检查是否已收藏
  bool isFavorited(String bvid) => state.value?.contains(bvid) ?? false;
}
