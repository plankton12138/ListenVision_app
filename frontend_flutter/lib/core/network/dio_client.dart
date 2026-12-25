import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../errors/exceptions.dart';

final apiDioProvider = Provider<Dio>((ref) {
  final dio = DioClient.create();
  ref.onDispose(() => dio.close(force: true));
  return dio;
});

/// 统一客户端配置。下载单独使用较长的接收空闲超时，不继承 API 重试。
class DioClient {
  DioClient._();
  static final instance = DioClient._();
  static final Expando<Set<CancelToken>> _linkedTokens =
      Expando<Set<CancelToken>>('DioClient.linkedTokens');
  Dio? _dio;
  Dio get dio => _dio ??= create();

  static Dio create({bool download = false}) => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      sendTimeout: const Duration(seconds: 15),
      receiveTimeout: Duration(seconds: download ? 60 : 15),
    ),
  );

  /// 每次 API 交互共用一个截止时间和取消信号，包括重试及退避。
  static Future<Response<dynamic>> get(
    Dio dio,
    String url, {
    Map<String, dynamic>? queryParameters,
    Map<String, dynamic>? headers,
    CancelToken? cancelToken,
    Duration budget = const Duration(seconds: 30),
    Duration? retryDelay,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw const TaskCanceledException();
    }
    if (budget <= Duration.zero) {
      throw NetworkException.timeout();
    }

    final token = CancelToken();
    var timedOut = false;

    // 复用同一个 CancelToken 时只绑定一次转发监听，并在请求结束时移除子 token，
    // 防止长期复用的 CancelToken 持有大量已结束请求的 CancelToken。
    Set<CancelToken>? linkedSet;
    if (cancelToken != null) {
      linkedSet = _linkedTokens[cancelToken];
      if (linkedSet == null) {
        linkedSet = <CancelToken>{};
        _linkedTokens[cancelToken] = linkedSet;
        final activeTokens = linkedSet;
        unawaited(
          cancelToken.whenCancel.then((error) {
            for (final child in activeTokens.toList()) {
              if (!child.isCancelled) {
                child.cancel(error);
              }
            }
            activeTokens.clear();
          }),
        );
      }
      linkedSet.add(token);
    }

    final timer = Timer(budget, () {
      if (!token.isCancelled) {
        timedOut = true;
        token.cancel('API request deadline exceeded');
      }
    });
    try {
      for (var attempt = 0; ; attempt++) {
        try {
          return await dio.get<dynamic>(
            url,
            queryParameters: queryParameters,
            options: Options(headers: headers),
            cancelToken: token,
          );
        } on DioException catch (error) {
          final retryable = switch (error.type) {
            DioExceptionType.connectionError ||
            DioExceptionType.connectionTimeout ||
            DioExceptionType.sendTimeout ||
            DioExceptionType.receiveTimeout => true,
            DioExceptionType.unknown => error.error is SocketException,
            DioExceptionType.badResponse => const [
              502,
              503,
              504,
            ].contains(error.response?.statusCode),
            _ => false,
          };
          if (attempt != 0 || !retryable || token.isCancelled) rethrow;
          await _waitForRetry(
            retryDelay ?? Duration(milliseconds: 500 + Random().nextInt(501)),
            token,
          );
          if (token.isCancelled) throw token.cancelError!;
        }
      }
    } on DioException catch (error) {
      if (timedOut) throw NetworkException.timeout();
      switch (error.type) {
        case DioExceptionType.cancel:
          throw const TaskCanceledException();
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.sendTimeout:
          throw NetworkException.timeout();
        case DioExceptionType.connectionError:
          throw NetworkException.noConnection();
        case DioExceptionType.unknown:
          if (error.error is SocketException) {
            throw NetworkException.noConnection();
          }
          rethrow;
        case DioExceptionType.badResponse:
          if (error.response?.statusCode == 429) {
            throw ServerException.rateLimited();
          }
          rethrow;
        default:
          rethrow;
      }
    } finally {
      linkedSet?.remove(token);
      timer.cancel();
    }
  }

  static Future<void> _waitForRetry(Duration delay, CancelToken token) {
    if (delay <= Duration.zero || token.isCancelled) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    final retryTimer = Timer(delay, () {
      if (!completer.isCompleted) completer.complete();
    });
    unawaited(
      token.whenCancel.then((_) {
        retryTimer.cancel();
        if (!completer.isCompleted) completer.complete();
      }),
    );
    return completer.future;
  }

  void close() {
    _dio?.close(force: true);
    _dio = null;
  }
}
