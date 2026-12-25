import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/app_logger.dart';
import '../../../data/repositories/repository_providers.dart';
import '../../../services/media_scanner_service.dart';

part 'scan_viewmodel.freezed.dart';
part 'scan_viewmodel.g.dart';

/// 媒体扫描服务 Provider（便于依赖注入与测试）
final mediaScannerServiceProvider = Provider.autoDispose<MediaScannerService>((
  ref,
) {
  final service = MediaScannerService(
    repository: ref.watch(localMusicRepositoryProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

@freezed
class ScanState with _$ScanState {
  const factory ScanState.idle() = _Idle;
  const factory ScanState.requestingPermission() = _RequestingPermission;
  const factory ScanState.scanning({
    required int current,
    required int total,
    required String currentFile,
  }) = _Scanning;
  const factory ScanState.completed({required ScanResult result}) = _Completed;
  const factory ScanState.error({required String message}) = _Error;
}

@riverpod
class ScanViewModel extends _$ScanViewModel {
  MediaScannerService? _scannerService;
  ScanCancelToken? _cancelToken;

  @override
  ScanState build() {
    _scannerService = ref.watch(mediaScannerServiceProvider);
    ref.onDispose(() {
      _cancelToken?.cancel();
      _cancelToken = null;
    });
    return const ScanState.idle();
  }

  Future<void> startScan({int minDurationSeconds = 10}) async {
    if (!ref.mounted) return;
    if (_scannerService == null) {
      state = const ScanState.error(message: '扫描服务未初始化');
      return;
    }

    AppLogger.info('ScanViewModel', '开始扫描，最小时长: ${minDurationSeconds}s');

    final hasPermission = await _scannerService!.hasPermission();
    if (!ref.mounted) return;
    if (!hasPermission) {
      state = const ScanState.requestingPermission();
      final granted = await _scannerService!.requestPermission();
      if (!ref.mounted) return;
      if (!granted) {
        state = const ScanState.error(message: '需要存储权限才能扫描本地音乐');
        return;
      }
    }

    _cancelToken?.cancel();
    final cancelToken = ScanCancelToken();
    _cancelToken = cancelToken;

    state = const ScanState.scanning(current: 0, total: 0, currentFile: '');

    try {
      final result = await _scannerService!.scanDeviceAudio(
        minDurationSeconds: minDurationSeconds,
        skipExisting: true,
        cancelToken: cancelToken,
        onProgress: (current, total, fileName) {
          if (!ref.mounted) return;
          state = ScanState.scanning(
            current: current,
            total: total,
            currentFile: fileName,
          );
        },
      );

      if (!ref.mounted) return;
      state = ScanState.completed(result: result);
      AppLogger.info('ScanViewModel', '扫描完成: ${result.summary}');
    } catch (e) {
      AppLogger.error('ScanViewModel', '扫描失败: $e');
      if (!ref.mounted) return;
      state = ScanState.error(message: '扫描失败: $e');
    } finally {
      if (identical(_cancelToken, cancelToken)) {
        _cancelToken = null;
      }
    }
  }

  void reset() {
    if (!ref.mounted) return;
    state = const ScanState.idle();
  }
}
