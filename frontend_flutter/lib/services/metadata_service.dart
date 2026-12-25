import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import '../core/network/dio_client.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, mustCallSuper, visibleForTesting;

import '../core/utils/app_logger.dart';
import '../core/utils/audio_metadata_helper.dart';
import '../core/constants/playback_config.dart';
import 'bilibili_headers.dart';

/// 音频元数据结果
///
/// 统一的元数据返回格式
class MetadataResult {
  /// 标题
  final String title;

  /// 艺术家
  final String artist;

  /// 专辑
  final String album;

  /// 封面图片数据
  final Uint8List? cover;

  /// 时长（秒）
  final int? duration;

  const MetadataResult({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.cover,
    this.duration,
  });

  /// 是否为空元数据
  bool get isEmpty => title.isEmpty && artist.isEmpty;

  /// 转换为 Map（向后兼容）
  Map<String, dynamic> toMap() {
    return {
      'title': title,
      'artist': artist,
      'album': album,
      'cover': cover,
      'duration': duration,
    };
  }

  @override
  String toString() {
    return 'MetadataResult(title: $title, artist: $artist, album: $album, hasCover: ${cover != null})';
  }
}

/// 音频元数据服务
///
/// 封装 audio_metadata_reader 包和在线封面加载。
///
/// 职责：
/// - 从本地音频文件提取元数据（标题、艺术家、专辑、封面）
/// - 从网络加载在线音频封面
/// - 从文件路径提取元数据（后备方案）
/// - 封面缓存管理
///
/// 注意：此服务仅封装元数据读取，不涉及业务逻辑。
class MetadataService {
  /// 默认封面缓存最大字节数（20 MB）
  static const int defaultMaxCacheBytes = 20 * 1024 * 1024;

  // ==================== 私有字段 ====================

  /// Dio 实例（用于加载在线封面）
  final Dio _dio;

  /// 是否由当前服务创建并拥有 Dio 实例
  final bool _ownsDio;

  /// 封面缓存（URL -> Uint8List）
  final Map<String, Uint8List> _coverCache = {};

  /// 当前封面缓存总字节数
  int _currentCacheBytes = 0;

  /// 是否已销毁
  bool _disposed = false;

  /// 封面缓存最大数量
  final int maxCacheSize;

  /// 封面缓存最大字节数
  final int maxCacheBytes;

  // ==================== 构造函数 ====================

  MetadataService({
    Dio? dio,
    this.maxCacheSize = PlaybackConfig.maxCoverCacheSize,
    this.maxCacheBytes = defaultMaxCacheBytes,
  }) : _dio = dio ?? DioClient.create(download: true),
       _ownsDio = dio == null {
    AppLogger.debug('MetadataService', '服务已创建');
  }

  // ==================== 本地元数据提取 ====================

  /// 从音频文件提取元数据
  ///
  /// [filePath] 音频文件路径
  /// [fetchCover] 是否提取封面图片（默认 true）
  ///
  /// 返回 MetadataResult 对象
  Future<MetadataResult> extractFromFile(
    String filePath, {
    bool fetchCover = true,
  }) async {
    final fileName = filePath.split(RegExp(r'[\\/]')).last;
    AppLogger.debug(
      'MetadataService',
      '========== 开始提取元数据: $fileName ==========',
    );

    // Android 11+ 需要权限（调用方负责）
    // Web 平台不支持 dart:io 的 File.existsSync()，需要特殊处理
    if (!kIsWeb) {
      // 非 Web 平台：检查文件是否存在
      if (!File(filePath).existsSync()) {
        AppLogger.error('MetadataService', '文件不存在: $filePath');
        return _extractFromPath(filePath);
      }
    } else {
      // Web 平台：blob URL 无法用 dart:io 检查，直接尝试读取
      AppLogger.debug('MetadataService', 'Web 平台，跳过文件存在性检查: $filePath');
    }

    try {
      // 检测是否是 m4s 格式（B站分离音频流）
      if (AudioMetadataHelper.isM4sFormat(filePath)) {
        AppLogger.info('MetadataService', '检测到 m4s 格式文件，使用路径提取');
        return _extractFromPath(filePath);
      }

      // 使用 AudioMetadataHelper 异步读取元数据
      final helper = AudioMetadataHelper();
      final result = await helper.readMetadataAsync(
        filePath: filePath,
        fetchCover: fetchCover,
      );

      AppLogger.debug(
        'MetadataService',
        '元数据提取完成: ${result.title} - ${result.artist}, hasCover=${result.cover != null}',
      );

      // 如果元数据为空，使用路径提取
      if (result.title.isEmpty && result.artist.isEmpty) {
        AppLogger.debug('MetadataService', '元数据为空，使用路径提取');
        return _extractFromPath(filePath);
      }

      return MetadataResult(
        title: result.title,
        artist: result.artist,
        album: result.album,
        cover: result.cover,
        duration: result.duration,
      );
    } catch (e) {
      final errorStr = e.toString().length > 150
          ? '${e.toString().substring(0, 150)}...'
          : e.toString();
      AppLogger.warn('MetadataService', '元数据提取失败，使用路径提取: $errorStr');
      return _extractFromPath(filePath);
    }
  }

  /// 从文件路径提取元数据（后备方案）
  ///
  /// 当无法从文件元数据获取时，从文件名推断
  MetadataResult _extractFromPath(String filePath) {
    final map = AudioMetadataHelper.extractFromPath(filePath);
    return MetadataResult(
      title: map['title'] as String,
      artist: map['artist'] as String,
      album: map['album'] as String,
      cover: map['cover'] as Uint8List?,
    );
  }

  /// 从文件路径快速提取元数据（公开方法）
  ///
  /// 用于不阻塞的默认元数据显示
  MetadataResult extractMetadataFromPath(String filePath) {
    return _extractFromPath(filePath);
  }

  /// 从字节数据提取元数据（用于 Android content:// URI 场景）
  ///
  /// [bytes] 音频文件字节数据
  /// [fileName] 文件名
  /// [fetchCover] 是否提取封面图片（默认 true）
  ///
  /// 返回 MetadataResult 对象
  Future<MetadataResult> extractFromBytes({
    required Uint8List bytes,
    required String fileName,
    bool fetchCover = true,
  }) async {
    AppLogger.debug(
      'MetadataService',
      '========== 开始从 bytes 提取元数据：$fileName ==========',
    );

    try {
      // 使用 AudioMetadataHelper 从 bytes 读取
      final helper = AudioMetadataHelper();
      final result = await helper.readMetadataFromBytes(
        bytes: bytes,
        fileName: fileName,
        fetchCover: fetchCover,
      );

      AppLogger.debug(
        'MetadataService',
        '元数据提取完成：${result.title} - ${result.artist}, hasCover=${result.cover != null}',
      );

      // 如果元数据为空，使用路径提取
      if (result.title.isEmpty && result.artist.isEmpty) {
        AppLogger.debug('MetadataService', '元数据为空，使用路径提取');
        return _extractFromPath(fileName);
      }

      return MetadataResult(
        title: result.title,
        artist: result.artist,
        album: result.album,
        cover: result.cover,
        duration: result.duration,
      );
    } catch (e) {
      final errorStr = e.toString().length > 150
          ? '${e.toString().substring(0, 150)}...'
          : e.toString();
      AppLogger.warn('MetadataService', '从 bytes 提取失败，使用路径提取：$errorStr');
      return _extractFromPath(fileName);
    }
  }

  // ==================== 在线封面加载 ====================

  /// 从 URL 加载封面图片
  ///
  /// [coverUrl] 封面图片 URL
  /// [useCache] 是否使用缓存（默认 true）
  ///
  /// 返回封面图片数据（Uint8List），失败返回 null
  Future<Uint8List?> loadOnlineCover(
    String coverUrl, {
    bool useCache = true,
  }) async {
    if (_disposed) return null;
    if (coverUrl.isEmpty) return null;

    final normalizedUrl = normalizeBilibiliUrl(coverUrl);

    // 检查缓存（命中时刷新 LRU 位置）
    if (useCache && _coverCache.containsKey(normalizedUrl)) {
      final cached = _coverCache.remove(normalizedUrl)!;
      _coverCache[normalizedUrl] = cached;
      AppLogger.debug('MetadataService', '使用缓存封面: $normalizedUrl');
      return cached;
    }

    try {
      AppLogger.debug('MetadataService', '加载在线封面: $normalizedUrl');

      final response = await _dio.get<List<int>>(
        normalizedUrl,
        options: Options(
          responseType: ResponseType.bytes,
          headers: bilibiliHeaders,
        ),
      );

      if (_disposed) return null;

      if (response.statusCode == 200 && response.data != null) {
        final imageData = Uint8List.fromList(response.data!);

        // 添加到缓存（仅在未销毁时写入）
        if (useCache && !_disposed) {
          _addToCache(normalizedUrl, imageData);
        }

        AppLogger.debug(
          'MetadataService',
          '封面加载成功，大小: ${imageData.length} bytes',
        );
        return imageData;
      }
    } catch (e) {
      AppLogger.error('MetadataService', '加载在线封面失败: $e');
    }

    return null;
  }

  /// 预加载封面（不阻塞当前流程）
  ///
  /// [coverUrl] 封面 URL
  /// [onLoaded] 加载完成回调
  void preloadCover(String coverUrl, void Function(Uint8List?) onLoaded) {
    if (_disposed) {
      onLoaded(null);
      return;
    }
    loadOnlineCover(coverUrl).then((coverData) {
      if (!_disposed) {
        onLoaded(coverData);
      }
    });
  }

  // ==================== 缓存管理 ====================

  /// 添加到缓存（同时受条目上限和字节数上限约束）
  void _addToCache(String url, Uint8List data) {
    if (_disposed) return;
    if (maxCacheSize <= 0 || maxCacheBytes <= 0) return;
    if (data.lengthInBytes > maxCacheBytes) {
      AppLogger.debug(
        'MetadataService',
        '封面过大 (${data.lengthInBytes} bytes > $maxCacheBytes)，跳过内存缓存',
      );
      return;
    }

    final existing = _coverCache.remove(url);
    if (existing != null) {
      _currentCacheBytes -= existing.lengthInBytes;
    }

    while (_coverCache.isNotEmpty &&
        (_coverCache.length >= maxCacheSize ||
            _currentCacheBytes + data.lengthInBytes > maxCacheBytes)) {
      final firstKey = _coverCache.keys.first;
      final removed = _coverCache.remove(firstKey);
      if (removed != null) {
        _currentCacheBytes -= removed.lengthInBytes;
      }
      AppLogger.debug('MetadataService', '缓存达上限，淘汰最旧封面: $firstKey');
    }

    _coverCache[url] = data;
    _currentCacheBytes += data.lengthInBytes;
    AppLogger.debug(
      'MetadataService',
      '添加到缓存: $url, 当前缓存数: ${_coverCache.length}, 总字节: $_currentCacheBytes',
    );
  }

  /// 清除封面缓存
  void clearCache() {
    _coverCache.clear();
    _currentCacheBytes = 0;
    AppLogger.debug('MetadataService', '封面缓存已清除');
  }

  /// 清除指定 URL 的缓存
  void clearCacheForUrl(String url) {
    final normalized = normalizeBilibiliUrl(url);
    final removed = _coverCache.remove(normalized) ?? _coverCache.remove(url);
    if (removed != null) {
      _currentCacheBytes -= removed.lengthInBytes;
    }
    AppLogger.debug('MetadataService', '已清除缓存: $url');
  }

  // ==================== 工具方法 ====================

  /// 从文件名提取扩展名
  String getFileExtension(String filePath) {
    final fileName = filePath.split(RegExp(r'[\\/]')).last;
    final lastDotIndex = fileName.lastIndexOf('.');
    if (lastDotIndex <= 0 || lastDotIndex == fileName.length - 1) {
      return '';
    }
    return fileName.substring(lastDotIndex + 1).toLowerCase();
  }

  /// 判断是否为支持的音频格式
  bool isSupportedAudioFormat(String filePath) {
    return AudioMetadataHelper.isSupportedAudioFormat(filePath);
  }

  /// 格式化时长（秒 -> MM:SS）
  String formatDuration(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  /// 检测文件是否是 m4s 格式（B站分离音频流）
  bool isM4sFormat(String filePath) {
    return AudioMetadataHelper.isM4sFormat(filePath);
  }

  /// 获取缓存条目数
  int get cacheSize => _coverCache.length;

  /// 获取当前封面缓存占用字节数
  int get cacheBytes => _currentCacheBytes;

  // ==================== 测试支持 ====================

  @visibleForTesting
  void setHttpClientAdapter(HttpClientAdapter adapter) {
    _dio.httpClientAdapter = adapter;
  }

  // ==================== 资源释放 ====================

  /// 释放资源
  ///
  /// 调用后对象不可再使用。
  @mustCallSuper
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    if (_ownsDio) {
      _dio.close();
    }
    _coverCache.clear();
    _currentCacheBytes = 0;

    AppLogger.debug('MetadataService', '服务已释放');
  }
}
