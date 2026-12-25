import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/core/utils/local_track_id.dart';
import 'package:listenvision/data/database/app_database.dart';
import 'package:listenvision/data/database/download_task_dao.dart';
import 'package:listenvision/data/database/local_music_database.dart';
import 'package:listenvision/data/database/play_history_dao.dart';
import 'package:listenvision/data/database/playlist_dao.dart';
import 'package:listenvision/data/database/track_dao.dart';
import 'package:listenvision/data/repositories/history_repository.dart';
import 'package:listenvision/data/repositories/playlist_repository.dart';
import 'package:listenvision/data/repositories/track_repository.dart';
import 'package:listenvision/models/audio.dart';
import 'package:listenvision/models/cached_track.dart';
import 'package:listenvision/models/download_task.dart';
import 'package:listenvision/models/history_group.dart';
import 'package:listenvision/models/local_audio.dart';
import 'package:listenvision/models/local_playable.dart';
import 'package:listenvision/models/online_playable.dart';
import 'package:listenvision/models/play_history.dart';
import 'package:listenvision/models/play_mode.dart';
import 'package:listenvision/models/playlist.dart';
import 'package:listenvision/models/queue_source.dart';
import 'package:listenvision/models/recommendation.dart';
import 'package:listenvision/services/bilibili_api_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeVideoInfoApi extends BilibiliApiService {
  Map<String, dynamic> videoInfo = const {};

  @override
  Future<Map<String, dynamic>> getVideoInfo(
    String bvid, {
    CancelToken? cancelToken,
  }) async {
    return videoInfo;
  }
}

void main() {
  sqfliteFfiInit();

  group('local_track_id 与多 P 工具函数', () {
    test('localIdFromPath 确定性生成 SHA-256 摘要，并区分 Windows 与 Unix 大小写规则', () {
      final winA = localIdFromPath(r'C:\Users\Music\Song.mp3');
      final winB = localIdFromPath('c:/users/music/song.mp3');
      expect(winA, winB);
      expect(winA, matches(RegExp(r'^local_[0-9a-f]{16}$')));

      final unixUpper = localIdFromPath('/storage/emulated/0/Music/Song.mp3');
      final unixLower = localIdFromPath('/storage/emulated/0/Music/song.mp3');
      expect(unixUpper, isNot(equals(unixLower)));
      expect(unixUpper, matches(RegExp(r'^local_[0-9a-f]{16}$')));
    });

    test('bilibiliTrackSourceId / extractBvid / extractCid 规范处理单 P、多 P 与本地 ID', () {
      expect(bilibiliTrackSourceId('BV1xx'), 'BV1xx');
      expect(bilibiliTrackSourceId('BV1xx', cid: 0), 'BV1xx');
      expect(bilibiliTrackSourceId('BV1xx', cid: 12345), 'BV1xx_p12345');

      expect(extractBvid('BV1xx_p12345'), 'BV1xx');
      expect(extractBvid('BV1xx_12345'), 'BV1xx');
      expect(extractBvid('BV1xx'), 'BV1xx');
      expect(extractBvid('local_1234567890123456'), 'local_1234567890123456');

      expect(extractCid('BV1xx_p12345'), 12345);
      expect(extractCid('BV1xx_12345'), 12345);
      expect(extractCid('BV1xx'), isNull);
      expect(extractCid('local_1234567890123456'), isNull);
    });
  });

  group('数据模型修复验证', () {
    test('Playlist.favorites.id 为 system_favorites，不与用户歌单 id=1 冲突', () {
      expect(Playlist.favorites.id, 'system_favorites');
      expect(Playlist.favorites.id, isNot('1'));
      expect(Playlist.favorites.isFavorites, isTrue);
    });

    test('HistoryGroup.groupByTime 跨月/跨年计算"昨天"、防御未来时间并按真实日期倒序排序', () {
      PlayHistory makeItem(String id, DateTime playedAt) => PlayHistory(
        id: id,
        userId: '',
        audio: Audio(id: id, title: id),
        playedAt: playedAt,
      );

      // 3 月 1 日测试跨月"昨天"（2 月 28 日）+ 未来时间防御
      final marchFirst = DateTime(2026, 3, 1, 10, 0);
      final marchGroups = HistoryGroup.groupByTime([
        makeItem('recent', DateTime(2026, 3, 1, 9, 30)),
        makeItem('today', DateTime(2026, 3, 1, 1, 0)),
        makeItem('yesterday', DateTime(2026, 2, 28, 22, 0)),
        makeItem('future', DateTime(2026, 3, 5, 12, 0)),
      ], now: marchFirst);

      expect(
        marchGroups.map((g) => g.label).toList(),
        ['刚刚', '今天', '昨天', '2026年3月5日'],
      );
      expect(marchGroups[2].items.single.id, 'yesterday');

      // 10 月 2 日应排在 9 月 20 日之前（按真实日期而非字符串字典序）
      final octRef = DateTime(2026, 10, 20, 12, 0);
      final dateGroups = HistoryGroup.groupByTime([
        makeItem('sep', DateTime(2026, 9, 20, 10, 0)),
        makeItem('oct', DateTime(2026, 10, 2, 10, 0)),
      ], now: octRef);
      expect(
        dateGroups.map((g) => g.label).toList(),
        ['2026年10月2日', '2026年9月20日'],
      );
    });

    test('CachedTrack.availability、playableSource、toLocalAudio 与相等性', () {
      const localTrack = CachedTrack(
        id: 1,
        sourceId: 'local_abcd1234abcd1234',
        sourceType: TrackSource.local,
        title: '本地歌',
        localPath: '/music/song.mp3',
        isDownloaded: true,
        isFavorite: true,
      );
      expect(localTrack.availability, TrackAvailability.localOnly);
      expect(localTrack.toLocalAudio().isFavorite, isTrue);

      const recoverableTrack = CachedTrack(
        id: 2,
        sourceId: 'BV1rec',
        sourceType: TrackSource.bilibili,
        title: '丢失本地文件',
        coverUrl: 'https://i0.hdslb.com/cover.jpg',
        isDownloaded: true,
        localPath: null,
        onlineStatus: OnlineStatus.available,
      );
      expect(recoverableTrack.fileStatus, FileStatus.localMissing);
      expect(recoverableTrack.availability, TrackAvailability.recoverable);
      expect(recoverableTrack.playableSource, isNull);

      final favorited = recoverableTrack.copyWith(isFavorite: true);
      expect(favorited == recoverableTrack, isFalse);
    });

    test('OnlinePlayable 与 LocalPlayable 序列化、URL、cid 与相等性', () {
      const audio = Audio(
        id: 'BV1multi',
        cid: 9988,
        title: 'P1',
        duration: 180,
      );
      final playable = OnlinePlayable.fromAudio(
        audio,
        'https://proxy.example.com/audio',
      );
      expect(playable.id, 'BV1multi_p9988');
      expect(playable.bvid, 'BV1multi');
      expect(playable.cid, 9988);

      final restored = OnlinePlayable.fromMap(playable.toMap());
      expect(restored.id, 'BV1multi_p9988');
      expect(restored.cid, 9988);
      expect(restored.proxyUrl, 'https://proxy.example.com/audio');
      expect(restored, equals(playable));

      final localAudio = LocalAudio(
        id: 1,
        filePath: '/music/test.flac',
        title: 'FLAC',
        artist: 'Artist',
        duration: 200,
        albumArt: Uint8List.fromList([1, 2, 3, 4]),
        url: 'https://www.bilibili.com/video/BV1multi',
        isFavorite: true,
      );
      expect(localAudio.toMap().containsKey('albumArt'), isFalse);

      final localPlayable = LocalPlayable(localAudio);
      expect(localPlayable.url, '/music/test.flac');
      expect(localPlayable, equals(LocalPlayable(localAudio)));
    });

    test('PlayMode、Audio、DownloadTask、QueueSource 与 Recommendation 修复', () {
      expect(PlayMode.sequence.icon, isNot(PlayMode.shuffle.icon));

      final dtoAudio = Audio.fromDto({
        'bvid': 'BV1empty',
        'title': '封面回退',
        'cover': '',
        'pic': 'https://i0.hdslb.com/fallback.jpg',
        'local_path': '/music/a.m4a',
      });
      expect(dtoAudio.coverUrl, 'https://i0.hdslb.com/fallback.jpg');
      final item = dtoAudio.toPlaylistItem(playlistId: '7', position: 2);
      expect(item.playlistId, '7');
      expect(item.localPath, '/music/a.m4a');

      const longPage = AudioPage(cid: 1, title: '长音频', duration: 3661);
      expect(longPage.formattedDuration, '01:01:01');

      final completedAt = DateTime(2026, 6, 1, 12, 0);
      final task = DownloadTask(
        id: 1,
        url: 'https://example.com/a',
        savePath: '/tmp/a.m4a',
        errorMessage: 'net err',
        completedAt: completedAt,
      );
      final cleared = task.copyWith(errorMessage: null, completedAt: null);
      expect(cleared.errorMessage, isNull);
      expect(cleared.completedAt, isNull);
      expect(cleared == task, isFalse);

      final s1 = QueueSource.userPlaylist('1', '歌单A');
      final s2 = QueueSource.userPlaylist('1', '歌单B');
      expect(s1 == s2, isFalse);

      const emptyResp = RecommendationResponse(total: 10, pageSize: 0);
      expect(emptyResp.totalPages, 0);
      expect(emptyResp.hasMore, isFalse);

      final rec = Recommendation.fromAudio(dtoAudio);
      expect(rec.id, 'BV1empty');
      expect(rec.title, '封面回退');
    });
  });

  group('数据库 DAO 与 Repository 集成测试', () {
    late Directory temp;
    late AppDatabase appDb;
    late TrackDao trackDao;
    late PlayHistoryDao historyDao;
    late PlaylistDao playlistDao;
    late DownloadTaskDao downloadTaskDao;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('listenvision-data-');
      appDb = AppDatabase.forTesting(
        path: '${temp.path}/app.db',
        factory: databaseFactoryFfi,
      );
      trackDao = TrackDao(appDb);
      historyDao = PlayHistoryDao(appDb);
      playlistDao = PlaylistDao(appDb);
      downloadTaskDao = DownloadTaskDao(appDb);
    });

    tearDown(() async {
      await appDb.close();
      await temp.delete(recursive: true);
    });

    test('TrackDao.saveFromAudio 保留收藏、下载、播放次数、在线状态与封面 BLOB', () async {
      final coverBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);
      final trackId = await trackDao.insertOrUpdate(
        CachedTrack(
          id: 0,
          sourceId: 'BV1keep',
          bvid: 'BV1keep',
          sourceType: TrackSource.bilibili,
          title: '原标题',
          coverBlob: coverBytes,
          localPath: '/music/keep.m4a',
          isDownloaded: true,
          isFavorite: true,
          localPlayCount: 5,
          onlineStatus: OnlineStatus.available,
        ),
      );

      final inputMap = <String, dynamic>{
        'source_id': 'BV1keep',
        'source_type': 'bilibili',
        'title': 'BV1keep',
      };
      await appDb.insertOrUpdateTrack(inputMap);
      // 确认调用方 Map 未被修改
      expect(inputMap.containsKey('updated_at'), isFalse);

      final merged = await trackDao.saveFromAudio(
        const Audio(
          id: 'BV1keep',
          title: '更完整的标题',
          artist: '新歌手',
          duration: 215,
          coverUrl: 'https://i0.hdslb.com/new.jpg',
        ),
      );

      expect(merged.id, trackId);
      expect(merged.title, '更完整的标题');
      expect(merged.artist, '新歌手');
      expect(merged.duration, 215);
      expect(merged.isFavorite, isTrue);
      expect(merged.isDownloaded, isTrue);
      expect(merged.localPath, '/music/keep.m4a');
      expect(merged.localPlayCount, 5);
      expect(merged.onlineStatus, OnlineStatus.available);
      expect(merged.coverBlob, coverBytes);

      // 原子递增播放次数，且 updateLastPlayed 不会把次数重置为 1
      await trackDao.incrementPlayCount(trackId);
      await trackDao.updateLastPlayed(trackId);
      final afterPlay = await trackDao.getById(trackId);
      expect(afterPlay!.localPlayCount, 6);
      expect(afterPlay.lastPlayedAt, isNotNull);

      expect(await trackDao.exists('BV1keep'), isTrue);
      expect(await trackDao.isDownloaded('BV1keep'), isTrue);
      expect(await trackDao.getDownloadedCount(), 1);
      expect(await trackDao.getFavoriteCount(), 1);
    });

    test('PlayHistoryDao upsert、_enforceLimit 与 PlayHistoryRepository origin_id 分离', () async {
      final repo = PlayHistoryRepository(db: appDb, dao: historyDao);
      addTearDown(repo.dispose);

      await repo.recordPlay(
        bvid: 'BV1histA',
        title: '历史曲目A',
        artist: '歌手A',
        duration: 180,
        sourceType: 'playlist',
        sourceId: 'playlist_42',
      );

      final items = await repo.getPlayHistory();
      expect(items.length, 1);
      expect(items.single.audio.id, 'BV1histA');
      expect(items.single.source, const PlaySource.playlist('playlist_42'));

      // 测试 _enforceLimit 使用 rawDelete 真正清理超限旧记录
      final mapInput = <String, dynamic>{
        'source_id': 'BV1histB',
        'title': 'B',
        'played_at': '2026-01-02T00:00:00Z',
      };
      await historyDao.upsert(mapInput, maxRows: 2);
      expect(mapInput.containsKey('id'), isFalse);

      await historyDao.upsert(
        {
          'source_id': 'BV1histC',
          'title': 'C',
          'played_at': '2026-01-03T00:00:00Z',
        },
        maxRows: 2,
      );

      final stats = await historyDao.getStats();
      expect(stats['totalPlays'], 2);

      // 空数组防御不崩溃
      await historyDao.deleteByIds([]);
    });

    test('PlaylistRepository 校验非法 ID、顺序追加 position 并为本地曲目写入 local source_type', () async {
      final repo = PlaylistRepository(db: appDb, playlistDao: playlistDao);

      // 传入 system_favorites / 非数字 ID 不应误操作 id=0 或用户歌单
      expect(await repo.getPlaylistItems(Playlist.favorites.id), isEmpty);
      expect(
        await repo.addPlaylistItem(
          playlistId: Playlist.favorites.id,
          bvid: 'BV1x',
        ),
        isFalse,
      );
      expect(await repo.deletePlaylist('not_a_number'), isFalse);

      final pl = await repo.createPlaylist(name: '我的歌单');
      expect(pl, isNotNull);
      expect(pl!.id, isNot(Playlist.favorites.id));

      await repo.addPlaylistItem(
        playlistId: pl.id,
        bvid: 'BV1song1',
        title: '歌曲1',
      );
      await repo.addPlaylistItem(
        playlistId: pl.id,
        bvid: 'local_0123456789abcdef',
        title: '本地歌',
      );

      final detail = await repo.getPlaylistDetail(pl.id);
      expect(detail.playlist.itemCount, 2);
      expect(detail.items.map((e) => e.position).toList(), [0, 1]);

      final localRow = await trackDao.getBySourceId('local_0123456789abcdef');
      expect(localRow!.sourceType, TrackSource.local);
    });

    test('DownloadTaskDao 多 P 查询、SQL 聚合、进度与状态机保护', () async {
      final t1 = await downloadTaskDao.create(
        url: 'https://example.com/1',
        savePath: '/tmp/p1.m4a',
        bvid: 'BV1dl',
        cid: 101,
        title: 'P1',
      );
      final t2 = await downloadTaskDao.create(
        url: 'https://example.com/2',
        savePath: '/tmp/p2.m4a',
        bvid: 'BV1dl',
        cid: 102,
        title: 'P2',
      );

      expect((await downloadTaskDao.getByBvid('BV1dl', cid: 101))!.id, t1);
      expect((await downloadTaskDao.getByBvid('BV1dl', cid: 102))!.id, t2);
      expect((await downloadTaskDao.getBySavePath('/tmp/p2.m4a'))!.id, t2);

      await downloadTaskDao.updateProgress(t1, 0, 1000);
      await downloadTaskDao.updateProgressPercent(t1, 45);
      final afterPct = await downloadTaskDao.getById(t1);
      expect(afterPct!.downloadedBytes, 450);
      expect(afterPct.lastProgressAt, isNotNull);

      expect(await downloadTaskDao.incrementRetry(t1), 1);
      expect(await downloadTaskDao.incrementRetry(t1), 2);

      // pending -> stalled 不合法，markAsStalled 应保护状态不被破坏
      await downloadTaskDao.markAsStalled(t1, reason: 'invalid');
      expect((await downloadTaskDao.getById(t1))!.status, DownloadStatus.pending);

      await downloadTaskDao.markAsDownloading(t1);
      await downloadTaskDao.markAsStalled(t1, reason: 'timeout');
      expect((await downloadTaskDao.getById(t1))!.status, DownloadStatus.stalled);

      final counts = await downloadTaskDao.getStatusCounts();
      expect(counts[DownloadStatus.stalled], 1);
      expect(counts[DownloadStatus.pending], 1);

      await downloadTaskDao.deleteByBvid('BV1dl', cid: 101);
      expect(await downloadTaskDao.getByBvid('BV1dl', cid: 101), isNull);
      expect(await downloadTaskDao.getByBvid('BV1dl', cid: 102), isNotNull);
    });

    test('TrackRepository.getTrackByBvid 映射 /view 嵌套字段、getRecentlyPlayed 与 _getSavePath', () async {
      final api = _FakeVideoInfoApi()
        ..videoInfo = {
          'bvid': 'BV1view',
          'cid': 55555,
          'title': '   测试\\非法:字符/标题   ',
          'pic': '//i0.hdslb.com/bfs/archive/test.jpg',
          'duration': 240,
          'owner': {'name': '测试UP主', 'mid': 123456},
          'stat': {'view': 98765},
        };
      final repo = TrackRepository(
        db: appDb,
        trackDao: trackDao,
        downloadTaskDao: downloadTaskDao,
        bilibiliApi: api,
      );
      addTearDown(repo.dispose);

      final track = await repo.getTrackByBvid('BV1view');
      expect(track.sourceId, 'BV1view');
      expect(track.artist, '测试UP主');
      expect(track.uploader, '测试UP主');
      expect(track.uploaderMid, '123456');
      expect(track.playCount, 98765);

      // 带前后空格与反斜杠的标题不会触发 RangeError
      final savePath = await repo.downloadAudio('BV1view');
      expect(savePath, endsWith('.mp3'));
      expect(savePath.contains(r'\'), isFalse);

      // getRecentlyPlayed 按 source_id 关联而非空 track_id
      await historyDao.upsert({
        'source_id': 'BV1view',
        'title': track.title,
        'played_at': DateTime.now().toIso8601String(),
      });
      final recent = await repo.getRecentlyPlayed();
      expect(recent.length, 1);
      expect(recent.single.sourceId, 'BV1view');
    });

    test('LocalMusicDatabase 隔离测试、close 不误建库及 v1 -> v2 album_title 迁移', () async {
      final unopenedPath = '${temp.path}/unopened_local.db';
      final unopenedDb = LocalMusicDatabase.forTesting(
        path: unopenedPath,
        factory: databaseFactoryFfi,
      );
      await unopenedDb.close();
      expect(File(unopenedPath).existsSync(), isFalse);

      // 构造 v1 库并升级到 v2
      final localPath = '${temp.path}/local_v1.db';
      final v1 = await databaseFactoryFfi.openDatabase(
        localPath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE local_music (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                file_path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                duration INTEGER,
                album_art BLOB,
                url TEXT,
                is_favorite INTEGER DEFAULT 0,
                added_at TEXT NOT NULL
              )
            ''');
          },
        ),
      );
      await v1.close();

      final localDb = LocalMusicDatabase.forTesting(
        path: localPath,
        factory: databaseFactoryFfi,
      );
      addTearDown(localDb.close);

      await localDb.insertItem(
        const LocalAudio(
          filePath: '/music/album_song.mp3',
          title: '专辑曲',
          artist: '歌手',
          albumTitle: '精选集',
          duration: 195,
        ),
      );
      final items = await localDb.getAllItems();
      expect(items.length, 1);
      expect(items.single.albumTitle, '精选集');
    });
  });
}
