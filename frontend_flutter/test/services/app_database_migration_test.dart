import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/data/database/app_database.dart';
import 'package:listenvision/data/database/track_dao.dart';
import 'package:listenvision/data/repositories/track_repository.dart';
import 'package:listenvision/models/cached_track.dart';
import 'package:listenvision/services/bilibili_api_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// v13 tracks 结构独立于生产建表代码，避免迁移测试复用被测实现。
const tracksV13 = '''CREATE TABLE tracks (
 id INTEGER PRIMARY KEY AUTOINCREMENT, source_id TEXT NOT NULL UNIQUE,
 source_type TEXT NOT NULL, title TEXT NOT NULL, artist TEXT, album TEXT,
 duration INTEGER, cover_url TEXT, cover_blob BLOB, bvid TEXT, uploader TEXT,
 uploader_mid TEXT, play_count INTEGER, local_path TEXT,
 is_downloaded INTEGER DEFAULT 0, download_status TEXT DEFAULT '',
 download_progress INTEGER DEFAULT 0, is_favorite INTEGER DEFAULT 0,
 local_play_count INTEGER DEFAULT 0, last_played_at TEXT, position INTEGER,
 playlist_id TEXT, added_at TEXT, updated_at TEXT, created_at TEXT
)''';

class StatusApi extends BilibiliApiService {
  Map<String, bool?> result = {};
  List<String> checked = [];
  @override
  Future<Map<String, bool?>> batchCheckVideosExist(
    List<String> bvids, {
    int concurrency = 5,
  }) async {
    checked = bvids;
    return result;
  }
}

Future<void> seedV13(String path, {bool partial = false}) async {
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 13,
      onCreate: (db, _) async {
        await db.execute(tracksV13);
        if (partial) {
          await db.execute(
            "ALTER TABLE tracks ADD COLUMN online_status TEXT DEFAULT 'unchecked'",
          );
        }
        await db.execute(
          'CREATE TABLE playlists (id INTEGER PRIMARY KEY, name TEXT)',
        );
        await db.execute(
          'CREATE TABLE playlist_items (playlist_id INTEGER, track_id INTEGER, position INTEGER)',
        );
        await db.execute(
          'CREATE TABLE play_history (track_id INTEGER, position INTEGER)',
        );
        await db.execute(
          'CREATE TABLE download_tasks (track_id INTEGER, status TEXT)',
        );
        await db.insert('tracks', {
          'id': 7,
          'source_id': 'BVtest_p12',
          'bvid': 'BVtest',
          'source_type': 'bilibili',
          'title': '保留曲目',
          'is_favorite': 1,
          'local_path': '/music/test.m4a',
          'is_downloaded': 1,
        });
        await db.insert('playlists', {'id': 2, 'name': '保留歌单'});
        await db.insert('playlist_items', {
          'playlist_id': 2,
          'track_id': 7,
          'position': 3,
        });
        await db.insert('play_history', {'track_id': 7, 'position': 60});
        await db.insert('download_tasks', {'track_id': 7, 'status': 'paused'});
      },
    ),
  );
  await db.close();
}

void main() {
  sqfliteFfiInit();
  late Directory temp;
  late AppDatabase appDb;
  late String path;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('listenvision-migration-');
    path = '${temp.path}/test.db';
    appDb = AppDatabase.forTesting(path: path, factory: databaseFactoryFfi);
  });
  tearDown(() async {
    await appDb.close();
    // 只清理本测试创建、位于系统临时目录下的隔离目录。
    expect(
      temp.absolute.path.startsWith(Directory.systemTemp.absolute.path),
      isTrue,
    );
    await temp.delete(recursive: true);
  });

  test('新建 v15 库可保存在线状态并更新分 P 曲目', () async {
    final dao = TrackDao(appDb);
    await dao.insertOrUpdate(
      CachedTrack(
        id: 0,
        sourceId: 'BVtest_p12',
        bvid: 'BVtest',
        sourceType: TrackSource.bilibili,
        title: '测试曲目',
      ),
    );
    await dao.updateOnlineStatus('BVtest_p12', OnlineStatus.available);
    final track = await dao.getBySourceId('BVtest_p12');
    expect(track!.onlineStatus, OnlineStatus.available);
    expect(track.lastOnlineCheckAt, isNotNull);
    final db = await appDb.database;
    expect(await db.getVersion(), 15);
    final phCols = (await db.rawQuery(
      'PRAGMA table_info(play_history)',
    )).map((c) => c['name']).toSet();
    expect(phCols.contains('origin_id'), isTrue);
  });

  test('v13 升级保留收藏、文件路径、歌单顺序、历史（并回填 source_id）和下载记录', () async {
    await seedV13(path);
    final db = await appDb.database;
    final track = (await db.query('tracks')).single;
    expect(track['title'], '保留曲目');
    expect(track['is_favorite'], 1);
    expect(track['local_path'], '/music/test.m4a');
    expect(track['online_status'], 'unchecked');
    expect(track['last_online_check_at'], isNull);
    expect((await db.query('playlist_items')).single, {
      'playlist_id': 2,
      'track_id': 7,
      'position': 3,
    });
    expect((await db.query('playlists')).single['name'], '保留歌单');
    final historyRow = (await db.query('play_history')).single;
    expect(historyRow['position'], 60);
    expect(historyRow['source_id'], 'BVtest_p12');
    expect(historyRow.containsKey('origin_id'), isTrue);
    expect((await db.query('download_tasks')).single['status'], 'paused');
    expect(await db.getVersion(), 15);
    final trackIndexes = await db.rawQuery('PRAGMA index_list(tracks)');
    expect(
      trackIndexes.any((index) => index['name'] == 'idx_tracks_online_status'),
      isTrue,
    );
    expect(
      trackIndexes.any((index) => index['name'] == 'idx_tracks_updated_at'),
      isTrue,
    );
    final downloadIndexes = await db.rawQuery(
      'PRAGMA index_list(download_tasks)',
    );
    expect(
      downloadIndexes.any(
        (index) => index['name'] == 'idx_download_tasks_track_id',
      ),
      isTrue,
    );
  });

  test('已存在部分新字段时迁移可继续且不覆盖已有状态', () async {
    await seedV13(path, partial: true);
    final old = await databaseFactoryFfi.openDatabase(path);
    await old.update('tracks', {'online_status': 'unavailable'});
    await old.close();
    final db = await appDb.database;
    expect((await db.query('tracks')).single['online_status'], 'unavailable');
    expect(
      (await db.rawQuery(
        'PRAGMA table_info(tracks)',
      )).any((column) => column['name'] == 'last_online_check_at'),
      isTrue,
    );
    expect(await db.getVersion(), 15);
  });

  test('并发初始化共用同一个 Future，关闭后可重新打开', () async {
    final first = appDb.database;
    final second = appDb.database;
    expect(identical(first, second), isTrue);
    expect(identical(await first, await second), isTrue);
    await appDb.close();
    expect(await (await appDb.database).getVersion(), 15);
  });

  test('迁移失败不会提交版本，修复结构后同一实例允许重试', () async {
    final bad = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 13,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE tracks (id INTEGER, online_status TEXT)',
          );
          // 与索引同名的表使索引创建失败，用于验证 ALTER TABLE 的事务回滚。
          await db.execute(
            'CREATE TABLE idx_tracks_online_status (id INTEGER)',
          );
        },
      ),
    );
    await bad.close();
    await expectLater(appDb.database, throwsA(isA<DatabaseException>()));
    final repaired = await databaseFactoryFfi.openDatabase(path);
    expect(await repaired.getVersion(), 13);
    expect(
      (await repaired.rawQuery(
        'PRAGMA table_info(tracks)',
      )).any((column) => column['name'] == 'last_online_check_at'),
      isFalse,
    );
    await repaired.execute('DROP TABLE idx_tracks_online_status');
    await repaired.close();
    expect(await (await appDb.database).getVersion(), 15);
  });

  test('新建与 v13 升级后的 tracks 字段、默认值和约束一致', () async {
    await seedV13(path);
    final upgraded = await appDb.database;
    final fresh = AppDatabase.forTesting(
      path: '${temp.path}/fresh.db',
      factory: databaseFactoryFfi,
    );
    try {
      Map<String, Map<String, Object?>> columns(
        List<Map<String, Object?>> rows,
      ) => {
        for (final row in rows) row['name'] as String: {...row}..remove('cid'),
      };
      expect(
        columns(await upgraded.rawQuery('PRAGMA table_info(tracks)')),
        columns(
          await (await fresh.database).rawQuery('PRAGMA table_info(tracks)'),
        ),
      );
    } finally {
      await fresh.close();
    }
  });

  test('在线状态批量检查使用原始 BVID，按 source_id 更新分 P，并缓存明确检测结果', () async {
    final dao = TrackDao(appDb);
    for (final part in [12, 13]) {
      await dao.insertOrUpdate(
        CachedTrack(
          id: 0,
          sourceId: 'BVtest_p$part',
          bvid: 'BVtest',
          sourceType: TrackSource.bilibili,
          title: 'part $part',
          onlineStatus: OnlineStatus.unavailable,
        ),
      );
    }
    final api = StatusApi()..result = {'BVtest': null};
    final repository = TrackRepository(trackDao: dao, bilibiliApi: api);
    try {
      expect(
        await repository.batchCheckOnlineStatus(['BVtest_p12', 'BVtest_p13']),
        0,
      );
      expect(
        (await dao.getBySourceId('BVtest_p12'))!.onlineStatus,
        OnlineStatus.unavailable,
      );
      expect(
        (await dao.getBySourceId('BVtest_p12'))!.lastOnlineCheckAt,
        isNull,
      );
      api.result = {'BVtest': true};
      expect(
        await repository.batchCheckOnlineStatus(['BVtest_p12', 'BVtest_p13']),
        2,
      );
      expect(api.checked, ['BVtest']);
      expect(
        (await dao.getBySourceId('BVtest_p13'))!.onlineStatus,
        OnlineStatus.available,
      );
      api.checked = [];
      expect(
        await repository.batchCheckOnlineStatus(['BVtest_p12', 'BVtest_p13']),
        0,
      );
      expect(api.checked, isEmpty);
    } finally {
      repository.dispose();
    }
  });

  group('全链路历史版本迁移 -> v15 与外键级联', () {
    test('v1 -> v15 迁移成功，关联孤儿下载、迁移歌单并回填播放历史', () async {
      final v1 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE tracks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_id TEXT NOT NULL UNIQUE,
                source_type TEXT NOT NULL,
                title TEXT NOT NULL,
                artist TEXT,
                bvid TEXT,
                is_downloaded INTEGER DEFAULT 0,
                download_status TEXT DEFAULT '',
                download_progress INTEGER DEFAULT 0,
                is_favorite INTEGER DEFAULT 0,
                local_play_count INTEGER DEFAULT 0,
                position INTEGER,
                playlist_id TEXT,
                added_at TEXT,
                updated_at TEXT,
                created_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE download_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                url TEXT NOT NULL,
                save_path TEXT NOT NULL,
                bvid TEXT,
                title TEXT,
                artist TEXT,
                cover_url TEXT,
                status TEXT DEFAULT 'pending',
                downloaded_bytes INTEGER DEFAULT 0,
                total_bytes INTEGER DEFAULT 0,
                created_at TEXT,
                updated_at TEXT,
                FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
              )
            ''');
            await db.execute('''
              CREATE TABLE play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                title TEXT NOT NULL,
                played_at TEXT NOT NULL,
                position INTEGER DEFAULT 0,
                FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE SET NULL
              )
            ''');
            await db.insert('tracks', {
              'id': 1,
              'source_id': 'BVv1track',
              'source_type': 'bilibili',
              'title': 'V1 曲目',
              'bvid': 'BVv1track',
              'is_favorite': 1,
              'playlist_id': 'legacy_pl',
              'position': 0,
              'created_at': '2025-01-01T00:00:00Z',
              'updated_at': '2025-01-01T00:00:00Z',
            });
            await db.insert('download_tasks', {
              'track_id': null,
              'url': 'https://example.com/a.m4a',
              'save_path': '/tmp/a.m4a',
              'bvid': 'BVv1orphan',
              'title': '孤儿下载',
              'status': 'paused',
            });
            await db.insert('play_history', {
              'track_id': 1,
              'title': 'V1 曲目',
              'played_at': '2025-01-02T00:00:00Z',
              'position': 42,
            });
            await db.insert('play_history', {
              'track_id': null,
              'title': '不可恢复历史',
              'played_at': '2025-01-01T00:00:00Z',
              'position': 0,
            });
          },
        ),
      );
      await v1.close();

      final db = await appDb.database;
      expect(await db.getVersion(), 15);

      // 孤儿下载已关联 track 且在跨表重建中未被级联误删
      final tasks = await db.query('download_tasks');
      expect(tasks.length, 1);
      expect(tasks.single['track_id'], isNotNull);
      expect(tasks.single['bvid'], 'BVv1orphan');

      // 旧 playlist_id 已迁移到 playlists & playlist_items
      final playlists = await db.query('playlists');
      expect(playlists.length, 1);
      final items = await db.query('playlist_items');
      expect(items.length, 1);
      expect(items.single['track_id'], 1);

      // 历史记录已回填 source_id，无法恢复的空行已清理
      final history = await db.query('play_history');
      expect(history.length, 1);
      expect(history.single['source_id'], 'BVv1track');
      expect(history.single.containsKey('origin_id'), isTrue);
    });

    test('v5 -> v15 迁移成功（tracks 缺少 synced_at 且尚无 playlists 表）', () async {
      final v5 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 5,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE tracks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_id TEXT NOT NULL UNIQUE,
                source_type TEXT NOT NULL,
                title TEXT NOT NULL,
                is_favorite INTEGER DEFAULT 0,
                position INTEGER,
                playlist_id TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE download_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                url TEXT NOT NULL,
                save_path TEXT NOT NULL,
                status TEXT DEFAULT 'pending'
              )
            ''');
            await db.execute('''
              CREATE TABLE play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                title TEXT NOT NULL,
                played_at TEXT NOT NULL
              )
            ''');
            await db.insert('tracks', {
              'id': 1,
              'source_id': 'BVv5track',
              'source_type': 'bilibili',
              'title': 'V5 曲目',
              'is_favorite': 1,
              'playlist_id': 'pl_v5',
              'position': 0,
            });
          },
        ),
      );
      await v5.close();

      final db = await appDb.database;
      expect(await db.getVersion(), 15);
      expect((await db.query('tracks')).single['source_id'], 'BVv5track');
      expect((await db.query('playlists')).length, 1);
      expect((await db.query('playlist_items')).length, 1);
    });

    test('v6 -> v15 迁移成功（tracks 无 download_status/playlist_id，且保留 playlist_items）', () async {
      final v6 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 6,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE tracks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_id TEXT NOT NULL UNIQUE,
                source_type TEXT NOT NULL,
                title TEXT NOT NULL,
                is_downloaded INTEGER DEFAULT 0,
                is_favorite INTEGER DEFAULT 0,
                local_play_count INTEGER DEFAULT 0,
                synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE playlists (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                server_id TEXT,
                name TEXT NOT NULL,
                type TEXT DEFAULT 'user',
                system_type TEXT,
                item_count INTEGER DEFAULT 0,
                created_at TEXT NOT NULL,
                synced_at TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE playlist_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                playlist_id INTEGER NOT NULL,
                track_id INTEGER NOT NULL,
                position INTEGER NOT NULL DEFAULT 0,
                added_at TEXT NOT NULL,
                FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
                FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
              )
            ''');
            await db.execute('''
              CREATE TABLE download_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                url TEXT NOT NULL,
                save_path TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                title TEXT NOT NULL,
                played_at TEXT NOT NULL
              )
            ''');
            await db.insert('tracks', {
              'id': 10,
              'source_id': 'BVv6track',
              'source_type': 'bilibili',
              'title': 'V6 曲目',
              'is_favorite': 1,
            });
            await db.insert('playlists', {
              'id': 3,
              'server_id': 'srv_3',
              'name': 'V6 歌单',
              'item_count': 1,
              'created_at': '2025-06-01T00:00:00Z',
            });
            await db.insert('playlist_items', {
              'playlist_id': 3,
              'track_id': 10,
              'position': 0,
              'added_at': '2025-06-01T00:00:00Z',
            });
          },
        ),
      );
      await v6.close();

      final db = await appDb.database;
      expect(await db.getVersion(), 15);
      expect((await db.query('tracks')).single['source_id'], 'BVv6track');
      expect((await db.query('playlists')).single['name'], 'V6 歌单');
      expect((await db.query('playlist_items')).single['track_id'], 10);
      final plCols = (await db.rawQuery(
        'PRAGMA table_info(playlists)',
      )).map((c) => c['name']).toSet();
      expect(plCols.contains('server_id'), isFalse);
    });

    test('v9 -> v15 迁移补齐缺失的 playlists/playlist_items 并清理 now_playing', () async {
      final v9 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 9,
          onCreate: (db, _) async {
            await db.execute(tracksV13);
            await db.execute('''
              CREATE TABLE download_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                url TEXT NOT NULL,
                save_path TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                title TEXT NOT NULL,
                played_at TEXT NOT NULL
              )
            ''');
          },
        ),
      );
      await v9.close();

      final db = await appDb.database;
      expect(await db.getVersion(), 15);
      final tables = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      )).map((r) => r['name']).toSet();
      expect(tables.contains('playlists'), isTrue);
      expect(tables.contains('playlist_items'), isTrue);
    });

    test('v14 -> v15 添加 origin_id、回填/清理 play_history.source_id 并创建索引', () async {
      final v14 = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 14,
          onCreate: (db, _) async {
            await db.execute(tracksV13);
            await db.execute(
              "ALTER TABLE tracks ADD COLUMN online_status TEXT DEFAULT 'unchecked'",
            );
            await db.execute(
              'ALTER TABLE tracks ADD COLUMN last_online_check_at TEXT',
            );
            await db.execute('''
              CREATE TABLE download_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                url TEXT NOT NULL,
                save_path TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE play_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id INTEGER,
                source_id TEXT,
                title TEXT NOT NULL,
                played_at TEXT NOT NULL,
                source_type TEXT
              )
            ''');
            await db.insert('tracks', {
              'id': 5,
              'source_id': 'BVv14track',
              'source_type': 'bilibili',
              'title': 'V14 曲目',
            });
            await db.insert('play_history', {
              'track_id': 5,
              'source_id': null,
              'title': '可回填历史',
              'played_at': '2026-01-02T00:00:00Z',
            });
            await db.insert('play_history', {
              'track_id': 999,
              'source_id': null,
              'title': '无关联曲目历史',
              'played_at': '2026-01-01T00:00:00Z',
            });
          },
        ),
      );
      await v14.close();

      final db = await appDb.database;
      expect(await db.getVersion(), 15);
      final history = await db.query('play_history');
      expect(history.length, 1);
      expect(history.single['source_id'], 'BVv14track');
      expect(history.single.containsKey('origin_id'), isTrue);

      final phIndexes = await db.rawQuery('PRAGMA index_list(play_history)');
      expect(
        phIndexes.any((i) => i['name'] == 'idx_play_history_source_played'),
        isTrue,
      );
      final dtIndexes = await db.rawQuery('PRAGMA index_list(download_tasks)');
      expect(
        dtIndexes.any((i) => i['name'] == 'idx_download_tasks_track_id'),
        isTrue,
      );
      final tIndexes = await db.rawQuery('PRAGMA index_list(tracks)');
      expect(
        tIndexes.any((i) => i['name'] == 'idx_tracks_updated_at'),
        isTrue,
      );
    });

    test('外键约束与级联删除生效（PRAGMA foreign_keys = ON）', () async {
      final db = await appDb.database;
      final fkState = await db.rawQuery('PRAGMA foreign_keys');
      expect(fkState.single.values.single, 1);

      final trackId = await db.insert('tracks', {
        'source_id': 'BVfktest',
        'source_type': 'bilibili',
        'title': '外键测试',
      });
      final playlistId = await db.insert('playlists', {
        'name': '测试歌单',
        'created_at': DateTime.now().toIso8601String(),
      });
      await db.insert('playlist_items', {
        'playlist_id': playlistId,
        'track_id': trackId,
        'position': 0,
        'added_at': DateTime.now().toIso8601String(),
      });
      await db.insert('download_tasks', {
        'track_id': trackId,
        'url': 'https://example.com/fk.m4a',
        'save_path': '/tmp/fk.m4a',
      });
      await db.insert('play_history', {
        'track_id': trackId,
        'source_id': 'BVfktest',
        'title': '外键测试',
        'played_at': DateTime.now().toIso8601String(),
      });

      // 非法外键写入必须被拒绝
      await expectLater(
        db.insert('playlist_items', {
          'playlist_id': 999999,
          'track_id': trackId,
          'position': 0,
          'added_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );

      // 删除 track 应级联删除 playlist_items 与 download_tasks，并将 play_history.track_id 置为 NULL
      await db.delete('tracks', where: 'id = ?', whereArgs: [trackId]);
      expect(await db.query('playlist_items'), isEmpty);
      expect(await db.query('download_tasks'), isEmpty);
      final history = await db.query('play_history');
      expect(history.length, 1);
      expect(history.single['track_id'], isNull);
    });
  });
}
