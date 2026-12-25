import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/network/dio_client.dart';
import '../../core/utils/app_logger.dart';
import '../../core/utils/local_track_id.dart';
import '../../models/playlist.dart';
import '../../services/bilibili_headers.dart';
import '../database/app_database.dart';
import '../database/playlist_dao.dart';

/// 歌单仓库
///
/// 负责歌单相关的本地数据操作
class PlaylistRepository {
  final AppDatabase _db;
  final PlaylistDao _playlistDao;
  final Dio _dio;

  PlaylistRepository({
    AppDatabase? db,
    PlaylistDao? playlistDao,
    Dio? dio,
  }) : _db = db ?? playlistDao?.appDatabase ?? AppDatabase.instance,
       _playlistDao = playlistDao ?? PlaylistDao(db ?? AppDatabase.instance),
       _dio = dio ?? DioClient.instance.dio;

  int? _parsePlaylistId(String id) {
    final parsed = int.tryParse(id);
    if (parsed == null || parsed <= 0) return null;
    return parsed;
  }

  Future<void> reorderItems(List<PlaylistItem> items) async {
    final playlistId = items.isEmpty
        ? null
        : _parsePlaylistId(items.first.playlistId ?? '');
    if (playlistId == null) return;
    await _playlistDao.reorderPlaylistItems(playlistId, [
      for (final item in items)
        if (int.tryParse(item.id ?? '') != null) {'id': int.parse(item.id!)},
    ]);
  }

  // ==================== 歌单详情 ====================

  /// 获取歌单详情（本地）
  Future<PlaylistDetail> getPlaylistDetail(String id) async {
    try {
      final idInt = _parsePlaylistId(id);
      if (idInt == null) {
        throw ArgumentError('无效的歌单ID: $id');
      }
      final playlistMap = await _playlistDao.getPlaylistById(idInt);
      if (playlistMap == null) {
        throw Exception('歌单不存在: $id');
      }
      final playlist = Playlist.fromDto(playlistMap);
      final itemsMap = await _playlistDao.getPlaylistItems(idInt);
      final items = itemsMap.map((m) {
        return PlaylistItem(
          id: m['id']?.toString(),
          playlistId: id,
          bvid: m['source_id'] as String? ?? m['bvid'] as String? ?? '',
          title: m['title'] as String?,
          artist: m['artist'] as String?,
          duration: m['duration'] as int?,
          coverUrl: m['cover_url'] as String?,
          localPath: m['local_path'] as String?,
          position: m['position'] as int? ?? 0,
          addedAt: m['added_at'] != null
              ? DateTime.tryParse(m['added_at'] as String)
              : null,
        );
      }).toList();
      return PlaylistDetail(playlist: playlist, items: items);
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取歌单详情失败: $e');
      rethrow;
    }
  }

  /// 从歌单中移除歌曲（本地）
  Future<bool> removePlaylistItem({
    required String playlistId,
    required String bvid,
  }) async {
    try {
      final idInt = _parsePlaylistId(playlistId);
      if (idInt == null) {
        AppLogger.warn('PlaylistRepository', '无效的歌单ID: $playlistId');
        return false;
      }
      final db = await _db.database;
      final trackMaps = await db.query(
        'tracks',
        columns: ['id'],
        where: 'source_id = ?',
        whereArgs: [bvid],
        limit: 1,
      );
      if (trackMaps.isEmpty) {
        AppLogger.warn('PlaylistRepository', '未找到歌曲: $bvid');
        return false;
      }
      final trackId = trackMaps.first['id'] as int;
      await _playlistDao.removeItemFromPlaylist(idInt, trackId);
      AppLogger.info('PlaylistRepository', '移除歌单项成功: $bvid from $playlistId');
      return true;
    } catch (e) {
      AppLogger.error('PlaylistRepository', '移除歌单项失败: $e');
      return false;
    }
  }

  /// 更新歌单（本地）
  Future<Playlist?> updatePlaylist({
    required String id,
    String? name,
    String? description,
    String? coverUrl,
  }) async {
    try {
      final idInt = _parsePlaylistId(id);
      if (idInt == null) {
        AppLogger.warn('PlaylistRepository', '无效的歌单ID: $id');
        return null;
      }
      final data = <String, dynamic>{};
      if (name != null) data['name'] = name;
      if (description != null) data['description'] = description;
      if (coverUrl != null) data['cover_url'] = coverUrl;
      await _playlistDao.updatePlaylist(idInt, data);
      final updated = await _playlistDao.getPlaylistById(idInt);
      AppLogger.info('PlaylistRepository', '更新歌单成功: $id');
      return updated != null ? Playlist.fromDto(updated) : null;
    } catch (e) {
      AppLogger.error('PlaylistRepository', '更新歌单失败: $e');
      rethrow;
    }
  }

  /// 删除歌单（本地）
  Future<bool> deletePlaylist(String id) async {
    try {
      final idInt = _parsePlaylistId(id);
      if (idInt == null) {
        AppLogger.warn('PlaylistRepository', '无效的歌单ID: $id');
        return false;
      }
      await _playlistDao.deletePlaylist(idInt);
      AppLogger.info('PlaylistRepository', '删除歌单成功: $id');
      return true;
    } catch (e) {
      AppLogger.error('PlaylistRepository', '删除歌单失败: $e');
      rethrow;
    }
  }

  // ==================== 本地歌单读取 ====================

  /// 获取用户歌单列表（等同于本地用户歌单）
  Future<List<Playlist>> getUserPlaylists() async {
    return getLocalUserPlaylists();
  }

  /// 获取歌单项（本地）
  Future<List<PlaylistItem>> getPlaylistItems(String id) async {
    try {
      final idInt = _parsePlaylistId(id);
      if (idInt == null) return [];
      final itemsMap = await _playlistDao.getPlaylistItems(idInt);
      return itemsMap.map((m) {
        return PlaylistItem(
          id: m['id']?.toString(),
          playlistId: id,
          bvid: m['source_id'] as String? ?? m['bvid'] as String? ?? '',
          title: m['title'] as String?,
          artist: m['artist'] as String?,
          duration: m['duration'] as int?,
          coverUrl: m['cover_url'] as String?,
          localPath: m['local_path'] as String?,
          position: m['position'] as int? ?? 0,
          addedAt: m['added_at'] != null
              ? DateTime.tryParse(m['added_at'] as String)
              : null,
        );
      }).toList();
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取歌单项失败: $e');
      return [];
    }
  }

  /// 创建歌单（本地）
  Future<Playlist?> createPlaylist({
    required String name,
    String? description,
    String? coverUrl,
  }) async {
    try {
      final id = await _playlistDao.insertPlaylist({
        'name': name,
        'description': description,
        'cover_url': coverUrl,
        'type': 'user',
      });
      final playlistMap = await _playlistDao.getPlaylistById(id);
      AppLogger.info('PlaylistRepository', '创建歌单成功: $name');
      return playlistMap != null ? Playlist.fromDto(playlistMap) : null;
    } catch (e) {
      AppLogger.error('PlaylistRepository', '创建歌单失败: $e');
      rethrow;
    }
  }

  /// 添加歌单项（本地）
  Future<bool> addPlaylistItem({
    required String playlistId,
    required String bvid,
    String? title,
    String? artist,
    int? duration,
    String? coverUrl,
    int? position,
  }) async {
    try {
      final pidInt = _parsePlaylistId(playlistId);
      if (pidInt == null) {
        AppLogger.warn('PlaylistRepository', '无效的歌单ID: $playlistId');
        return false;
      }
      final db = await _db.database;

      // 查找或创建 track
      final trackMaps = await db.query(
        'tracks',
        where: 'source_id = ?',
        whereArgs: [bvid],
        limit: 1,
      );

      final isLocal = bvid.startsWith('local_');
      int trackId;
      if (trackMaps.isNotEmpty) {
        trackId = trackMaps.first['id'] as int;

        // 即使 track 已存在，也更新其元数据（补全可能缺失的 title/artist/duration 等）
        final updateData = <String, dynamic>{
          'updated_at': DateTime.now().toIso8601String(),
        };
        final existingTitle = trackMaps.first['title'] as String?;
        if (title != null &&
            title.isNotEmpty &&
            (existingTitle == null ||
                existingTitle.isEmpty ||
                existingTitle == bvid)) {
          updateData['title'] = title;
        }
        if (artist != null && artist.isNotEmpty) {
          updateData['artist'] = artist;
        }
        if (coverUrl != null && coverUrl.isNotEmpty) {
          updateData['cover_url'] = coverUrl;
        }
        // 只有当现有 duration 为 null 或 0 时才更新（避免覆盖已有的有效值）
        final existingDuration = trackMaps.first['duration'] as int?;
        if (duration != null &&
            duration > 0 &&
            (existingDuration == null || existingDuration == 0)) {
          updateData['duration'] = duration;
        }

        await db.update(
          'tracks',
          updateData,
          where: 'id = ?',
          whereArgs: [trackId],
        );
      } else {
        final now = DateTime.now().toIso8601String();
        trackId = await db.insert('tracks', {
          'source_id': bvid,
          'source_type': isLocal ? 'local' : 'bilibili',
          'title': title ?? bvid,
          'artist': artist,
          'cover_url': coverUrl,
          'duration': duration ?? 0,
          'bvid': isLocal ? bvid : extractBvid(bvid),
          'created_at': now,
          'updated_at': now,
        });
      }

      // position 为 null 时由 PlaylistDao 在事务内自动计算 MAX(position) + 1
      await _playlistDao.addItemToPlaylist(pidInt, trackId, position);
      AppLogger.info('PlaylistRepository', '添加歌单项成功: $bvid -> $playlistId');
      return true;
    } catch (e) {
      AppLogger.error('PlaylistRepository', '添加歌单项失败: $e');
      rethrow;
    }
  }

  /// 获取收藏列表（本地，从 tracks 表中获取 is_favorite=1 的记录）
  Future<List<PlaylistItem>> getFavorites({
    int page = 1,
    int pageSize = 20,
  }) async {
    try {
      final db = await _db.database;
      final safePage = page < 1 ? 1 : page;
      final offset = (safePage - 1) * pageSize;
      final tracks = await db.query(
        'tracks',
        where: 'is_favorite = ?',
        whereArgs: [1],
        orderBy: 'updated_at DESC',
        limit: pageSize,
        offset: offset,
      );
      return tracks.map((m) {
        return PlaylistItem(
          bvid: m['source_id'] as String? ?? m['bvid'] as String? ?? '',
          title: m['title'] as String?,
          artist: m['artist'] as String?,
          duration: m['duration'] as int?,
          coverUrl: m['cover_url'] as String?,
          localPath: m['local_path'] as String?,
          position: 0,
        );
      }).toList();
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取收藏列表失败: $e');
      return [];
    }
  }

  /// 获取收藏曲目 ID 集合（用于快速查找）
  Future<Set<String>> getFavoriteTrackIds() async {
    try {
      final db = await _db.database;
      final rows = await db.query(
        'tracks',
        where: 'is_favorite = ?',
        whereArgs: [1],
        columns: ['source_id'],
      );
      return rows.map((r) => r['source_id'] as String).toSet();
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取收藏ID失败: $e');
      return {};
    }
  }

  /// 生成歌单封面（2x2 拼图）
  ///
  /// 取前 4 首歌曲封面拼成 256x256 网格，保存为本地 PNG。
  /// 至少需要 2 首有封面的歌曲才会生成。
  Future<String?> generatePlaylistCover(String playlistId) async {
    final images = <ui.Image>[];
    ui.Picture? picture;
    ui.Image? outputImage;
    try {
      final items = await getPlaylistItems(playlistId);
      if (items.length < 2) return null;

      final coverUrls = items
          .take(4)
          .map((i) => i.coverUrl)
          .where((u) => u != null && u.isNotEmpty)
          .toList();
      if (coverUrls.isEmpty) return null;

      // 下载封面图片
      for (final url in coverUrls) {
        ui.Codec? codec;
        try {
          final bytes = await _downloadImage(url!);
          codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          images.add(frame.image);
        } catch (_) {
          // 单张下载失败不影响其他封面
        } finally {
          codec?.dispose();
        }
      }
      if (images.length < 2) return null;

      const tileSize = 128.0;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const gridSize = 2;
      for (var i = 0; i < images.length; i++) {
        final x = (i % gridSize) * tileSize;
        final y = (i ~/ gridSize) * tileSize;
        canvas.drawImageRect(
          images[i],
          Rect.fromLTWH(
            0,
            0,
            images[i].width.toDouble(),
            images[i].height.toDouble(),
          ),
          Rect.fromLTWH(x, y, tileSize, tileSize),
          Paint(),
        );
      }
      picture = recorder.endRecording();
      outputImage = await picture.toImage(
        (tileSize * gridSize).toInt(),
        (tileSize * gridSize).toInt(),
      );
      final byteData = await outputImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (byteData == null) return null;
      final pngBytes = byteData.buffer.asUint8List();

      final dir = await getApplicationDocumentsDirectory();
      final coverDir = Directory('${dir.path}/playlist_covers');
      await coverDir.create(recursive: true);
      final coverPath = '${coverDir.path}/$playlistId.png';
      await File(coverPath).writeAsBytes(pngBytes);

      AppLogger.info('PlaylistRepository', '生成歌单封面成功: $coverPath');
      return coverPath;
    } catch (e) {
      AppLogger.error('PlaylistRepository', '生成封面失败: $e');
      return null;
    } finally {
      outputImage?.dispose();
      picture?.dispose();
      for (final image in images) {
        image.dispose();
      }
    }
  }

  /// 下载图片二进制数据（使用 Dio + B 站请求头 + 超时 + 状态码校验）
  Future<Uint8List> _downloadImage(String url) async {
    final normalizedUrl = normalizeBilibiliUrl(url);
    final response = await _dio.get<List<int>>(
      normalizedUrl,
      options: Options(
        responseType: ResponseType.bytes,
        headers: bilibiliHeaders,
        sendTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
      ),
    );
    final statusCode = response.statusCode ?? 0;
    if (statusCode < 200 || statusCode >= 300 || response.data == null) {
      throw HttpException(
        '下载封面失败: HTTP $statusCode',
        uri: Uri.tryParse(normalizedUrl),
      );
    }
    return Uint8List.fromList(response.data!);
  }

  /// 获取本地歌单列表（离线支持）
  Future<List<Playlist>> getLocalPlaylists() async {
    try {
      final maps = await _playlistDao.getAllPlaylists();
      return maps.map((m) => Playlist.fromDto(m)).toList();
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取本地歌单失败: $e');
      return [];
    }
  }

  /// 获取本地用户歌单
  Future<List<Playlist>> getLocalUserPlaylists() async {
    try {
      final maps = await _playlistDao.getUserPlaylists();
      return maps.map((m) => Playlist.fromDto(m)).toList();
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取本地用户歌单失败: $e');
      return [];
    }
  }

  /// 获取本地系统歌单
  Future<List<Playlist>> getLocalSystemPlaylists() async {
    try {
      final maps = await _playlistDao.getSystemPlaylists();
      return maps.map((m) => Playlist.fromDto(m)).toList();
    } catch (e) {
      AppLogger.error('PlaylistRepository', '获取本地系统歌单失败: $e');
      return [];
    }
  }
}
