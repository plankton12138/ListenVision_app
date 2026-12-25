import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors/exceptions.dart';
import '../core/network/dio_client.dart';
import '../core/utils/app_logger.dart';
import '../models/audio.dart';
import '../models/recommendation.dart';
import 'bilibili_headers.dart';

final bilibiliApiServiceProvider = Provider<BilibiliApiService>((ref) {
  return BilibiliApiService(dio: ref.watch(apiDioProvider));
});

class AudioStreamInfo {
  final String url;
  final List<String> backupUrls;
  final int qualityId;
  final int size;
  final String codecs;

  const AudioStreamInfo({
    required this.url,
    this.backupUrls = const [],
    required this.qualityId,
    required this.size,
    required this.codecs,
  });

  List<String> get allUrls => [
    url,
    ...backupUrls,
  ].where((u) => u.isNotEmpty).toList();
}

class AudioStreamsData {
  final String bvid;
  final int cid;
  final String title;
  final List<AudioStreamInfo> streams;

  const AudioStreamsData({
    required this.bvid,
    required this.cid,
    required this.title,
    required this.streams,
  });
}

class BilibiliApiService {
  static const _baseUrl = 'https://api.bilibili.com';
  static const _logTag = 'BilibiliApiService';
  static const Duration defaultWbiKeyTtl = Duration(minutes: 30);
  static const Duration _buvid3RetryCooldown = Duration(minutes: 5);

  /// B 站 WBI 签名重排索引表
  static const List<int> _wbiMixinKeyEncTab = [
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
    27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
    37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
    22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
  ];

  static final RegExp _wbiCharFilter = RegExp(r"[!'()*]");
  static final RegExp _buvid3CookiePattern = RegExp(r'(?:^|;\s*)buvid3=([^;]+)');
  static final RegExp _htmlTagPattern = RegExp(r'<[^>]*>');
  static final RegExp _decimalEntityPattern = RegExp(r'&#(\d+);');
  static final RegExp _hexEntityPattern = RegExp(r'&#[xX]([0-9a-fA-F]+);');

  final Dio _dio;
  final Duration _wbiKeyTtl;
  final DateTime Function() _clock;
  final bool _hasInjectedWbiKey;
  final bool _enableBuvid3;

  String? _wbiMixinKey;
  DateTime? _wbiKeyFetchedAt;
  Future<String?>? _wbiKeyFuture;

  String? _buvid3;
  DateTime? _buvid3LastAttemptAt;
  Future<void>? _buvid3Future;

  BilibiliApiService({
    Dio? dio,
    String? wbiMixinKey,
    String? buvid3,
    Duration wbiKeyTtl = defaultWbiKeyTtl,
    DateTime Function()? clock,
    bool enableBuvid3 = true,
  }) : _dio = dio ?? DioClient.instance.dio,
       _wbiKeyTtl = wbiKeyTtl,
       _clock = clock ?? DateTime.now,
       _hasInjectedWbiKey = wbiMixinKey != null && wbiMixinKey.isNotEmpty,
       _enableBuvid3 = enableBuvid3,
       _wbiMixinKey = (wbiMixinKey != null && wbiMixinKey.isNotEmpty)
           ? wbiMixinKey
           : null,
       _wbiKeyFetchedAt = (wbiMixinKey != null && wbiMixinKey.isNotEmpty)
           ? (clock ?? DateTime.now)()
           : null,
       _buvid3 = (buvid3 != null && buvid3.isNotEmpty) ? buvid3 : null;

  /// 从 WBI 图片 URL 中提取无扩展名的文件名作为 key
  static String extractWbiKeyFromUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    final slashIndex = trimmed.lastIndexOf('/');
    final filename = slashIndex >= 0 ? trimmed.substring(slashIndex + 1) : trimmed;
    final dotIndex = filename.indexOf('.');
    return dotIndex >= 0 ? filename.substring(0, dotIndex) : filename;
  }

  /// 根据 `imgKey` 和 `subKey` 派生 32 位 WBI mixin key
  static String deriveWbiMixinKey(String imgKey, String subKey) {
    final raw = imgKey + subKey;
    if (raw.isEmpty) return '';
    final buffer = StringBuffer();
    for (final index in _wbiMixinKeyEncTab) {
      if (index < raw.length) {
        buffer.write(raw[index]);
        if (buffer.length == 32) break;
      }
    }
    return buffer.toString();
  }

  /// 对请求参数执行 B 站 WBI 签名，附加 `wts` 与 `w_rid`
  static Map<String, String> signWbiParams(
    Map<String, dynamic> params,
    String mixinKey, {
    int? wts,
  }) {
    final timestamp = wts ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sanitized = <String, String>{};
    for (final entry in params.entries) {
      if (entry.key == 'w_rid' || entry.value == null) continue;
      sanitized[entry.key] = entry.value.toString().replaceAll(_wbiCharFilter, '');
    }
    sanitized['wts'] = timestamp.toString();

    final sortedKeys = sanitized.keys.toList()..sort();
    final query = sortedKeys
        .map(
          (key) =>
              '${Uri.encodeComponent(key)}=${Uri.encodeComponent(sanitized[key]!)}',
        )
        .join('&');
    final wRid = md5.convert(utf8.encode('$query$mixinKey')).toString();

    final signed = <String, String>{};
    for (final key in sortedKeys) {
      signed[key] = sanitized[key]!;
    }
    signed['w_rid'] = wRid;
    return signed;
  }

  Future<Map<String, dynamic>> getVideoInfo(
    String bvid, {
    CancelToken? cancelToken,
  }) async {
    final response = await _get(
      '$_baseUrl/x/web-interface/view',
      queryParameters: {'bvid': bvid},
      cancelToken: cancelToken,
    );
    final data = _extractData(response.data);
    return data;
  }

  /// 检查视频是否仍然可访问
  ///
  /// 返回 true = 可访问；false = 明确不存在；null = 未能确认。
  /// 不会抛出异常，网络错误等临时性问题返回 null，保留已有状态。
  Future<bool?> checkVideoExists(
    String bvid, {
    CancelToken? cancelToken,
  }) async {
    try {
      final response = await _get(
        '$_baseUrl/x/web-interface/view',
        queryParameters: {'bvid': bvid},
        cancelToken: cancelToken,
      );
      final body = _decodeJsonIfNeeded(response.data);
      if (body is Map && body['code'] == 0) return true;

      final code = body is Map ? (body['code'] ?? -1) : -1;
      if (code == -404 || code == 62002) return false;
      return null; // 临时问题：保留原状态
    } catch (e) {
      AppLogger.debug(_logTag, '检查视频 $bvid 状态失败（保持原状态）: $e');
      return null; // 网络错误不代表源可用或失效
    }
  }

  /// 批量检查视频是否存在（并发，带限制）
  ///
  /// 返回 `Map<String, bool?>`（bvid -> exists）。不会抛出异常。
  Future<Map<String, bool?>> batchCheckVideosExist(
    List<String> bvids, {
    int concurrency = 5,
  }) async {
    final results = <String, bool?>{};
    final semaphore = <Future<void>>[];
    int index = 0;

    Future<void> worker() async {
      while (true) {
        final i = index++;
        if (i >= bvids.length) break;
        results[bvids[i]] = await checkVideoExists(bvids[i]);
      }
    }

    for (int i = 0; i < concurrency.clamp(1, 5) && i < bvids.length; i++) {
      semaphore.add(worker());
    }
    await Future.wait(semaphore);
    return results;
  }

  Future<AudioStreamsData> getAudioStreams(
    String bvid, {
    int? cid,
    CancelToken? cancelToken,
  }) async {
    final elapsed = Stopwatch()..start();
    int resolvedCid;
    String title = '';

    if (cid != null) {
      resolvedCid = cid;
    } else {
      final videoInfo = await getVideoInfo(bvid, cancelToken: cancelToken);
      final c = videoInfo['cid'];
      if (c == null) {
        AppLogger.warn(_logTag, '获取音频流失败：视频 $bvid 缺少 cid');
        throw const DataException('无法获取 cid', 'MISSING_CID');
      }
      resolvedCid = c is int ? c : int.parse('$c');
      title = videoInfo['title']?.toString() ?? '';
    }

    final queryParameters = await _prepareWbiParams({
      'bvid': bvid,
      'cid': resolvedCid,
      'fnval': 16,
      'fnver': 0,
      'fourk': 1,
    }, cancelToken: cancelToken);

    final response = await _get(
      '$_baseUrl/x/player/wbi/playurl',
      cancelToken: cancelToken,
      budget: const Duration(seconds: 30) - elapsed.elapsed,
      queryParameters: queryParameters,
    );
    final data = _extractData(response.data);
    final dash = data['dash'];
    final dashAudio = dash is Map ? dash['audio'] : null;

    final streams = <AudioStreamInfo>[];
    if (dashAudio is List) {
      for (final audio in dashAudio.whereType<Map>()) {
        final primaryUrl = normalizeBilibiliUrl(
          (audio['baseUrl'] ?? audio['base_url'] ?? '').toString(),
        );
        final backups = _extractBackupUrls(
          audio['backupUrl'] ?? audio['backup_url'],
        );
        if (primaryUrl.isEmpty && backups.isEmpty) continue;

        final resolvedUrl = primaryUrl.isNotEmpty ? primaryUrl : backups.first;
        final resolvedBackups = primaryUrl.isNotEmpty
            ? backups
            : backups.skip(1).toList();

        streams.add(
          AudioStreamInfo(
            url: resolvedUrl,
            backupUrls: resolvedBackups,
            qualityId: _parseInt(audio['id']),
            size: _parseInt(audio['size']),
            codecs: audio['codecs']?.toString() ?? '',
          ),
        );
      }
    }

    // DASH 音频流为空时，兼容旧版非 DASH 的 durl 结构
    if (streams.isEmpty) {
      final durlList = data['durl'];
      if (durlList is List) {
        final fallbackQuality = _parseInt(data['quality']);
        final fallbackFormat = data['format']?.toString() ?? '';
        for (final entry in durlList.whereType<Map>()) {
          final primaryUrl = normalizeBilibiliUrl(
            (entry['url'] ?? '').toString(),
          );
          final backups = _extractBackupUrls(
            entry['backupUrl'] ?? entry['backup_url'],
          );
          if (primaryUrl.isEmpty && backups.isEmpty) continue;

          final resolvedUrl = primaryUrl.isNotEmpty ? primaryUrl : backups.first;
          final resolvedBackups = primaryUrl.isNotEmpty
              ? backups
              : backups.skip(1).toList();

          streams.add(
            AudioStreamInfo(
              url: resolvedUrl,
              backupUrls: resolvedBackups,
              qualityId: _parseInt(entry['quality'], fallbackQuality),
              size: _parseInt(entry['size']),
              codecs: entry['codecs']?.toString() ?? fallbackFormat,
            ),
          );
        }
      }
    }

    streams.sort((a, b) => b.qualityId.compareTo(a.qualityId));
    AppLogger.debug(
      _logTag,
      '获取音频流完成: bvid=$bvid, cid=$resolvedCid, streams=${streams.length}',
    );

    return AudioStreamsData(
      bvid: bvid,
      cid: resolvedCid,
      title: title,
      streams: streams,
    );
  }

  /// 获取视频的分P列表
  ///
  /// 调用 x/web-interface/view 获取 pages 数组
  /// 返回视频的全部分P信息，单P视频返回1个元素的列表
  Future<List<AudioPage>> getVideoPages(
    String bvid, {
    CancelToken? cancelToken,
  }) async {
    final videoInfo = await getVideoInfo(bvid, cancelToken: cancelToken);
    final pages = videoInfo['pages'] as List<dynamic>? ?? [];
    return pages.whereType<Map>().map((page) {
      final cid = page['cid'];
      final duration = page['duration'];
      return AudioPage(
        cid: cid is int ? cid : (int.tryParse('$cid') ?? 0),
        title: _cleanHtmlTags(page['part']?.toString() ?? ''),
        duration: parseBilibiliDuration(duration),
      );
    }).toList();
  }

  Future<List<Audio>> search({
    required String keyword,
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    final queryParameters = await _prepareWbiParams({
      'search_type': 'video',
      'keyword': keyword,
      'page': page,
      'page_size': pageSize,
    }, cancelToken: cancelToken);

    final response = await _get(
      '$_baseUrl/x/web-interface/wbi/search/type',
      cancelToken: cancelToken,
      queryParameters: queryParameters,
    );
    final data = _extractData(response.data);
    final result = data['result'] as List<dynamic>? ?? [];

    final audios = result
        .whereType<Map>()
        .where((item) => item['type'] == 'video' && item['bvid'] != null)
        .map((item) {
          return Audio.fromDto({
            'bvid': item['bvid'],
            'title': _cleanHtmlTags(item['title']?.toString() ?? ''),
            'author': item['author']?.toString() ?? '',
            'pic': normalizeBilibiliUrl(item['pic']?.toString() ?? ''),
            'duration': parseBilibiliDuration(item['duration']),
            'play': item['play'] ?? 0,
            'videos': item['videos'] ?? 1,
          });
        })
        .toList();

    AppLogger.debug(
      _logTag,
      '搜索视频完成: keyword=$keyword, page=$page, results=${audios.length}',
    );
    return audios;
  }

  Future<List<String>> getSearchSuggestions(
    String keyword, {
    CancelToken? cancelToken,
  }) async {
    final response = await _get(
      'https://s.search.bilibili.com/main/suggest',
      cancelToken: cancelToken,
      queryParameters: {'term': keyword},
    );
    final data = _decodeJsonIfNeeded(response.data);
    if (data is Map) {
      final result = data['result'];
      if (result is Map) {
        final tags = result['tag'];
        if (tags is List) {
          return tags
              .whereType<Map>()
              .map((t) => t['value']?.toString() ?? '')
              .where((v) => v.isNotEmpty)
              .toList();
        }
      }
    }
    return [];
  }

  Future<List<Recommendation>> getRecommendations({
    int page = 1,
    CancelToken? cancelToken,
  }) async {
    final response = await _get(
      '$_baseUrl/x/web-interface/popular',
      queryParameters: {'ps': 50, 'pn': page},
      cancelToken: cancelToken,
    );
    final data = _extractData(response.data);
    final list = data['list'] as List<dynamic>? ?? [];
    final items = list
        .whereType<Map>()
        .map((item) => _parseRecommendation(Map<String, dynamic>.from(item)))
        .toList();
    AppLogger.debug(_logTag, '获取热门推荐完成: page=$page, count=${items.length}');
    return items;
  }

  Future<List<Recommendation>> getRank({
    String type = 'music',
    CancelToken? cancelToken,
  }) async {
    const typeMap = {
      'music': 3,
      'hot': 0,
      'dance': 20,
      'game': 4,
      'knowledge': 36,
      'technology': 188,
      'life': 160,
    };
    final rid = typeMap[type] ?? 3;
    final response = await _get(
      '$_baseUrl/x/web-interface/ranking/v2',
      queryParameters: {'rid': rid},
      cancelToken: cancelToken,
    );
    final data = _extractData(response.data);
    final list = data['list'] as List<dynamic>? ?? [];
    final items = list
        .whereType<Map>()
        .map((item) => _parseRecommendation(Map<String, dynamic>.from(item)))
        .toList();
    AppLogger.debug(
      _logTag,
      '获取排行榜完成: type=$type, rid=$rid, count=${items.length}',
    );
    return items;
  }

  Future<List<Map<String, dynamic>>> getZones({
    CancelToken? cancelToken,
  }) async {
    final response = await _get(
      '$_baseUrl/x/web-interface/archive/zone',
      cancelToken: cancelToken,
    );
    final data = _extractListData(response.data);
    final zones = <Map<String, dynamic>>[];
    for (final category in data.whereType<Map>()) {
      final tid = category['tid'];
      final name = category['name'];
      final subCategories = category['list'];
      if (subCategories is List) {
        for (final subCat in subCategories.whereType<Map>()) {
          zones.add({
            'tid': subCat['tid'] ?? tid,
            'name': subCat['name'] ?? name,
            'parent_name': name,
          });
        }
      }
    }
    AppLogger.debug(_logTag, '获取分区列表完成: count=${zones.length}');
    return zones;
  }

  Future<List<Recommendation>> getByCategory(
    int tid, {
    bool newest = false,
    CancelToken? cancelToken,
  }) async {
    final response = await _get(
      '$_baseUrl/x/web-interface/newlist',
      queryParameters: {'rid': tid, 'type': newest ? 1 : 0},
      cancelToken: cancelToken,
    );
    final data = _extractData(response.data);
    final archives = data['archives'] as List<dynamic>? ?? [];
    final items = archives
        .whereType<Map>()
        .map((item) => _parseRecommendation(Map<String, dynamic>.from(item)))
        .toList();
    AppLogger.debug(
      _logTag,
      '获取分区视频完成: tid=$tid, newest=$newest, count=${items.length}',
    );
    return items;
  }

  Future<Map<String, dynamic>> getUploaderInfo(
    int mid, {
    CancelToken? cancelToken,
  }) async {
    final queryParameters = await _prepareWbiParams(
      {'mid': mid},
      cancelToken: cancelToken,
    );
    final response = await _get(
      '$_baseUrl/x/space/wbi/acc/info',
      queryParameters: queryParameters,
      cancelToken: cancelToken,
    );
    final data = _extractData(response.data);
    AppLogger.debug(_logTag, '获取 UP 主信息完成: mid=$mid');
    return data;
  }

  bool get _isWbiKeyValid {
    if (_wbiMixinKey == null || _wbiMixinKey!.isEmpty) return false;
    if (_hasInjectedWbiKey) return true;
    final fetchedAt = _wbiKeyFetchedAt;
    if (fetchedAt == null) return false;
    return _clock().difference(fetchedAt) < _wbiKeyTtl;
  }

  Future<Map<String, dynamic>> _prepareWbiParams(
    Map<String, dynamic> params, {
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw const TaskCanceledException();
    }
    final mixinKey = await _getWbiMixinKey();
    if (cancelToken?.isCancelled ?? false) {
      throw const TaskCanceledException();
    }
    if (mixinKey == null || mixinKey.isEmpty) {
      return params;
    }
    return signWbiParams(
      params,
      mixinKey,
      wts: _clock().millisecondsSinceEpoch ~/ 1000,
    );
  }

  Future<String?> _getWbiMixinKey() {
    if (_isWbiKeyValid) {
      return Future<String?>.value(_wbiMixinKey);
    }
    return _wbiKeyFuture ??= _fetchWbiMixinKey().whenComplete(() {
      _wbiKeyFuture = null;
    });
  }

  Future<String?> _fetchWbiMixinKey() async {
    try {
      final response = await _dio.get<dynamic>(
        '$_baseUrl/x/web-interface/nav',
        options: Options(
          headers: _buildHeaders(),
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );
      _captureBuvid3FromHeaders(response.headers);

      final body = _decodeJsonIfNeeded(response.data);
      if (body is Map) {
        final data = body['data'];
        if (data is Map) {
          final wbiImg = data['wbi_img'];
          if (wbiImg is Map) {
            final imgUrl = wbiImg['img_url']?.toString() ?? '';
            final subUrl = wbiImg['sub_url']?.toString() ?? '';
            if (imgUrl.isNotEmpty && subUrl.isNotEmpty) {
              final imgKey = extractWbiKeyFromUrl(imgUrl);
              final subKey = extractWbiKeyFromUrl(subUrl);
              final mixinKey = deriveWbiMixinKey(imgKey, subKey);
              if (mixinKey.isNotEmpty) {
                _wbiMixinKey = mixinKey;
                _wbiKeyFetchedAt = _clock();
                AppLogger.debug(_logTag, '获取并缓存 WBI mixin key 成功');
                if (_enableBuvid3 && (_buvid3 == null || _buvid3!.isEmpty)) {
                  await _ensureBuvid3();
                }
                return mixinKey;
              }
            }
          }
        }
      }
      AppLogger.warn(_logTag, 'WBI nav 响应缺少 wbi_img，降级为未签名请求');
    } catch (e) {
      AppLogger.warn(_logTag, '获取 WBI mixin key 失败，降级为未签名请求: $e');
    }
    return null;
  }

  Future<void> _ensureBuvid3() {
    if (!_enableBuvid3 || (_buvid3 != null && _buvid3!.isNotEmpty)) {
      return Future<void>.value();
    }
    final lastAttempt = _buvid3LastAttemptAt;
    if (lastAttempt != null &&
        _clock().difference(lastAttempt) < _buvid3RetryCooldown) {
      return Future<void>.value();
    }
    return _buvid3Future ??= _fetchBuvid3().whenComplete(() {
      _buvid3Future = null;
    });
  }

  Future<void> _fetchBuvid3() async {
    _buvid3LastAttemptAt = _clock();
    try {
      final response = await _dio.get<dynamic>(
        '$_baseUrl/x/frontend/finger/spi',
        options: Options(
          headers: bilibiliHeaders,
          sendTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 3),
        ),
      );
      _captureBuvid3FromHeaders(response.headers);
      if (_buvid3 != null && _buvid3!.isNotEmpty) return;

      final body = _decodeJsonIfNeeded(response.data);
      if (body is Map && body['code'] == 0 && body['data'] is Map) {
        final b3 = body['data']['b_3']?.toString().trim();
        if (b3 != null && b3.isNotEmpty) {
          _buvid3 = b3;
          AppLogger.debug(_logTag, '通过 finger/spi 获取 buvid3 成功');
        }
      }
    } catch (e) {
      AppLogger.debug(_logTag, '获取 buvid3 失败（忽略并继续）: $e');
    }
  }

  Map<String, String> _buildHeaders() {
    if (_buvid3 == null || _buvid3!.isEmpty) {
      return bilibiliHeaders;
    }
    return {
      ...bilibiliHeaders,
      'Cookie': 'buvid3=$_buvid3',
    };
  }

  void _captureBuvid3FromHeaders(Headers headers) {
    if (_buvid3 != null && _buvid3!.isNotEmpty) return;
    final cookies = headers['set-cookie'];
    if (cookies == null) return;
    for (final cookie in cookies) {
      final match = _buvid3CookiePattern.firstMatch(cookie);
      final value = match?.group(1)?.trim();
      if (value != null && value.isNotEmpty) {
        _buvid3 = value;
        AppLogger.debug(_logTag, '从响应头捕获 buvid3 成功');
        return;
      }
    }
  }

  Future<Response<dynamic>> _get(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    Duration budget = const Duration(seconds: 30),
  }) async {
    if (budget <= Duration.zero) throw NetworkException.timeout();
    final mergedHeaders = <String, dynamic>{
      ..._buildHeaders(),
      ...?options?.headers,
    };
    final response = await DioClient.get(
      _dio,
      url,
      queryParameters: queryParameters,
      headers: mergedHeaders,
      cancelToken: cancelToken,
      budget: budget,
    );
    _captureBuvid3FromHeaders(response.headers);
    return response;
  }

  dynamic _decodeJsonIfNeeded(dynamic raw) {
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      try {
        return jsonDecode(trimmed);
      } catch (e) {
        AppLogger.warn(_logTag, '解析 JSON 响应失败: $e');
        return null;
      }
    }
    return raw;
  }

  dynamic _extractRawData(dynamic responseBody) {
    final decoded = _decodeJsonIfNeeded(responseBody);
    if (decoded is! Map) {
      AppLogger.warn(_logTag, 'B站 API 响应格式异常: ${responseBody.runtimeType}');
      throw NetworkException.invalidResponse();
    }
    final code = decoded['code'];
    if (code != 0) {
      final msg = decoded['message'] ?? decoded['msg'] ?? '未知错误';
      final intCode = code is int ? code : (int.tryParse('$code') ?? -1);
      AppLogger.warn(_logTag, 'B站 API 错误: code=$intCode, message=$msg');
      throw BilibiliApiException(intCode, msg.toString());
    }
    return decoded['data'];
  }

  Map<String, dynamic> _extractData(dynamic responseBody) {
    final data = _extractRawData(responseBody);
    if (data == null) return {};
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    AppLogger.warn(_logTag, 'B站 API data 预期为 Map，实际为 ${data.runtimeType}');
    throw NetworkException.invalidResponse();
  }

  List<dynamic> _extractListData(dynamic responseBody) {
    final data = _extractRawData(responseBody);
    if (data == null) return [];
    if (data is List) return data;
    AppLogger.warn(_logTag, 'B站 API data 预期为 List，实际为 ${data.runtimeType}');
    throw NetworkException.invalidResponse();
  }

  List<String> _extractBackupUrls(dynamic raw) {
    if (raw is List) {
      return raw
          .whereType<String>()
          .map(normalizeBilibiliUrl)
          .where((u) => u.isNotEmpty)
          .toList();
    }
    if (raw is String && raw.isNotEmpty) {
      final normalized = normalizeBilibiliUrl(raw);
      return normalized.isNotEmpty ? [normalized] : const [];
    }
    return const [];
  }

  int _parseInt(dynamic value, [int fallback = 0]) {
    if (value is int) return value;
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  /// 清理 HTML 标签并解码 HTML 实体
  ///
  /// B站 API 返回的标题等字段可能包含 HTML 标签和实体编码
  /// （如 &amp; &lt; &#39; 等），需要清理后才能用于 UI 展示。
  String _cleanHtmlTags(String text) {
    var result = text.replaceAll(_htmlTagPattern, '');
    result = _decodeHtmlEntities(result);
    return result;
  }

  @visibleForTesting
  String decodeHtmlEntities(String text) => _decodeHtmlEntities(text);

  /// 解码常见 HTML 实体
  ///
  /// 处理 B站 API 返回数据中常见的 HTML 实体编码。
  /// 覆盖：命名实体（&lt; &gt; &quot; &nbsp; &apos; &amp;）
  /// 以及十进制/十六进制数字实体（&#39; &#x27; 等）。
  /// 注意：`&amp;` 必须在最后解码，避免对 `&amp;lt;` 等发生二次反转义。
  String _decodeHtmlEntities(String text) {
    return text
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&apos;', "'")
        .replaceAllMapped(_decimalEntityPattern, (m) {
          final cp = int.tryParse(m.group(1)!);
          if (cp == null || cp < 0 || cp > 0x10FFFF) {
            return m.group(0)!;
          }
          return String.fromCharCode(cp);
        })
        .replaceAllMapped(_hexEntityPattern, (m) {
          final cp = int.tryParse(m.group(1)!, radix: 16);
          if (cp == null || cp < 0 || cp > 0x10FFFF) {
            return m.group(0)!;
          }
          return String.fromCharCode(cp);
        })
        .replaceAll('&amp;', '&');
  }

  @visibleForTesting
  Recommendation parseRecommendation(Map<String, dynamic> item) =>
      _parseRecommendation(item);

  Recommendation _parseRecommendation(Map<String, dynamic> item) {
    final owner = item['owner'];
    final author = (owner is Map ? owner['name'] : null) ?? item['author'] ?? '';
    final stat = item['stat'];
    final play = (stat is Map ? stat['view'] : null) ?? item['play'] ?? 0;
    return Recommendation.fromDto({
      'bvid': item['bvid']?.toString() ?? '',
      'title': _cleanHtmlTags(item['title']?.toString() ?? ''),
      'author': author.toString(),
      'pic': normalizeBilibiliUrl((item['pic'] ?? item['cover'] ?? '').toString()),
      'duration': parseBilibiliDuration(item['duration']).toString(),
      'play': play,
    });
  }
}

class BilibiliApiException extends AppException {
  const BilibiliApiException(int code, String message) : super(message, code);

  @override
  int get code => super.code as int;

  @override
  String get userMessage {
    return switch (code) {
      -101 => 'B站账号未登录或已过期',
      -352 => '风控校验失败，请稍后重试',
      -400 => '请求参数错误',
      -403 => '访问被拒绝',
      -404 => '资源不存在',
      -412 => '请求频率过高，请稍后重试',
      _ => 'B站 API 错误 ($code): $message',
    };
  }

  @override
  String toString() => 'BilibiliApiException($code, "$message")';
}
