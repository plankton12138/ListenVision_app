import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/core/errors/exceptions.dart';
import 'package:listenvision/core/models/network_status.dart';
import 'package:listenvision/core/network/dio_client.dart';
import 'package:listenvision/core/network/network_status_provider.dart';
import 'package:listenvision/core/utils/error_handler.dart';
import 'package:listenvision/services/bilibili_api_service.dart';

class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.respond);
  final Future<ResponseBody> Function(RequestOptions) respond;
  int calls = 0;
  bool cancelled = false;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) {
    calls++;
    cancelFuture?.then((_) => cancelled = true);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Dio dio;
  setUp(() => dio = DioClient.create());
  tearDown(() => dio.close(force: true));

  test('临时 GET 失败只重试一次，业务错误响应不触发重试', () async {
    var attempt = 0;
    final adapter = FakeAdapter((options) async {
      if (attempt++ == 0) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        );
      }
      return ResponseBody.fromString(
        '{"code":-404,"message":"missing"}',
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });
    dio.httpClientAdapter = adapter;
    await DioClient.get(dio, 'https://example.com', retryDelay: Duration.zero);
    expect(adapter.calls, 2);
    await expectLater(
      BilibiliApiService(dio: dio).getVideoInfo('BVtest'),
      throwsA(isA<BilibiliApiException>()),
    );
    expect(adapter.calls, 3);
  });

  test('sendTimeout 触发一次重试并在重试成功时返回响应', () async {
    var attempt = 0;
    final adapter = FakeAdapter((options) async {
      if (attempt++ == 0) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.sendTimeout,
        );
      }
      return ResponseBody.fromString('ok', 200);
    });
    dio.httpClientAdapter = adapter;
    final response = await DioClient.get(
      dio,
      'https://example.com',
      retryDelay: Duration.zero,
    );
    expect(response.data, 'ok');
    expect(adapter.calls, 2);
  });

  test('403 和限流响应不自动重试，429 分类为 ServerException.rateLimited', () async {
    final forbiddenAdapter = FakeAdapter(
      (_) async => ResponseBody.fromString('', 403),
    );
    dio.httpClientAdapter = forbiddenAdapter;
    await expectLater(
      DioClient.get(dio, 'https://example.com'),
      throwsA(isA<DioException>()),
    );
    expect(forbiddenAdapter.calls, 1);

    final rateLimitAdapter = FakeAdapter(
      (_) async => ResponseBody.fromString('', 429),
    );
    dio.httpClientAdapter = rateLimitAdapter;
    await expectLater(
      DioClient.get(dio, 'https://example.com'),
      throwsA(
        isA<ServerException>()
            .having((e) => e.statusCode, 'statusCode', 429)
            .having((e) => e.code, 'code', 'RATE_LIMITED'),
      ),
    );
    expect(rateLimitAdapter.calls, 1);
  });

  test('整次请求预算耗尽会取消底层传输并返回超时错误', () async {
    final adapter = FakeAdapter((_) => Completer<ResponseBody>().future);
    dio.httpClientAdapter = adapter;
    await expectLater(
      DioClient.get(
        dio,
        'https://example.com',
        budget: const Duration(milliseconds: 30),
      ),
      throwsA(
        isA<NetworkException>().having(
          (error) => error.code,
          'code',
          'NETWORK_TIMEOUT',
        ),
      ),
    );
    expect(adapter.cancelled, isTrue);
    expect(adapter.calls, 1);
  });

  test('用户取消立即取消传输且不重试', () async {
    final started = Completer<void>();
    final adapter = FakeAdapter((_) {
      started.complete();
      return Completer<ResponseBody>().future;
    });
    dio.httpClientAdapter = adapter;
    final token = CancelToken();
    final result = DioClient.get(
      dio,
      'https://example.com',
      cancelToken: token,
    );
    final assertion = expectLater(
      result,
      throwsA(isA<TaskCanceledException>()),
    );
    await started.future;
    token.cancel();
    await assertion;
    expect(adapter.cancelled, isTrue);
    expect(adapter.calls, 1);
  });

  test('复用同一个 CancelToken 完成多次请求后仍可准确取消后续在途请求', () async {
    final sharedToken = CancelToken();
    dio.httpClientAdapter = FakeAdapter(
      (_) async => ResponseBody.fromString('ok', 200),
    );
    for (var i = 0; i < 5; i++) {
      await DioClient.get(
        dio,
        'https://example.com/$i',
        cancelToken: sharedToken,
      );
    }

    final started = Completer<void>();
    final blockingAdapter = FakeAdapter((_) {
      started.complete();
      return Completer<ResponseBody>().future;
    });
    dio.httpClientAdapter = blockingAdapter;
    final pending = DioClient.get(
      dio,
      'https://example.com/in-flight',
      cancelToken: sharedToken,
    );
    final assertion = expectLater(
      pending,
      throwsA(isA<TaskCanceledException>()),
    );
    await started.future;
    sharedToken.cancel('cleanup');
    await assertion;
    expect(blockingAdapter.cancelled, isTrue);
  });

  test('无法确认视频状态时返回 unknown 而非改为可用或失效', () async {
    dio.httpClientAdapter = FakeAdapter(
      (_) async => ResponseBody.fromString(
        '{"code":-412,"message":"temporary"}',
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      ),
    );
    expect(
      await BilibiliApiService(dio: dio).checkVideoExists('BVtest'),
      isNull,
    );
  });

  test('ErrorHandler 正确分类 SocketException、HTTP 429 与 invalidResponse', () {
    final reqOptions = RequestOptions(path: 'https://example.com');
    final unknownSocketError = DioException(
      requestOptions: reqOptions,
      type: DioExceptionType.unknown,
      error: const SocketException('Network is unreachable'),
    );
    final dio429 = DioException(
      requestOptions: reqOptions,
      type: DioExceptionType.badResponse,
      response: Response(requestOptions: reqOptions, statusCode: 429),
    );

    expect(ErrorHandler.isNetworkError(unknownSocketError), isTrue);
    expect(ErrorHandler.isRetryable(unknownSocketError), isTrue);

    expect(ErrorHandler.isRetryable(dio429), isTrue);
    expect(ErrorHandler.parseErrorMessage(dio429), '请求过于频繁，请稍后重试');
    expect(ErrorHandler.isRetryable(ServerException.rateLimited()), isTrue);

    expect(ErrorHandler.isRetryable(NetworkException.invalidResponse()), isFalse);
    expect(ErrorHandler.isRetryable(NetworkException.timeout()), isTrue);
    expect(ErrorHandler.isNetworkError(NetworkException.timeout()), isTrue);
  });

  test('NetworkStatusNotifier.mapConnectivityResults 正确处理空列表与混合列表', () {
    final empty = NetworkStatusNotifier.mapConnectivityResults(const []);
    expect(empty.isConnected, isFalse);
    expect(empty.connectionType, NetworkConnectionType.none);

    final noneOnly = NetworkStatusNotifier.mapConnectivityResults(const [
      ConnectivityResult.none,
    ]);
    expect(noneOnly.isConnected, isFalse);

    final mixedWifi = NetworkStatusNotifier.mapConnectivityResults(const [
      ConnectivityResult.none,
      ConnectivityResult.wifi,
    ]);
    expect(mixedWifi.isConnected, isTrue);
    expect(mixedWifi.connectionType, NetworkConnectionType.wifi);

    final mixedVpn = NetworkStatusNotifier.mapConnectivityResults(const [
      ConnectivityResult.vpn,
      ConnectivityResult.none,
    ]);
    expect(mixedVpn.isConnected, isTrue);
    expect(mixedVpn.connectionType, NetworkConnectionType.vpn);

    final ethernetPriority = NetworkStatusNotifier.mapConnectivityResults(const [
      ConnectivityResult.mobile,
      ConnectivityResult.wifi,
      ConnectivityResult.ethernet,
    ]);
    expect(ethernetPriority.connectionType, NetworkConnectionType.ethernet);
  });
}
