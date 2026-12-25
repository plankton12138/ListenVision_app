import 'package:sqflite/sqflite.dart';

import '../../core/utils/app_logger.dart';
import 'app_database.dart';

/// 播放历史数据访问对象
///
/// 提供对 play_history 表的分页查询、去重、统计等操作。
/// 软限制保留最近 2000 条记录。
class PlayHistoryDao {
  final AppDatabase _db;

  PlayHistoryDao(this._db);

  /// 关联的底层数据库实例（供 Repository 复用注入依赖）
  AppDatabase get appDatabase => _db;

  /// 分页获取播放历史（去重：同一 source_id 只保留最新一条）
  Future<List<Map<String, dynamic>>> getHistory({
    int page = 1,
    int pageSize = 50,
  }) async {
    final db = await _db.database;
    final safePage = page < 1 ? 1 : page;
    final offset = (safePage - 1) * pageSize;
    return await db.rawQuery(
      '''
      SELECT ph.* FROM play_history ph
      INNER JOIN (
        SELECT source_id, MAX(played_at) AS max_played
        FROM play_history
        WHERE source_id IS NOT NULL AND source_id != ''
        GROUP BY source_id
      ) latest ON ph.source_id = latest.source_id AND ph.played_at = latest.max_played
      GROUP BY ph.source_id
      ORDER BY ph.played_at DESC
      LIMIT ? OFFSET ?
      ''',
      [pageSize, offset],
    );
  }

  /// 插入或更新播放历史（同 source_id 则更新 played_at）
  Future<void> upsert(
    Map<String, dynamic> history, {
    int maxRows = 2000,
  }) async {
    final sourceId = history['source_id'] as String?;
    if (sourceId == null || sourceId.isEmpty) return;

    final data = Map<String, dynamic>.from(history)..remove('id');

    await _db.transaction((txn) async {
      final existing = await txn.query(
        'play_history',
        where: 'source_id = ?',
        whereArgs: [sourceId],
        orderBy: 'played_at DESC',
        limit: 1,
      );

      data['played_at'] ??= DateTime.now().toIso8601String();

      if (existing.isNotEmpty) {
        final id = existing.first['id'] as int;
        await txn.update(
          'play_history',
          data,
          where: 'id = ?',
          whereArgs: [id],
        );
        AppLogger.debug('PlayHistoryDao', '更新播放历史: $sourceId');
      } else {
        await txn.insert('play_history', data);
        AppLogger.debug('PlayHistoryDao', '插入播放历史: $sourceId');
      }

      // 软限制：保留最近 maxRows 条
      await _enforceLimit(txn, maxRows);
    });
  }

  /// 删除单条
  Future<void> deleteById(int id) async {
    final db = await _db.database;
    await db.delete('play_history', where: 'id = ?', whereArgs: [id]);
  }

  /// 批量删除（空列表防御 + 分块兼容 SQLite 参数数量限制）
  Future<void> deleteByIds(List<int> ids) async {
    if (ids.isEmpty) return;
    final uniqueIds = ids.toSet().toList();
    await _db.transaction((txn) async {
      for (var start = 0; start < uniqueIds.length; start += 500) {
        final chunk = uniqueIds.sublist(
          start,
          (start + 500).clamp(0, uniqueIds.length),
        );
        final placeholders = List.filled(chunk.length, '?').join(',');
        await txn.delete(
          'play_history',
          where: 'id IN ($placeholders)',
          whereArgs: chunk,
        );
      }
    });
  }

  /// 清空
  Future<void> clearAll() async {
    final db = await _db.database;
    await db.delete('play_history');
  }

  /// 聚合统计
  Future<Map<String, dynamic>> getStats() async {
    final db = await _db.database;
    final total = await db.rawQuery('SELECT COUNT(*) as c FROM play_history');
    final unique = await db.rawQuery(
      'SELECT COUNT(DISTINCT source_id) as c FROM play_history',
    );
    return {
      'totalPlays': total.first['c'] ?? 0,
      'uniqueTracks': unique.first['c'] ?? 0,
    };
  }

  /// 软限制：超出 maxRows 则删除最旧的
  Future<void> _enforceLimit(DatabaseExecutor db, int maxRows) async {
    if (maxRows < 0) return;
    final count = await db.rawQuery('SELECT COUNT(*) as c FROM play_history');
    final total = count.first['c'] as int? ?? 0;
    if (total > maxRows) {
      final deleted = await db.rawDelete(
        '''
        DELETE FROM play_history WHERE id IN (
          SELECT id FROM play_history ORDER BY played_at ASC, id ASC LIMIT ?
        )
        ''',
        [total - maxRows],
      );
      AppLogger.info('PlayHistoryDao', '清理 $deleted 条旧历史');
    }
  }
}
