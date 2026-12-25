import 'dart:async';

import '../../core/utils/app_logger.dart';
import '../../core/utils/local_track_id.dart';
import '../../models/audio.dart';
import '../../models/play_history.dart';
import '../database/app_database.dart';
import '../database/play_history_dao.dart';

class PlayHistoryRepository {
  final AppDatabase _db;
  final PlayHistoryDao _dao;
  final StreamController<List<PlayHistory>> _controller =
      StreamController<List<PlayHistory>>.broadcast();

  PlayHistoryRepository({AppDatabase? db, PlayHistoryDao? dao})
    : _db = db ?? dao?.appDatabase ?? AppDatabase.instance,
      _dao = dao ?? PlayHistoryDao(db ?? AppDatabase.instance);

  /// 监听历史变更的 Stream
  Stream<List<PlayHistory>> watchHistory() => _controller.stream;

  /// 分页获取历史
  Future<List<PlayHistory>> getPlayHistory({
    int page = 1,
    int pageSize = 50,
  }) async {
    try {
      final maps = await _dao.getHistory(page: page, pageSize: pageSize);
      final history = maps.map(_parseRow).toList();
      AppLogger.debug(
        'PlayHistoryRepository',
        '加载历史: page=$page, ${history.length}条',
      );
      return history;
    } catch (e) {
      AppLogger.error('PlayHistoryRepository', '获取历史失败: $e');
      return [];
    }
  }

  /// 记录播放
  ///
  /// [bvid] 为曲目唯一标识（存入 `source_id`，多 P 结合 [cid] 规范化）；
  /// [sourceId] 为播放来源标识（如歌单 ID / 搜索关键词，存入 `origin_id`，绝不覆盖 `source_id`）。
  Future<void> recordPlay({
    required String bvid,
    int? cid,
    String? title,
    String? artist,
    int? duration,
    String? coverUrl,
    int? progress,
    String? sourceType,
    String? sourceId,
  }) async {
    try {
      final trackSourceId = (cid != null && cid > 0 && !bvid.startsWith('local_'))
          ? bilibiliTrackSourceId(extractBvid(bvid), cid: cid)
          : bvid;
      final map = <String, dynamic>{
        'source_id': trackSourceId,
        'title': title ?? bvid,
        'artist': artist ?? '',
        'cover_url': coverUrl ?? '',
        'duration': duration ?? 0,
        'position': progress ?? 0,
        'source_type': ?sourceType,
        'origin_id': ?sourceId,
      };
      await _dao.upsert(map);
      await _notifyChange();
    } catch (e) {
      AppLogger.error('PlayHistoryRepository', '记录播放失败: $e');
    }
  }

  /// 删除单条
  Future<void> deleteById(int id) async {
    await _dao.deleteById(id);
    await _notifyChange();
  }

  /// 批量删除
  Future<void> deleteByIds(List<int> ids) async {
    if (ids.isEmpty) return;
    await _dao.deleteByIds(ids);
    await _notifyChange();
  }

  /// 清空
  Future<void> clearAll() async {
    await _dao.clearAll();
    await _notifyChange();
  }

  /// 获取收藏曲目 ID 集合
  Future<Set<String>> getFavoriteTrackIds() async {
    final db = await _db.database;
    final rows = await db.query(
      'tracks',
      where: 'is_favorite = ?',
      whereArgs: [1],
      columns: ['source_id'],
    );
    return rows.map((r) => r['source_id'] as String).toSet();
  }

  // --- private ---

  PlayHistory _parseRow(Map<String, dynamic> map) {
    final trackSourceId = map['source_id'] as String? ?? '';
    final isBili =
        trackSourceId.startsWith('BV') || trackSourceId.startsWith('bv');
    final audioId = isBili ? extractBvid(trackSourceId) : trackSourceId;
    final cid = isBili ? extractCid(trackSourceId) : null;
    return PlayHistory(
      id: map['id']?.toString() ?? '',
      userId: '',
      audio: Audio(
        id: audioId,
        cid: cid,
        title: map['title'] as String? ?? '',
        artist: map['artist'] as String?,
        duration: map['duration'] as int?,
        coverUrl: map['cover_url'] as String?,
      ),
      playedAt:
          DateTime.tryParse(map['played_at'] as String? ?? '') ??
          DateTime.now(),
      progress: map['position'] as int? ?? 0,
      source: _parseSource(
        map['source_type'] as String?,
        map['origin_id'] as String?,
      ),
    );
  }

  PlaySource? _parseSource(String? type, String? originId) {
    if (type == null) return null;
    switch (type) {
      case 'playlist':
        return PlaySource.playlist(originId ?? '');
      case 'search':
        return PlaySource.search(originId ?? '');
      case 'history':
        return const PlaySource.history();
      case 'manual':
        return const PlaySource.manual();
      default:
        return null;
    }
  }

  Future<void> _notifyChange() async {
    final history = await getPlayHistory(pageSize: 50);
    if (!_controller.isClosed) _controller.add(history);
  }

  void dispose() {
    _controller.close();
  }
}
