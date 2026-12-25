import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/core/errors/exceptions.dart';
import 'package:listenvision/core/network/dio_client.dart';
import 'package:listenvision/core/utils/error_handler.dart';
import 'package:listenvision/core/utils/image_helper.dart';
import 'package:listenvision/services/bilibili_api_service.dart';
import 'package:listenvision/services/bilibili_headers.dart';

class _RoutingAdapter implements HttpClientAdapter {
  _RoutingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(
  Object body, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
      ...?headers,
    },
  );
}

void main() {
  group('bilibili_headers 工具函数', () {
    test('normalizeBilibiliUrl 将协议相对地址和 http:// 升级为 https://', () {
      expect(
        normalizeBilibiliUrl('//i0.hdslb.com/bfs/archive/cover.jpg'),
        'https://i0.hdslb.com/bfs/archive/cover.jpg',
      );
      expect(
        normalizeBilibiliUrl('http://i0.hdslb.com/bfs/archive/cover.jpg'),
        'https://i0.hdslb.com/bfs/archive/cover.jpg',
      );
      expect(
        normalizeBilibiliUrl('HTTP://i0.hdslb.com/bfs/archive/cover.jpg'),
        'https://i0.hdslb.com/bfs/archive/cover.jpg',
      );
      expect(
        normalizeBilibiliUrl('https://i0.hdslb.com/bfs/archive/cover.jpg'),
        'https://i0.hdslb.com/bfs/archive/cover.jpg',
      );
      expect(normalizeBilibiliUrl(''), '');
      expect(normalizeBilibiliUrl('   '), '');
      expect(
        ImageHelper.convertToProxyUrl('http://i0.hdslb.com/bfs/a.jpg'),
        'https://i0.hdslb.com/bfs/a.jpg',
      );
      expect(
        ImageHelper.convertToProxyUrl('//i0.hdslb.com/bfs/a.jpg'),
        'https://i0.hdslb.com/bfs/a.jpg',
      );
    });

    test('parseBilibiliDuration 兼容 int、num、数字字符串、MM:SS、HH:MM:SS 及非法输入', () {
      expect(parseBilibiliDuration(245), 245);
      expect(parseBilibiliDuration(0), 0);
      expect(parseBilibiliDuration(-12), 0);
      expect(parseBilibiliDuration(245.9), 245);
      expect(parseBilibiliDuration(double.nan), 0);
      expect(parseBilibiliDuration(double.infinity), 0);
      expect(parseBilibiliDuration('245'), 245);
      expect(parseBilibiliDuration(' 180 '), 180);
      expect(parseBilibiliDuration('245.7'), 245);
      expect(parseBilibiliDuration('04:05'), 245);
      expect(parseBilibiliDuration('4:05'), 245);
      expect(parseBilibiliDuration('01:02:03'), 3723);
      expect(parseBilibiliDuration('2:00:00'), 7200);
      expect(parseBilibiliDuration(null), 0);
      expect(parseBilibiliDuration(''), 0);
      expect(parseBilibiliDuration('not-a-duration'), 0);
      expect(parseBilibiliDuration('1:2:3:4'), 0);
      expect(parseBilibiliDuration({'duration': 10}), 0);
      expect(parseBilibiliDuration([10]), 0);
    });
  });

  group('BilibiliApiService 解析与接口行为', () {
    late Dio dio;

    setUp(() => dio = DioClient.create());
    tearDown(() => dio.close(force: true));

    test('_decodeHtmlEntities 后置解码 &amp; 且防非法码点崩溃', () {
      final api = BilibiliApiService(dio: dio);
      expect(api.decodeHtmlEntities('&amp;lt;'), '&lt;');
      expect(api.decodeHtmlEntities('&amp;gt;&amp;#39;'), '&gt;&#39;');
      expect(api.decodeHtmlEntities('&amp;amp;'), '&amp;');
      expect(
        api.decodeHtmlEntities('&lt;tag&gt; &quot;a&quot;&nbsp;&apos;b&apos; &amp; c'),
        '<tag> "a" \'b\' & c',
      );
      expect(api.decodeHtmlEntities('&#39;&#x27;&#X41;&#128512;'), "''A😀");
      expect(api.decodeHtmlEntities('&#x110000;'), '&#x110000;');
      expect(
        api.decodeHtmlEntities('&#9999999999999999999999999;'),
        '&#9999999999999999999999999;',
      );
    });

    test('_parseRecommendation 支持 int 时长、http 封面升级和 HTML 实体清理', () {
      final api = BilibiliApiService(dio: dio);
      final rec = api.parseRecommendation({
        'bvid': 'BV1TEST0001',
        'title': '<em class="keyword">Song &amp;lt;Live&amp;gt;</em>',
        'owner': {'name': '测试UP主'},
        'pic': 'http://i0.hdslb.com/bfs/archive/pic.jpg',
        'duration': 245,
        'stat': {'view': 9876},
      });

      expect(rec.id, 'BV1TEST0001');
      expect(rec.title, 'Song &lt;Live&gt;');
      expect(rec.artist, '测试UP主');
      expect(rec.coverUrl, 'https://i0.hdslb.com/bfs/archive/pic.jpg');
      expect(rec.duration, '245');
      expect(rec.playCount, 9876);
    });

    test('getZones 正确解析列表型 data 且不发生类型转换崩溃', () async {
      dio.httpClientAdapter = _RoutingAdapter((options) async {
        expect(options.path, contains('/x/web-interface/archive/zone'));
        return _jsonResponse({
          'code': 0,
          'data': [
            {
              'tid': 3,
              'name': '音乐',
              'list': [
                {'tid': 28, 'name': '原创音乐'},
                {'tid': 31, 'name': '翻唱'},
              ],
            },
          ],
        });
      });

      final zones = await BilibiliApiService(dio: dio).getZones();
      expect(zones, [
        {'tid': 28, 'name': '原创音乐', 'parent_name': '音乐'},
        {'tid': 31, 'name': '翻唱', 'parent_name': '音乐'},
      ]);
    });

    test('getRank("music") 使用音乐分区 rid=3 并支持 int 时长', () async {
      final adapter = _RoutingAdapter((options) async {
        return _jsonResponse({
          'code': 0,
          'data': {
            'list': [
              {
                'bvid': 'BV1MUSIC01',
                'title': '音乐榜第一',
                'owner': {'name': '音乐人'},
                'pic': '//i0.hdslb.com/music.jpg',
                'duration': 210,
                'stat': {'view': 100000},
              },
            ],
          },
        });
      });
      dio.httpClientAdapter = adapter;

      final api = BilibiliApiService(dio: dio);
      final rank = await api.getRank(type: 'music');

      expect(adapter.requests.single.queryParameters['rid'], 3);
      expect(rank, hasLength(1));
      expect(rank.first.id, 'BV1MUSIC01');
      expect(rank.first.duration, '210');
      expect(rank.first.coverUrl, 'https://i0.hdslb.com/music.jpg');
    });

    test('getSearchSuggestions 支持纯文本 JSON 字符串与非 Map result', () async {
      dio.httpClientAdapter = _RoutingAdapter((options) async {
        final term = options.queryParameters['term'];
        if (term == 'empty') {
          return ResponseBody.fromString(
            '{"code":0,"result":[]}',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
            },
          );
        }
        return ResponseBody.fromString(
          '{"code":0,"result":{"tag":[{"value":"周杰伦"},{"value":"晴天"}]}}',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
          },
        );
      });

      final api = BilibiliApiService(dio: dio);
      expect(await api.getSearchSuggestions('周'), ['周杰伦', '晴天']);
      expect(await api.getSearchSuggestions('empty'), isEmpty);
    });

    test('getAudioStreams 按 qualityId 降序排序并规范化主/备用地址', () async {
      dio.httpClientAdapter = _RoutingAdapter((options) async {
        return _jsonResponse({
          'code': 0,
          'data': {
            'dash': {
              'audio': [
                {
                  'id': 30216,
                  'baseUrl': 'http://cdn1.bilivideo.com/low.m4s',
                  'backupUrl': ['//cdn2.bilivideo.com/low_bak.m4s'],
                  'size': 1000,
                  'codecs': 'mp4a.40.2',
                },
                {
                  'id': 30280,
                  'base_url': '//cdn1.bilivideo.com/high.m4s',
                  'backup_url': [
                    'http://cdn2.bilivideo.com/high_bak1.m4s',
                    'https://cdn3.bilivideo.com/high_bak2.m4s',
                  ],
                  'size': 3000,
                  'codecs': 'mp4a.40.2',
                },
                {
                  'id': 30232,
                  'baseUrl': 'https://cdn1.bilivideo.com/mid.m4s',
                  'size': 2000,
                  'codecs': 'mp4a.40.2',
                },
              ],
            },
          },
        });
      });

      final api = BilibiliApiService(dio: dio, wbiMixinKey: 'test_mixin_key');
      final result = await api.getAudioStreams('BV1AUDIO01', cid: 999);

      expect(result.streams.map((s) => s.qualityId).toList(), [
        30280,
        30232,
        30216,
      ]);
      final highest = result.streams.first;
      expect(highest.url, 'https://cdn1.bilivideo.com/high.m4s');
      expect(highest.backupUrls, [
        'https://cdn2.bilivideo.com/high_bak1.m4s',
        'https://cdn3.bilivideo.com/high_bak2.m4s',
      ]);
      expect(highest.allUrls, [
        'https://cdn1.bilivideo.com/high.m4s',
        'https://cdn2.bilivideo.com/high_bak1.m4s',
        'https://cdn3.bilivideo.com/high_bak2.m4s',
      ]);
      expect(
        result.streams.last.allUrls,
        [
          'https://cdn1.bilivideo.com/low.m4s',
          'https://cdn2.bilivideo.com/low_bak.m4s',
        ],
      );
    });

    test('getAudioStreams 在 dash.audio 为空时回退解析非 DASH 的 durl', () async {
      dio.httpClientAdapter = _RoutingAdapter((options) async {
        return _jsonResponse({
          'code': 0,
          'data': {
            'quality': 64,
            'format': 'mp4720',
            'dash': {'audio': []},
            'durl': [
              {
                'url': 'http://upos.bilivideo.com/fallback.mp4',
                'backup_url': ['//upos-bak.bilivideo.com/fallback.mp4'],
                'size': 4096,
              },
            ],
          },
        });
      });

      final api = BilibiliApiService(dio: dio, wbiMixinKey: 'test_mixin_key');
      final result = await api.getAudioStreams('BV1LEGACY', cid: 123);

      expect(result.streams, hasLength(1));
      expect(result.streams.first.url, 'https://upos.bilivideo.com/fallback.mp4');
      expect(
        result.streams.first.backupUrls,
        ['https://upos-bak.bilivideo.com/fallback.mp4'],
      );
      expect(result.streams.first.qualityId, 64);
      expect(result.streams.first.codecs, 'mp4720');
    });

    test('新增 CancelToken 参数在预取消时直接抛出 TaskCanceledException', () async {
      final adapter = _RoutingAdapter(
        (_) async => _jsonResponse({'code': 0, 'data': {}}),
      );
      dio.httpClientAdapter = adapter;
      final api = BilibiliApiService(dio: dio, wbiMixinKey: 'test_mixin_key');
      final canceled = CancelToken()..cancel('user');

      await expectLater(
        api.getRecommendations(cancelToken: canceled),
        throwsA(isA<TaskCanceledException>()),
      );
      await expectLater(
        api.getRank(cancelToken: canceled),
        throwsA(isA<TaskCanceledException>()),
      );
      await expectLater(
        api.getZones(cancelToken: canceled),
        throwsA(isA<TaskCanceledException>()),
      );
      await expectLater(
        api.getByCategory(3, cancelToken: canceled),
        throwsA(isA<TaskCanceledException>()),
      );
      await expectLater(
        api.getUploaderInfo(12345, cancelToken: canceled),
        throwsA(isA<TaskCanceledException>()),
      );
      expect(adapter.requests, isEmpty);
    });
  });

  group('WBI 签名与 buvid3', () {
    late Dio dio;

    setUp(() => dio = DioClient.create());
    tearDown(() => dio.close(force: true));

    test('deriveWbiMixinKey 与 signWbiParams 符合 B 站 WBI 规范', () {
      final mixinKey = BilibiliApiService.deriveWbiMixinKey(
        '7cd084941338484aae1ad9425b84077c',
        '4932caff0ff746eab6f01bf08b70ac45',
      );
      expect(mixinKey, 'ea1db124af3c7062474693fa704f4ff8');

      final signed = BilibiliApiService.signWbiParams(
        {'foo': "114'!(5)*14", 'bar': 'hello world', 'baz': 123},
        mixinKey,
        wts: 1702204169,
      );

      expect(signed['foo'], '114514');
      expect(signed['wts'], '1702204169');
      final expectedQuery =
          'bar=hello%20world&baz=123&foo=114514&wts=1702204169';
      final expectedRid =
          md5.convert(utf8.encode('$expectedQuery$mixinKey')).toString();
      expect(signed['w_rid'], expectedRid);
    });

    test('自动请求 /nav 缓存 WBI key、按 TTL 过期刷新并携带 buvid3 签名 WBI 接口', () async {
      var now = DateTime.utc(2026, 12, 25, 10, 0, 0);
      var navCalls = 0;

      final adapter = _RoutingAdapter((options) async {
        if (options.path.contains('/x/web-interface/nav')) {
          navCalls++;
          return _jsonResponse(
            {
              'code': -101,
              'message': '账号未登录',
              'data': {
                'isLogin': false,
                'wbi_img': {
                  'img_url':
                      'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                  'sub_url':
                      'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
                },
              },
            },
            headers: {
              'set-cookie': ['buvid3=TEST-BUVID3-VALUE; Path=/; Domain=.bilibili.com'],
            },
          );
        }
        if (options.path.contains('/x/web-interface/wbi/search/type')) {
          return _jsonResponse({
            'code': 0,
            'data': {'result': []},
          });
        }
        if (options.path.contains('/x/space/wbi/acc/info')) {
          return _jsonResponse({
            'code': 0,
            'data': {'mid': 42, 'name': 'TestUP'},
          });
        }
        return _jsonResponse({
          'code': 0,
          'data': {
            'dash': {
              'audio': [
                {'id': 30280, 'baseUrl': 'https://cdn.example/a.m4s', 'size': 1},
              ],
            },
          },
        });
      });
      dio.httpClientAdapter = adapter;

      final api = BilibiliApiService(
        dio: dio,
        clock: () => now,
        wbiKeyTtl: const Duration(minutes: 30),
      );

      await api.getAudioStreams('BV1WBI', cid: 100);
      await api.search(keyword: '音乐');
      final uploader = await api.getUploaderInfo(42);
      expect(uploader['name'], 'TestUP');
      expect(navCalls, 1);

      // 超过 30 分钟 TTL 后应重新拉取 /nav
      now = now.add(const Duration(minutes: 31));
      await api.getUploaderInfo(42);
      expect(navCalls, 2);

      final wbiRequests = adapter.requests
          .where((r) => r.path.contains('/wbi/'))
          .toList();
      expect(wbiRequests, hasLength(4));
      for (final req in wbiRequests) {
        expect(req.queryParameters['wts'], isNotEmpty);
        expect(req.queryParameters['w_rid'], matches(RegExp(r'^[0-9a-f]{32}$')));
        expect(req.headers['Cookie'], 'buvid3=TEST-BUVID3-VALUE');
      }
    });

    test('/nav 失败时优雅降级为未签名请求继续执行', () async {
      final adapter = _RoutingAdapter((options) async {
        if (options.path.contains('/x/web-interface/nav')) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          );
        }
        return _jsonResponse({
          'code': 0,
          'data': {'mid': 7, 'name': 'OfflineFallback'},
        });
      });
      dio.httpClientAdapter = adapter;

      final api = BilibiliApiService(dio: dio);
      final info = await api.getUploaderInfo(7);
      expect(info['name'], 'OfflineFallback');

      final accReq = adapter.requests.firstWhere(
        (r) => r.path.contains('/x/space/wbi/acc/info'),
      );
      expect(accReq.queryParameters['mid'], 7);
      expect(accReq.queryParameters.containsKey('w_rid'), isFalse);
    });

    test('nav 无 set-cookie 时通过 finger/spi 获取 buvid3，spi 失败也不阻断主请求', () async {
      final spiSuccessAdapter = _RoutingAdapter((options) async {
        if (options.path.contains('/x/web-interface/nav')) {
          return _jsonResponse({
            'code': -101,
            'data': {
              'wbi_img': {
                'img_url':
                    'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url':
                    'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.path.contains('/x/frontend/finger/spi')) {
          return _jsonResponse({
            'code': 0,
            'data': {'b_3': 'SPI-BUVID3-123', 'b_4': 'SPI-BUVID4'},
          });
        }
        return _jsonResponse({
          'code': 0,
          'data': {'mid': 99, 'name': 'SpiOK'},
        });
      });
      dio.httpClientAdapter = spiSuccessAdapter;
      final api1 = BilibiliApiService(dio: dio);
      await api1.getUploaderInfo(99);
      final req1 = spiSuccessAdapter.requests.firstWhere(
        (r) => r.path.contains('/x/space/wbi/acc/info'),
      );
      expect(req1.headers['Cookie'], 'buvid3=SPI-BUVID3-123');

      final spiFailAdapter = _RoutingAdapter((options) async {
        if (options.path.contains('/x/web-interface/nav')) {
          return _jsonResponse({
            'code': -101,
            'data': {
              'wbi_img': {
                'img_url':
                    'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png',
                'sub_url':
                    'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png',
              },
            },
          });
        }
        if (options.path.contains('/x/frontend/finger/spi')) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.receiveTimeout,
          );
        }
        return _jsonResponse({
          'code': 0,
          'data': {'mid': 100, 'name': 'SpiFailedButMainSucceeded'},
        });
      });
      dio.httpClientAdapter = spiFailAdapter;
      final api2 = BilibiliApiService(dio: dio);
      final info2 = await api2.getUploaderInfo(100);
      expect(info2['name'], 'SpiFailedButMainSucceeded');
    });
  });

  group('BilibiliApiException 与 ErrorHandler 映射', () {
    test('BilibiliApiException 继承 AppException 并提供完整 userMessage', () {
      const e101 = BilibiliApiException(-101, 'not logged in');
      const e352 = BilibiliApiException(-352, 'risk control');
      const e400 = BilibiliApiException(-400, 'bad request');
      const e403 = BilibiliApiException(-403, 'forbidden');
      const e404 = BilibiliApiException(-404, 'not found');
      const e412 = BilibiliApiException(-412, 'rate limited');
      const eOther = BilibiliApiException(62002, '稿件不可见');

      expect(e352, isA<AppException>());
      expect(e352.code, -352);
      expect(e101.userMessage, 'B站账号未登录或已过期');
      expect(e352.userMessage, '风控校验失败，请稍后重试');
      expect(e400.userMessage, '请求参数错误');
      expect(e403.userMessage, '访问被拒绝');
      expect(e404.userMessage, '资源不存在');
      expect(e412.userMessage, '请求频率过高，请稍后重试');
      expect(eOther.userMessage, 'B站 API 错误 (62002): 稿件不可见');

      expect(ErrorHandler.parseErrorMessage(e352), '风控校验失败，请稍后重试');
      expect(ErrorHandler.parseErrorMessage(e412), '请求频率过高，请稍后重试');
    });
  });
}
