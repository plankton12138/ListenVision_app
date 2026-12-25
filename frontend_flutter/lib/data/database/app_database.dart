import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/utils/app_logger.dart';
import '../../models/download_task.dart';

/// 应用数据库 - 统一的本地数据存储
///
/// 这是本地优先架构的核心，统一管理：
/// - tracks: 音轨数据（在线和本地音频的统一实体）
/// - download_tasks: 下载任务
/// - play_history: 播放历史
class AppDatabase {
  static final AppDatabase instance = AppDatabase._init();
  static const schemaVersion = 15;
  Database? _database;
  Future<Database>? _opening;
  final String? _path;
  final DatabaseFactory? _factory;

  AppDatabase._init() : _path = null, _factory = null;

  /// 使用独立路径与工厂，供隔离测试使用，不接触用户数据库。
  AppDatabase.forTesting({
    required String path,
    required DatabaseFactory factory,
  }) : _path = path,
       _factory = factory;

  Future<Database> get database {
    if (_database != null) return Future.value(_database!);
    return _opening ??= _open();
  }

  Future<Database> _open() async {
    try {
      return _database = await _initDB('listen_vision.db');
    } finally {
      _opening = null;
    }
  }

  Future<Database> _initDB(String filePath) async {
    final factory = _factory ?? databaseFactory;
    final path = _path ?? join(await factory.getDatabasesPath(), filePath);

    AppLogger.info('AppDatabase', '数据库路径: $path');

    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onConfigure: (db) async {
          final currentVersion =
              Sqflite.firstIntValue(await db.rawQuery('PRAGMA user_version')) ??
              0;
          // 新建或已是最新版时在 onConfigure 立即启用外键；
          // 跨版本升级期间遵循 SQLite 表重建迁移规范暂关闭外键，避免旧版 DROP TABLE
          // 触发 ON DELETE CASCADE 误删子表数据，并在升级提交后的 onOpen 立即启用外键。
          if (currentVersion == 0 || currentVersion >= schemaVersion) {
            await db.execute('PRAGMA foreign_keys = ON');
          } else {
            await db.execute('PRAGMA foreign_keys = OFF');
          }
        },
        onCreate: _createDB,
        onUpgrade: _onUpgrade,
        onOpen: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );

    // 启用 WAL 模式（Write-Ahead Logging）
    // 允许读写并发，减少数据库锁定问题
    // 使用 rawQuery 而不是 execute 来执行 PRAGMA 语句
    await db.rawQuery('PRAGMA journal_mode=WAL');
    await db.rawQuery('PRAGMA synchronous=NORMAL');
    await db.rawQuery('PRAGMA cache_size=-8000'); // 8MB 缓存
    await db.rawQuery('PRAGMA temp_store=MEMORY');

    AppLogger.info('AppDatabase', 'WAL 模式与外键约束已启用');

    return db;
  }

  Future _createDB(Database db, int version) async {
    const idType = 'INTEGER PRIMARY KEY AUTOINCREMENT';
    const textType = 'TEXT NOT NULL';
    const textNullableType = 'TEXT';
    const intType = 'INTEGER';
    const blobType = 'BLOB';

    // 创建 tracks 表 - 统一音频实体
    await db.execute('''
      CREATE TABLE tracks (
        id $idType,
        source_id $textType UNIQUE,
        source_type $textType,
        title $textType,
        artist $textNullableType,
        album $textNullableType,
        duration $intType,
        cover_url $textNullableType,
        cover_blob $blobType,
        bvid $textNullableType,
        uploader $textNullableType,
        uploader_mid $textNullableType,
        play_count $intType,
        local_path $textNullableType,
        is_downloaded $intType DEFAULT 0,
        online_status TEXT DEFAULT 'unchecked',
        last_online_check_at $textNullableType,
        download_status $textNullableType DEFAULT '',
        download_progress $intType DEFAULT 0,
        is_favorite $intType DEFAULT 0,
        local_play_count $intType DEFAULT 0,
        last_played_at $textNullableType,
        position $intType,
        playlist_id $textNullableType,
        added_at $textNullableType,
        updated_at $textNullableType,
        created_at $textNullableType
      )
    ''');

    // 创建 download_tasks 表
    await db.execute('''
      CREATE TABLE download_tasks (
        id $idType,
        track_id $intType,
        url $textType,
        save_path $textType,
        original_url $textNullableType,
        bvid $textNullableType,
        cid $intType,
        title $textNullableType,
        album_title $textNullableType,
        artist $textNullableType,
        cover_url $textNullableType,
        status $textNullableType DEFAULT 'pending',
        downloaded_bytes $intType DEFAULT 0,
        total_bytes $intType DEFAULT 0,
        error_message $textNullableType,
        temp_file_path $textNullableType,
        etag $textNullableType,
        last_modified $textNullableType,
        request_id $textNullableType,
        last_heartbeat_at $textNullableType,
        last_progress_at $textNullableType,
        resume_token $textNullableType,
        retry_count $intType DEFAULT 0,
        last_error $textNullableType,
        user_paused $intType DEFAULT 0,
        created_at $textNullableType,
        updated_at $textNullableType,
        completed_at $textNullableType,
        FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
      )
    ''');

    // 创建 play_history 表
    await db.execute('''
      CREATE TABLE play_history (
        id $idType,
        track_id $intType,
        source_id $textType,
        origin_id $textNullableType,
        title $textType,
        artist $textNullableType,
        cover_url $textNullableType,
        played_at $textType,
        duration $intType,
        position $intType DEFAULT 0,
        source_type $textNullableType,
        is_completed $intType DEFAULT 0,
        FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE SET NULL
      )
    ''');

    // 创建 playlists 表
    await db.execute('''
      CREATE TABLE playlists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        description TEXT,
        cover_url TEXT,
        cover_blob BLOB,
        type TEXT DEFAULT 'user',
        system_type TEXT,
        is_public INTEGER DEFAULT 0,
        play_count INTEGER DEFAULT 0,
        item_count INTEGER DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT
      )
    ''');

    // 创建 playlist_items 表
    await db.execute('''
      CREATE TABLE playlist_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id INTEGER NOT NULL,
        track_id INTEGER NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        added_at TEXT NOT NULL,
        FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
        FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE,
        UNIQUE(playlist_id, track_id)
      )
    ''');

    // 创建索引
    await db.execute(
      'CREATE INDEX idx_tracks_source_id ON tracks(source_id)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_source_type ON tracks(source_type)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_is_downloaded ON tracks(is_downloaded)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_is_favorite ON tracks(is_favorite)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_online_status ON tracks(online_status)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_playlist ON tracks(playlist_id, position)',
    );
    await db.execute(
      'CREATE INDEX idx_tracks_updated_at ON tracks(updated_at)',
    );
    await db.execute(
      'CREATE INDEX idx_download_tasks_status ON download_tasks(status)',
    );
    await db.execute(
      'CREATE INDEX idx_download_tasks_bvid ON download_tasks(bvid)',
    );
    await db.execute(
      'CREATE INDEX idx_download_tasks_track_id ON download_tasks(track_id)',
    );
    await db.execute(
      'CREATE INDEX idx_play_history_played_at ON play_history(played_at)',
    );
    await db.execute(
      'CREATE INDEX idx_play_history_source_played ON play_history(source_id, played_at)',
    );
    await db.execute(
      'CREATE INDEX idx_playlists_type ON playlists(type)',
    );
    await db.execute(
      'CREATE INDEX idx_playlists_system_type ON playlists(system_type)',
    );
    await db.execute(
      'CREATE INDEX idx_playlist_items_playlist ON playlist_items(playlist_id, position)',
    );
    await db.execute(
      'CREATE INDEX idx_playlist_items_track ON playlist_items(track_id)',
    );

    AppLogger.info('AppDatabase', '数据库表创建完成');
  }

  Future<Set<String>> _getTableColumns(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.map((row) => row['name'] as String).toSet();
  }

  Future<bool> _tableExists(Database db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    return rows.isNotEmpty;
  }

  Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String columnName,
    String columnDef,
  ) async {
    final columns = await _getTableColumns(db, table);
    if (!columns.contains(columnName)) {
      await db.execute('ALTER TABLE $table ADD COLUMN $columnName $columnDef');
      AppLogger.info('AppDatabase', '表 $table 添加 $columnName 字段成功');
    }
  }

  String _selectColumnExpr(
    Set<String> existingColumns,
    String column, {
    String fallback = 'NULL',
    String? coalesceFallback,
  }) {
    if (!existingColumns.contains(column)) return fallback;
    if (coalesceFallback != null) {
      return 'COALESCE($column, $coalesceFallback)';
    }
    return column;
  }

  Future _onUpgrade(Database db, int oldVersion, int newVersion) async {
    AppLogger.info('AppDatabase', '数据库升级: $oldVersion -> $newVersion');

    // 版本 1 -> 2: 添加断点续传支持字段
    if (oldVersion < 2) {
      await _upgradeToV2(db);
    }

    // 版本 2 -> 3: 添加 request_id 字段用于断线重连
    if (oldVersion < 3) {
      await _upgradeToV3(db);
    }

    // 版本 3 -> 4: 添加下载可靠性字段
    if (oldVersion < 4) {
      await _upgradeToV4(db);
    }

    if (oldVersion < 5) {
      await _upgradeToV5(db);
    }

    // 版本 5 -> 6: 添加独立的 playlists 和 playlist_items 表
    if (oldVersion < 6) {
      await _upgradeToV6(db);
    }

    // 版本 6 -> 9: 删除服务端同步字段
    if (oldVersion < 9) {
      await _upgradeToV9(db);
    }

    // 版本 9 -> 10: 确保 playlists/playlist_items 表存在（修复 v9 新建DB缺少这两张表的问题）
    if (oldVersion < 10) {
      await _upgradeToV10(db);
    }

    // 版本 10 -> 11: 添加 cid 字段到 download_tasks 表（多P下载支持）
    if (oldVersion < 11) {
      await _upgradeToV11(db);
    }

    // 版本 11 -> 12: 添加 album_title 字段到 download_tasks 表
    if (oldVersion < 12) {
      await _upgradeToV12(db);
    }

    // 版本 12 -> 13: 播放历史来源追踪 + 清理 nowPlaying
    if (oldVersion < 13) {
      await _upgradeToV13(db);
    }

    // 版本 13 -> 14: 添加在线源状态追踪
    if (oldVersion < 14) {
      await _upgradeToV14(db);
    }

    // 版本 14 -> 15: 分离 play_history.origin_id、回填 source_id、补充缺失索引
    if (oldVersion < 15) {
      await _upgradeToV15(db);
    }
  }

  /// 升级到版本 2：添加断点续传支持字段
  Future<void> _upgradeToV2(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V2：添加断点续传字段');
    if (!await _tableExists(db, 'download_tasks')) return;

    await _addColumnIfMissing(db, 'download_tasks', 'temp_file_path', 'TEXT');
    await _addColumnIfMissing(db, 'download_tasks', 'etag', 'TEXT');
    await _addColumnIfMissing(db, 'download_tasks', 'last_modified', 'TEXT');
  }

  /// 升级到版本 3：添加 request_id 字段用于断线重连
  Future<void> _upgradeToV3(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V3：添加 request_id 字段');
    if (!await _tableExists(db, 'download_tasks')) return;

    await _addColumnIfMissing(db, 'download_tasks', 'request_id', 'TEXT');
  }

  /// 升级到版本 4：添加下载可靠性字段
  Future<void> _upgradeToV4(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V4：添加下载可靠性字段');
    if (!await _tableExists(db, 'download_tasks')) return;

    await _addColumnIfMissing(
      db,
      'download_tasks',
      'last_heartbeat_at',
      'TEXT',
    );
    await _addColumnIfMissing(db, 'download_tasks', 'last_progress_at', 'TEXT');
    await _addColumnIfMissing(db, 'download_tasks', 'resume_token', 'TEXT');
    await _addColumnIfMissing(
      db,
      'download_tasks',
      'retry_count',
      'INTEGER DEFAULT 0',
    );
    await _addColumnIfMissing(db, 'download_tasks', 'last_error', 'TEXT');
    await _addColumnIfMissing(
      db,
      'download_tasks',
      'user_paused',
      'INTEGER DEFAULT 0',
    );
  }

  Future<void> _upgradeToV5(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V5：消除下载状态冗余');

    if (await _tableExists(db, 'download_tasks') &&
        await _tableExists(db, 'tracks')) {
      final dtCols = await _getTableColumns(db, 'download_tasks');
      final trackCols = await _getTableColumns(db, 'tracks');
      if (dtCols.contains('track_id') &&
          dtCols.contains('bvid') &&
          trackCols.contains('source_id')) {
        final orphanTasks = await db.rawQuery(
          'SELECT * FROM download_tasks WHERE track_id IS NULL',
        );

        for (final task in orphanTasks) {
          final bvid = task['bvid'] as String?;
          if (bvid == null || bvid.isEmpty) continue;

          int trackId;
          final existing = await db.query(
            'tracks',
            where: 'source_id = ?',
            whereArgs: [bvid],
            limit: 1,
          );

          if (existing.isNotEmpty) {
            trackId = existing.first['id'] as int;
          } else {
            final now = DateTime.now().toIso8601String();
            final insertData = <String, dynamic>{
              'source_id': bvid,
              'source_type': 'bilibili',
              'title': task['title'] ?? bvid,
              if (trackCols.contains('artist')) 'artist': task['artist'],
              if (trackCols.contains('cover_url'))
                'cover_url': task['cover_url'],
              if (trackCols.contains('bvid')) 'bvid': bvid,
              if (trackCols.contains('created_at')) 'created_at': now,
              if (trackCols.contains('updated_at')) 'updated_at': now,
            };
            trackId = await db.insert('tracks', insertData);
          }

          await db.update(
            'download_tasks',
            {'track_id': trackId},
            where: 'id = ?',
            whereArgs: [task['id']],
          );
        }
      }
    }

    if (!await _tableExists(db, 'tracks')) return;
    final cols = await _getTableColumns(db, 'tracks');

    await db.execute('DROP TABLE IF EXISTS tracks_new');
    await db.execute('''
      CREATE TABLE tracks_new (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        source_id TEXT NOT NULL UNIQUE,
        source_type TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT,
        album TEXT,
        duration INTEGER,
        cover_url TEXT,
        cover_blob BLOB,
        bvid TEXT,
        uploader TEXT,
        uploader_mid TEXT,
        play_count INTEGER,
        local_path TEXT,
        is_downloaded INTEGER DEFAULT 0,
        is_favorite INTEGER DEFAULT 0,
        local_play_count INTEGER DEFAULT 0,
        last_played_at TEXT,
        position INTEGER,
        playlist_id TEXT,
        added_at TEXT,
        updated_at TEXT,
        created_at TEXT,
        synced_at TEXT
      )
    ''');

    final selectCols = [
      _selectColumnExpr(cols, 'id'),
      _selectColumnExpr(cols, 'source_id'),
      _selectColumnExpr(
        cols,
        'source_type',
        fallback: "'bilibili'",
        coalesceFallback: "'bilibili'",
      ),
      _selectColumnExpr(cols, 'title', fallback: "''", coalesceFallback: "''"),
      _selectColumnExpr(cols, 'artist'),
      _selectColumnExpr(cols, 'album'),
      _selectColumnExpr(cols, 'duration'),
      _selectColumnExpr(cols, 'cover_url'),
      _selectColumnExpr(cols, 'cover_blob'),
      _selectColumnExpr(cols, 'bvid'),
      _selectColumnExpr(cols, 'uploader'),
      _selectColumnExpr(cols, 'uploader_mid'),
      _selectColumnExpr(cols, 'play_count'),
      _selectColumnExpr(cols, 'local_path'),
      _selectColumnExpr(cols, 'is_downloaded', fallback: '0'),
      _selectColumnExpr(cols, 'is_favorite', fallback: '0'),
      _selectColumnExpr(cols, 'local_play_count', fallback: '0'),
      _selectColumnExpr(cols, 'last_played_at'),
      _selectColumnExpr(cols, 'position'),
      _selectColumnExpr(cols, 'playlist_id'),
      _selectColumnExpr(cols, 'added_at'),
      _selectColumnExpr(cols, 'updated_at'),
      _selectColumnExpr(cols, 'created_at'),
      _selectColumnExpr(cols, 'synced_at'),
    ].join(', ');

    await db.execute('INSERT INTO tracks_new SELECT $selectCols FROM tracks');

    await db.execute('DROP TABLE tracks');
    await db.execute('ALTER TABLE tracks_new RENAME TO tracks');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tracks_source_id ON tracks(source_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tracks_source_type ON tracks(source_type)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tracks_is_downloaded ON tracks(is_downloaded)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tracks_is_favorite ON tracks(is_favorite)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_tracks_playlist ON tracks(playlist_id, position)',
    );

    AppLogger.info('AppDatabase', 'V5 迁移完成');
  }

  /// 升级到版本 6：添加独立的 playlists 和 playlist_items 表
  Future<void> _upgradeToV6(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V6：添加 playlists 和 playlist_items 表');

    try {
      // 1. 创建 playlists 表（若不存在）
      await db.execute('''
        CREATE TABLE IF NOT EXISTS playlists (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          server_id TEXT,
          name TEXT NOT NULL,
          description TEXT,
          cover_url TEXT,
          cover_blob BLOB,
          type TEXT DEFAULT 'user',
          system_type TEXT,
          is_public INTEGER DEFAULT 0,
          play_count INTEGER DEFAULT 0,
          item_count INTEGER DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT,
          synced_at TEXT
        )
      ''');

      // 2. 创建 playlist_items 表（若不存在）
      await db.execute('''
        CREATE TABLE IF NOT EXISTS playlist_items (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          playlist_id INTEGER NOT NULL,
          track_id INTEGER NOT NULL,
          position INTEGER NOT NULL DEFAULT 0,
          added_at TEXT NOT NULL,
          FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
          FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE,
          UNIQUE(playlist_id, track_id)
        )
      ''');

      // 3. 创建索引
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlists_type ON playlists(type)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlists_system_type ON playlists(system_type)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlist_items_playlist ON playlist_items(playlist_id, position)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlist_items_track ON playlist_items(track_id)',
      );

      if (!await _tableExists(db, 'tracks')) return;
      final trackCols = await _getTableColumns(db, 'tracks');
      final playlistCols = await _getTableColumns(db, 'playlists');

      // 4. 仅当 tracks 表存在 playlist_id 列时迁移歌单关联数据
      if (trackCols.contains('playlist_id')) {
        final existingPlaylists = await db.rawQuery('''
          SELECT DISTINCT playlist_id FROM tracks WHERE playlist_id IS NOT NULL
        ''');

        AppLogger.info(
          'AppDatabase',
          '发现 ${existingPlaylists.length} 个歌单需要迁移',
        );

        for (final row in existingPlaylists) {
          final playlistId = row['playlist_id']?.toString();
          if (playlistId == null || playlistId.isEmpty) continue;

          final tracksInPlaylist = await db.query(
            'tracks',
            where: 'playlist_id = ?',
            whereArgs: [playlistId],
            orderBy: trackCols.contains('position') ? 'position ASC' : 'id ASC',
          );

          final now = DateTime.now().toIso8601String();
          final playlistData = <String, dynamic>{
            if (playlistCols.contains('server_id')) 'server_id': playlistId,
            'name': '导入的歌单 $playlistId',
            if (playlistCols.contains('type')) 'type': 'user',
            if (playlistCols.contains('item_count'))
              'item_count': tracksInPlaylist.length,
            'created_at': now,
            if (playlistCols.contains('updated_at')) 'updated_at': now,
          };

          final playlistDbId = await db.insert('playlists', playlistData);

          for (var i = 0; i < tracksInPlaylist.length; i++) {
            final track = tracksInPlaylist[i];
            await db.insert(
              'playlist_items',
              {
                'playlist_id': playlistDbId,
                'track_id': track['id'],
                'position': i,
                'added_at': (trackCols.contains('added_at')
                        ? track['added_at']
                        : null) ??
                    now,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
        }
      }

      // 5. 重建 tracks 表（移除 playlist_id 和 position 字段）
      await db.execute('DROP TABLE IF EXISTS tracks_new');
      await db.execute('''
        CREATE TABLE tracks_new (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          source_id TEXT NOT NULL UNIQUE,
          source_type TEXT NOT NULL,
          title TEXT NOT NULL,
          artist TEXT,
          album TEXT,
          duration INTEGER,
          cover_url TEXT,
          cover_blob BLOB,
          bvid TEXT,
          uploader TEXT,
          uploader_mid TEXT,
          play_count INTEGER,
          local_path TEXT,
          is_downloaded INTEGER DEFAULT 0,
          is_favorite INTEGER DEFAULT 0,
          local_play_count INTEGER DEFAULT 0,
          last_played_at TEXT,
          added_at TEXT,
          updated_at TEXT,
          created_at TEXT,
          synced_at TEXT
        )
      ''');

      final selectCols = [
        _selectColumnExpr(trackCols, 'id'),
        _selectColumnExpr(trackCols, 'source_id'),
        _selectColumnExpr(
          trackCols,
          'source_type',
          fallback: "'bilibili'",
          coalesceFallback: "'bilibili'",
        ),
        _selectColumnExpr(
          trackCols,
          'title',
          fallback: "''",
          coalesceFallback: "''",
        ),
        _selectColumnExpr(trackCols, 'artist'),
        _selectColumnExpr(trackCols, 'album'),
        _selectColumnExpr(trackCols, 'duration'),
        _selectColumnExpr(trackCols, 'cover_url'),
        _selectColumnExpr(trackCols, 'cover_blob'),
        _selectColumnExpr(trackCols, 'bvid'),
        _selectColumnExpr(trackCols, 'uploader'),
        _selectColumnExpr(trackCols, 'uploader_mid'),
        _selectColumnExpr(trackCols, 'play_count'),
        _selectColumnExpr(trackCols, 'local_path'),
        _selectColumnExpr(trackCols, 'is_downloaded', fallback: '0'),
        _selectColumnExpr(trackCols, 'is_favorite', fallback: '0'),
        _selectColumnExpr(trackCols, 'local_play_count', fallback: '0'),
        _selectColumnExpr(trackCols, 'last_played_at'),
        _selectColumnExpr(trackCols, 'added_at'),
        _selectColumnExpr(trackCols, 'updated_at'),
        _selectColumnExpr(trackCols, 'created_at'),
        _selectColumnExpr(trackCols, 'synced_at'),
      ].join(', ');

      await db.execute('INSERT INTO tracks_new SELECT $selectCols FROM tracks');

      await db.execute('DROP TABLE tracks');
      await db.execute('ALTER TABLE tracks_new RENAME TO tracks');

      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_source_id ON tracks(source_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_source_type ON tracks(source_type)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_is_downloaded ON tracks(is_downloaded)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_is_favorite ON tracks(is_favorite)',
      );

      AppLogger.info('AppDatabase', 'V6 迁移完成');
    } catch (e) {
      AppLogger.error('AppDatabase', 'V6 迁移失败: $e');
      rethrow;
    }
  }

  Future<void> _upgradeToV9(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V9：删除服务端同步字段');

    if (await _tableExists(db, 'tracks')) {
      final trackCols = await _getTableColumns(db, 'tracks');

      await db.execute('DROP TABLE IF EXISTS tracks_new');
      await db.execute('''
        CREATE TABLE tracks_new (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          source_id TEXT NOT NULL UNIQUE,
          source_type TEXT NOT NULL,
          title TEXT NOT NULL,
          artist TEXT,
          album TEXT,
          duration INTEGER,
          cover_url TEXT,
          cover_blob BLOB,
          bvid TEXT,
          uploader TEXT,
          uploader_mid TEXT,
          play_count INTEGER,
          local_path TEXT,
          is_downloaded INTEGER DEFAULT 0,
          download_status TEXT DEFAULT '',
          download_progress INTEGER DEFAULT 0,
          is_favorite INTEGER DEFAULT 0,
          local_play_count INTEGER DEFAULT 0,
          last_played_at TEXT,
          position INTEGER,
          playlist_id TEXT,
          added_at TEXT,
          updated_at TEXT,
          created_at TEXT
        )
      ''');

      final selectTrackCols = [
        _selectColumnExpr(trackCols, 'id'),
        _selectColumnExpr(trackCols, 'source_id'),
        _selectColumnExpr(
          trackCols,
          'source_type',
          fallback: "'bilibili'",
          coalesceFallback: "'bilibili'",
        ),
        _selectColumnExpr(
          trackCols,
          'title',
          fallback: "''",
          coalesceFallback: "''",
        ),
        _selectColumnExpr(trackCols, 'artist'),
        _selectColumnExpr(trackCols, 'album'),
        _selectColumnExpr(trackCols, 'duration'),
        _selectColumnExpr(trackCols, 'cover_url'),
        _selectColumnExpr(trackCols, 'cover_blob'),
        _selectColumnExpr(trackCols, 'bvid'),
        _selectColumnExpr(trackCols, 'uploader'),
        _selectColumnExpr(trackCols, 'uploader_mid'),
        _selectColumnExpr(trackCols, 'play_count'),
        _selectColumnExpr(trackCols, 'local_path'),
        _selectColumnExpr(trackCols, 'is_downloaded', fallback: '0'),
        _selectColumnExpr(
          trackCols,
          'download_status',
          fallback: "''",
          coalesceFallback: "''",
        ),
        _selectColumnExpr(trackCols, 'download_progress', fallback: '0'),
        _selectColumnExpr(trackCols, 'is_favorite', fallback: '0'),
        _selectColumnExpr(trackCols, 'local_play_count', fallback: '0'),
        _selectColumnExpr(trackCols, 'last_played_at'),
        _selectColumnExpr(trackCols, 'position'),
        _selectColumnExpr(trackCols, 'playlist_id'),
        _selectColumnExpr(trackCols, 'added_at'),
        _selectColumnExpr(trackCols, 'updated_at'),
        _selectColumnExpr(trackCols, 'created_at'),
      ].join(', ');

      await db.execute(
        'INSERT INTO tracks_new SELECT $selectTrackCols FROM tracks',
      );

      await db.execute('DROP TABLE tracks');
      await db.execute('ALTER TABLE tracks_new RENAME TO tracks');

      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_source_id ON tracks(source_id)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_source_type ON tracks(source_type)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_is_downloaded ON tracks(is_downloaded)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_is_favorite ON tracks(is_favorite)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_tracks_playlist ON tracks(playlist_id, position)',
      );
    }

    if (await _tableExists(db, 'playlists')) {
      final plCols = await _getTableColumns(db, 'playlists');
      final nowLiteral = "'${DateTime.now().toIso8601String()}'";

      await db.execute('DROP TABLE IF EXISTS playlists_new');
      await db.execute('''
        CREATE TABLE playlists_new (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          description TEXT,
          cover_url TEXT,
          cover_blob BLOB,
          type TEXT DEFAULT 'user',
          system_type TEXT,
          is_public INTEGER DEFAULT 0,
          play_count INTEGER DEFAULT 0,
          item_count INTEGER DEFAULT 0,
          created_at TEXT NOT NULL,
          updated_at TEXT
        )
      ''');

      final selectPlaylistCols = [
        _selectColumnExpr(plCols, 'id'),
        _selectColumnExpr(
          plCols,
          'name',
          fallback: "''",
          coalesceFallback: "''",
        ),
        _selectColumnExpr(plCols, 'description'),
        _selectColumnExpr(plCols, 'cover_url'),
        _selectColumnExpr(plCols, 'cover_blob'),
        _selectColumnExpr(
          plCols,
          'type',
          fallback: "'user'",
          coalesceFallback: "'user'",
        ),
        _selectColumnExpr(plCols, 'system_type'),
        _selectColumnExpr(plCols, 'is_public', fallback: '0'),
        _selectColumnExpr(plCols, 'play_count', fallback: '0'),
        _selectColumnExpr(plCols, 'item_count', fallback: '0'),
        _selectColumnExpr(
          plCols,
          'created_at',
          fallback: nowLiteral,
          coalesceFallback: nowLiteral,
        ),
        _selectColumnExpr(plCols, 'updated_at'),
      ].join(', ');

      await db.execute(
        'INSERT INTO playlists_new SELECT $selectPlaylistCols FROM playlists',
      );

      await db.execute('DROP TABLE playlists');
      await db.execute('ALTER TABLE playlists_new RENAME TO playlists');

      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlists_type ON playlists(type)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlists_system_type ON playlists(system_type)',
      );
    }

    AppLogger.info('AppDatabase', 'V9 迁移完成');
  }

  /// 升级到版本 10：确保 playlists/playlist_items 表存在
  ///
  /// 修复 v9 中 `_createDB` 缺少这两张表的问题。
  Future<void> _upgradeToV10(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V10：确保 playlists/playlist_items 表存在');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS playlists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        description TEXT,
        cover_url TEXT,
        cover_blob BLOB,
        type TEXT DEFAULT 'user',
        system_type TEXT,
        is_public INTEGER DEFAULT 0,
        play_count INTEGER DEFAULT 0,
        item_count INTEGER DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS playlist_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        playlist_id INTEGER NOT NULL,
        track_id INTEGER NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        added_at TEXT NOT NULL,
        FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
        FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE,
        UNIQUE(playlist_id, track_id)
      )
    ''');

    final plCols = await _getTableColumns(db, 'playlists');
    if (plCols.contains('type')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlists_type ON playlists(type)',
      );
    }
    if (plCols.contains('system_type')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlists_system_type ON playlists(system_type)',
      );
    }

    final piCols = await _getTableColumns(db, 'playlist_items');
    if (piCols.contains('playlist_id') && piCols.contains('position')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlist_items_playlist ON playlist_items(playlist_id, position)',
      );
    }
    if (piCols.contains('track_id')) {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_playlist_items_track ON playlist_items(track_id)',
      );
    }

    AppLogger.info('AppDatabase', 'V10 迁移完成');
  }

  /// 升级到版本 11：添加 cid 字段到 download_tasks 表（多P下载支持）
  Future<void> _upgradeToV11(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V11：添加 cid 字段');
    if (!await _tableExists(db, 'download_tasks')) return;

    await _addColumnIfMissing(db, 'download_tasks', 'cid', 'INTEGER');
  }

  /// 升级到版本 12：添加 album_title 字段到 download_tasks 表
  Future<void> _upgradeToV12(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V12：添加 album_title 字段');
    if (!await _tableExists(db, 'download_tasks')) return;

    await _addColumnIfMissing(db, 'download_tasks', 'album_title', 'TEXT');
  }

  /// 升级到版本 13：播放历史来源追踪 + 清理 nowPlaying
  Future<void> _upgradeToV13(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V13：播放历史来源追踪 + 清理 nowPlaying');

    if (await _tableExists(db, 'play_history')) {
      await _addColumnIfMissing(db, 'play_history', 'source_type', 'TEXT');
      await _addColumnIfMissing(db, 'play_history', 'source_id', 'TEXT');
    }

    // 清理 now_playing 系统歌单及其关联项
    if (await _tableExists(db, 'playlists')) {
      final plCols = await _getTableColumns(db, 'playlists');
      if (plCols.contains('system_type')) {
        final nowPlayingRows = await db.query(
          'playlists',
          where: 'system_type = ?',
          whereArgs: ['now_playing'],
        );
        final hasPlaylistItems = await _tableExists(db, 'playlist_items');
        for (final row in nowPlayingRows) {
          final id = row['id'] as int;
          if (hasPlaylistItems) {
            await db.delete(
              'playlist_items',
              where: 'playlist_id = ?',
              whereArgs: [id],
            );
          }
          await db.delete('playlists', where: 'id = ?', whereArgs: [id]);
        }
      }
    }
    AppLogger.info('AppDatabase', 'V13 迁移完成');
  }

  /// 升级到版本 14：添加在线源状态追踪
  ///
  /// 新增 online_status 和 last_online_check_at 字段到 tracks 表，
  /// 用于追踪 B 站在线源是否仍可访问。（双轴正交：file + online）
  Future<void> _upgradeToV14(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V14：添加在线源状态追踪');
    if (!await _tableExists(db, 'tracks')) return;

    final columns = await _getTableColumns(db, 'tracks');
    if (!columns.contains('online_status')) {
      await db.execute('''
        ALTER TABLE tracks
        ADD COLUMN online_status TEXT DEFAULT 'unchecked'
      ''');
      AppLogger.info('AppDatabase', '添加 online_status 字段成功');
    }

    if (!columns.contains('last_online_check_at')) {
      await db.execute('''
        ALTER TABLE tracks
        ADD COLUMN last_online_check_at TEXT
      ''');
      AppLogger.info('AppDatabase', '添加 last_online_check_at 字段成功');
    }

    // 创建索引，方便查询需要验证的在线状态
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_tracks_online_status ON tracks(online_status)
    ''');
  }

  /// 升级到版本 15：
  /// 1. 为 play_history 添加 origin_id 字段，分离曲目 source_id 与播放来源 ID
  /// 2. 回填 play_history 中缺失的 source_id（无法恢复的空行清理，避免 INNER JOIN 静默丢弃）
  /// 3. 补充缺失的高频查询索引
  Future<void> _upgradeToV15(Database db) async {
    AppLogger.info('AppDatabase', '升级数据库到 V15：origin_id、回填 source_id 与补充索引');

    if (await _tableExists(db, 'play_history')) {
      await _addColumnIfMissing(db, 'play_history', 'origin_id', 'TEXT');
      await _addColumnIfMissing(db, 'play_history', 'source_id', 'TEXT');

      final phCols = await _getTableColumns(db, 'play_history');
      if (await _tableExists(db, 'tracks')) {
        final trackCols = await _getTableColumns(db, 'tracks');
        if (phCols.contains('track_id') &&
            trackCols.contains('id') &&
            trackCols.contains('source_id')) {
          await db.execute('''
            UPDATE play_history
            SET source_id = (
              SELECT t.source_id FROM tracks t WHERE t.id = play_history.track_id
            )
            WHERE (source_id IS NULL OR source_id = '') AND track_id IS NOT NULL
          ''');
        }
      }

      // 清理无法恢复 source_id 的孤儿历史记录
      await db.execute(
        "DELETE FROM play_history WHERE source_id IS NULL OR source_id = ''",
      );

      if (phCols.contains('source_id') && phCols.contains('played_at')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_play_history_source_played ON play_history(source_id, played_at)',
        );
      }
    }

    if (await _tableExists(db, 'download_tasks')) {
      final dtCols = await _getTableColumns(db, 'download_tasks');
      if (dtCols.contains('track_id')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_download_tasks_track_id ON download_tasks(track_id)',
        );
      }
    }

    if (await _tableExists(db, 'tracks')) {
      final trackCols = await _getTableColumns(db, 'tracks');
      if (trackCols.contains('updated_at')) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_tracks_updated_at ON tracks(updated_at)',
        );
      }
    }

    AppLogger.info('AppDatabase', 'V15 迁移完成');
  }

  static const Set<String> _metadataStringColumns = {
    'source_type',
    'title',
    'artist',
    'album',
    'cover_url',
    'bvid',
    'uploader',
    'uploader_mid',
  };

  static const Set<String> _metadataPositiveIntColumns = {
    'duration',
    'play_count',
  };

  static const Set<String> _protectedStatusColumns = {
    'is_favorite',
    'is_downloaded',
    'local_path',
    'local_play_count',
    'last_played_at',
    'online_status',
    'last_online_check_at',
    'cover_blob',
    'download_status',
    'download_progress',
  };

  Map<String, dynamic> _buildSafeTrackUpdate({
    required Map<String, dynamic> existing,
    required Map<String, dynamic> incoming,
    required String now,
    required bool overwriteStatusFields,
  }) {
    final updateData = <String, dynamic>{'updated_at': now};
    final sourceId = existing['source_id'] as String?;

    for (final col in _metadataStringColumns) {
      final value = incoming[col];
      if (value is! String) continue;
      final trimmed = value.trim();
      if (trimmed.isEmpty) continue;
      // 避免用退化的 bvid/source_id 覆盖已有真实标题
      if (col == 'title' && sourceId != null && trimmed == sourceId) {
        final existingTitle = existing['title'] as String?;
        if (existingTitle != null &&
            existingTitle.trim().isNotEmpty &&
            existingTitle.trim() != sourceId) {
          continue;
        }
      }
      updateData[col] = value;
    }

    for (final col in _metadataPositiveIntColumns) {
      final value = incoming[col];
      if (value is int && value > 0) {
        updateData[col] = value;
      }
    }

    if (overwriteStatusFields) {
      for (final col in _protectedStatusColumns) {
        if (incoming.containsKey(col)) {
          updateData[col] = incoming[col];
        }
      }
    }

    return updateData;
  }

  /// 在事务内安全执行 Track UPSERT（不修改调用方 Map，不覆写状态字段）
  Future<int> insertOrUpdateTrackInTransaction(
    Transaction txn,
    Map<String, dynamic> track, {
    bool overwriteStatusFields = false,
  }) async {
    final data = Map<String, dynamic>.from(track)
      ..remove('id')
      ..remove('position')
      ..remove('playlist_id');
    final now = DateTime.now().toIso8601String();
    final sourceId = data['source_id'] as String?;

    if (sourceId != null && sourceId.isNotEmpty) {
      final existing = await txn.query(
        'tracks',
        where: 'source_id = ?',
        whereArgs: [sourceId],
        limit: 1,
      );

      if (existing.isNotEmpty) {
        final row = existing.first;
        final id = row['id'] as int;
        final updateData = _buildSafeTrackUpdate(
          existing: row,
          incoming: data,
          now: now,
          overwriteStatusFields: overwriteStatusFields,
        );
        await txn.update('tracks', updateData, where: 'id = ?', whereArgs: [id]);
        AppLogger.info(
          'AppDatabase',
          '更新 Track: $id - ${updateData['title'] ?? row['title']}',
        );
        return id;
      }
    }

    data['created_at'] ??= now;
    data['updated_at'] = now;
    final id = await txn.insert('tracks', data);
    AppLogger.info('AppDatabase', '插入 Track: $id - ${data['title']}');
    return id;
  }

  /// 插入或更新 Track（UPSERT）
  ///
  /// 冲突时仅合并非空元数据，不会覆盖 is_favorite / is_downloaded / local_path /
  /// local_play_count / online_status / cover_blob 等用户与状态字段，除非显式指定
  /// [overwriteStatusFields] 为 true 或调用 [updateTrackStatus]。
  Future<int> insertOrUpdateTrack(
    Map<String, dynamic> track, {
    bool overwriteStatusFields = false,
  }) async {
    final db = await database;
    try {
      return await db.transaction(
        (txn) => insertOrUpdateTrackInTransaction(
          txn,
          track,
          overwriteStatusFields: overwriteStatusFields,
        ),
      );
    } catch (e) {
      AppLogger.error('AppDatabase', '插入/更新 Track 失败: $e');
      rethrow;
    }
  }

  /// 显式更新 Track 状态/用户字段（与元数据 UPSERT 分离）
  Future<void> updateTrackStatus(
    int id, {
    bool? isFavorite,
    bool? isDownloaded,
    String? localPath,
    bool clearLocalPath = false,
    String? onlineStatus,
    DateTime? lastOnlineCheckAt,
    List<int>? coverBlob,
    int? localPlayCount,
    DateTime? lastPlayedAt,
    String? downloadStatus,
    int? downloadProgress,
  }) async {
    final data = <String, dynamic>{};
    if (isFavorite != null) data['is_favorite'] = isFavorite ? 1 : 0;
    if (isDownloaded != null) data['is_downloaded'] = isDownloaded ? 1 : 0;
    if (clearLocalPath) {
      data['local_path'] = null;
    } else if (localPath != null) {
      data['local_path'] = localPath;
    }
    if (onlineStatus != null) data['online_status'] = onlineStatus;
    if (lastOnlineCheckAt != null) {
      data['last_online_check_at'] = lastOnlineCheckAt.toIso8601String();
    }
    if (coverBlob != null) data['cover_blob'] = coverBlob;
    if (localPlayCount != null) data['local_play_count'] = localPlayCount;
    if (lastPlayedAt != null) {
      data['last_played_at'] = lastPlayedAt.toIso8601String();
    }
    if (downloadStatus != null) data['download_status'] = downloadStatus;
    if (downloadProgress != null) data['download_progress'] = downloadProgress;

    if (data.isEmpty) return;
    await updateTrack(id, data);
  }

  /// 根据 ID 获取 Track
  Future<Map<String, dynamic>?> getTrackById(int id) async {
    final db = await database;
    final maps = await db.query(
      'tracks',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return maps.isNotEmpty ? maps.first : null;
  }

  /// 根据 source_id 获取 Track
  Future<Map<String, dynamic>?> getTrackBySourceId(String sourceId) async {
    final db = await database;
    final maps = await db.query(
      'tracks',
      where: 'source_id = ?',
      whereArgs: [sourceId],
      limit: 1,
    );
    return maps.isNotEmpty ? maps.first : null;
  }

  /// 获取所有 Tracks
  Future<List<Map<String, dynamic>>> getAllTracks() async {
    final db = await database;
    return await db.query('tracks', orderBy: 'updated_at DESC');
  }

  /// 获取已下载的 Tracks
  Future<List<Map<String, dynamic>>> getDownloadedTracks() async {
    final db = await database;
    return await db.query(
      'tracks',
      where: 'is_downloaded = ?',
      whereArgs: [1],
      orderBy: 'updated_at DESC',
    );
  }

  /// 获取收藏的 Tracks
  Future<List<Map<String, dynamic>>> getFavoriteTracks() async {
    final db = await database;
    return await db.query(
      'tracks',
      where: 'is_favorite = ?',
      whereArgs: [1],
      orderBy: 'updated_at DESC',
    );
  }

  /// 搜索 Tracks
  Future<List<Map<String, dynamic>>> searchTracks(String keyword) async {
    final db = await database;
    return await db.query(
      'tracks',
      where: 'title LIKE ? OR artist LIKE ?',
      whereArgs: ['%$keyword%', '%$keyword%'],
      orderBy: 'updated_at DESC',
    );
  }

  /// 更新 Track
  Future<void> updateTrack(int id, Map<String, dynamic> data) async {
    final db = await database;
    final payload = Map<String, dynamic>.from(data)
      ..['updated_at'] = DateTime.now().toIso8601String();
    await db.update('tracks', payload, where: 'id = ?', whereArgs: [id]);
  }

  /// 切换收藏状态
  Future<void> toggleTrackFavorite(int id, bool isFavorite) async {
    await updateTrack(id, {'is_favorite': isFavorite ? 1 : 0});
  }

  /// 标记为已下载
  Future<void> markTrackAsDownloaded(int id, String localPath) async {
    await updateTrack(id, {'is_downloaded': 1, 'local_path': localPath});
  }

  /// 删除 Track
  Future<void> deleteTrack(int id) async {
    final db = await database;
    await db.delete('tracks', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== Download Tasks CRUD ====================

  /// 插入下载任务
  Future<int> insertDownloadTask(Map<String, dynamic> task) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final payload = Map<String, dynamic>.from(task)
      ..['created_at'] = task['created_at'] ?? now
      ..['updated_at'] = now;
    final id = await db.insert('download_tasks', payload);
    AppLogger.info('AppDatabase', '插入下载任务: $id');
    return id;
  }

  /// 根据 ID 获取下载任务
  Future<Map<String, dynamic>?> getDownloadTaskById(int id) async {
    final db = await database;
    final maps = await db.query(
      'download_tasks',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return maps.isNotEmpty ? maps.first : null;
  }

  /// 根据 BVID（及可选分 P cid）获取最新一条下载任务
  Future<Map<String, dynamic>?> getDownloadTaskByBvid(
    String bvid, {
    int? cid,
  }) async {
    final db = await database;
    final maps = cid != null
        ? await db.query(
            'download_tasks',
            where: 'bvid = ? AND cid = ?',
            whereArgs: [bvid, cid],
            orderBy: 'id DESC',
            limit: 1,
          )
        : await db.query(
            'download_tasks',
            where: 'bvid = ?',
            whereArgs: [bvid],
            orderBy: 'id DESC',
            limit: 1,
          );
    return maps.isNotEmpty ? maps.first : null;
  }

  /// 获取所有下载任务
  Future<List<Map<String, dynamic>>> getAllDownloadTasks() async {
    final db = await database;
    return await db.query('download_tasks', orderBy: 'created_at DESC');
  }

  /// 根据状态获取下载任务
  Future<List<Map<String, dynamic>>> getDownloadTasksByStatus(
    DownloadStatus status,
  ) async {
    final db = await database;
    return await db.query(
      'download_tasks',
      where: 'status = ?',
      whereArgs: [status.value],
      orderBy: 'created_at DESC',
    );
  }

  /// 更新下载任务
  Future<void> updateDownloadTask(int id, Map<String, dynamic> data) async {
    final db = await database;
    final payload = Map<String, dynamic>.from(data)
      ..['updated_at'] = DateTime.now().toIso8601String();
    await db.update('download_tasks', payload, where: 'id = ?', whereArgs: [id]);
  }

  /// 更新下载进度
  Future<void> updateDownloadProgress(
    int id,
    int downloadedBytes,
    int totalBytes,
  ) async {
    await updateDownloadTask(id, {
      'downloaded_bytes': downloadedBytes,
      'total_bytes': totalBytes,
      'last_progress_at': DateTime.now().toIso8601String(),
    });
  }

  /// 更新下载状态
  Future<void> updateDownloadStatus(int id, DownloadStatus status) async {
    final data = <String, dynamic>{'status': status.value};
    if (status == DownloadStatus.completed) {
      data['completed_at'] = DateTime.now().toIso8601String();
    }
    await updateDownloadTask(id, data);
  }

  /// 删除下载任务
  Future<void> deleteDownloadTask(int id) async {
    final db = await database;
    await db.delete('download_tasks', where: 'id = ?', whereArgs: [id]);
  }

  /// 清空已完成的任务
  Future<void> clearCompletedDownloadTasks() async {
    final db = await database;
    await db.delete(
      'download_tasks',
      where: 'status = ?',
      whereArgs: [DownloadStatus.completed.value],
    );
  }

  // ==================== Play History CRUD ====================

  /// 插入播放历史
  Future<int> insertPlayHistory(Map<String, dynamic> history) async {
    final db = await database;
    final payload = Map<String, dynamic>.from(history)
      ..['played_at'] = history['played_at'] ?? DateTime.now().toIso8601String();
    return await db.insert('play_history', payload);
  }

  /// 获取最近播放
  Future<List<Map<String, dynamic>>> getRecentPlayHistory({
    int limit = 20,
  }) async {
    final db = await database;
    return await db.query(
      'play_history',
      orderBy: 'played_at DESC',
      limit: limit,
    );
  }

  /// 清空播放历史
  Future<void> clearPlayHistory() async {
    final db = await database;
    await db.delete('play_history');
  }

  // ==================== 事务支持 ====================

  /// 执行事务（批量操作）
  ///
  /// 将多个数据库操作包装在一个事务中，避免多次获取锁导致的锁定问题。
  /// 所有操作要么全部成功，要么全部回滚。
  Future<T> transaction<T>(Future<T> Function(Transaction txn) action) async {
    final db = await database;
    return await db.transaction(action);
  }

  /// 批量操作（非事务，但更高效）
  ///
  /// 适用于不需要原子性的批量操作。
  Future<List<Object?>> batch(
    List<Future<void> Function(Batch)> actions,
  ) async {
    final db = await database;
    final batch = db.batch();
    for (final action in actions) {
      await action(batch);
    }
    return await batch.commit(continueOnError: false);
  }

  // ==================== Utility ====================

  /// 关闭数据库
  Future<void> close() async {
    final db = _database ?? await _opening;
    await db?.close();
    _database = null;
  }

  /// 删除数据库（用于测试或重置）
  Future<void> deleteDatabase() async {
    final factory = _factory ?? databaseFactory;
    final path =
        _path ?? join(await factory.getDatabasesPath(), 'listen_vision.db');
    await close();
    await factory.deleteDatabase(path);
    AppLogger.info('AppDatabase', '数据库已删除');
  }

  /// 获取数据库统计信息
  Future<Map<String, int>> getStats() async {
    final db = await database;

    final trackResult = await db.rawQuery('SELECT COUNT(*) FROM tracks');
    final downloadResult = await db.rawQuery(
      'SELECT COUNT(*) FROM download_tasks',
    );
    final historyResult = await db.rawQuery(
      'SELECT COUNT(*) FROM play_history',
    );

    return {
      'tracks': Sqflite.firstIntValue(trackResult) ?? 0,
      'download_tasks': Sqflite.firstIntValue(downloadResult) ?? 0,
      'play_history': Sqflite.firstIntValue(historyResult) ?? 0,
    };
  }
}
