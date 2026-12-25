import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import '../core/errors/exceptions.dart';
import '../core/network/dio_client.dart';
import '../core/utils/app_logger.dart';
import 'bilibili_api_service.dart';
import 'bilibili_headers.dart';
import 'ffmpeg_service.dart';
import 'metadata_writer.dart';
import 'resumable_download_service.dart';

class DownloadResult {
  final bool success;
  final String? filePath;
  final String? error;
  final String? warning;
  final int? fileSize;
  final String format;
  DownloadResult({
    required this.success,
    this.filePath,
    this.error,
    this.warning,
    this.fileSize,
    this.format = 'm4a',
  });
}

typedef DownloadMetadataWriter =
    Future<bool> Function(String path, AudioMetadata metadata);

class BilibiliDownloader {
  final BilibiliApiService _api;
  final Dio _dio;
  final bool _ownsDio;
  final FfmpegService _ffmpeg;
  final DownloadMetadataWriter _writeMetadata;
  BilibiliDownloader(
    this._api, {
    Dio? dio,
    FfmpegService? ffmpeg,
    DownloadMetadataWriter? writeMetadata,
  }) : _dio = dio ?? DioClient.create(download: true),
       _ownsDio = dio == null,
       _ffmpeg = ffmpeg ?? FfmpegService(),
       _writeMetadata =
           writeMetadata ??
           ((path, metadata) async => (await MetadataWriter.writeMetadata(
             filePath: path,
             metadata: metadata,
           )).success);

  Future<DownloadResult> download({
    required String bvid,
    int? cid,
    required String saveDir,
    required String fileName,
    String? albumTitle,
    AudioOutputFormat? format,
    String? tempPath,
    CancelToken? cancelToken,
    bool downloadCover = true,
    void Function(int percent, String stage)? onProgress,
  }) async {
    final token = cancelToken ?? CancelToken();
    void progress(int percent, String stage) {
      if (token.isCancelled) throw const TaskCanceledException();
      onProgress?.call(percent, stage);
    }

    final safeName = _sanitize(fileName);
    final source = File(
      tempPath ?? p.join(saveDir, '.$safeName.$bvid.${cid ?? 0}.part.m4a'),
    );
    final cover = File('${source.path}.jpg');
    final transfer = ResumableDownloadService(dio: _dio);
    String? converted;
    var published = false;
    try {
      progress(5, 'fetching_info');
      final info = await _api.getVideoInfo(bvid, cancelToken: token);
      final resolvedCid = cid ?? _parseInt(info['cid']);
      progress(10, 'fetching_audio');
      final streams = await _api.getAudioStreams(
        bvid,
        cid: resolvedCid,
        cancelToken: token,
      );
      if (streams.streams.isEmpty) throw StateError('无法获取音频流');
      final sorted = [...streams.streams]
        ..sort((a, b) => b.qualityId.compareTo(a.qualityId));
      progress(15, 'downloading_audio');

      // 按画质降序依次尝试主地址与备用地址，切换不同画质前清理残留片段防止字节错位
      Object? lastDownloadError;
      var downloaded = false;
      int? lastQualityId;
      for (final stream in sorted) {
        final urls = stream.allUrls.where((u) => u.isNotEmpty).toList();
        if (urls.isEmpty) continue;
        if (lastQualityId != null && lastQualityId != stream.qualityId) {
          await _safeDelete(source);
          await _safeDelete(File('${source.path}.json'));
        }
        lastQualityId = stream.qualityId;

        for (final url in urls) {
          if (token.isCancelled) throw const TaskCanceledException();
          try {
            await transfer.downloadFile(
              url: url,
              savePath: source.path,
              headers: bilibiliHeaders,
              cancelToken: token,
              onProgress: (received, total) => progress(
                total > 0
                    ? (15 + 50 * received / total).round().clamp(15, 65)
                    : 15,
                'downloading_audio',
              ),
            );
            downloaded = true;
            break;
          } catch (error) {
            if (token.isCancelled || error is TaskCanceledException) rethrow;
            lastDownloadError = error;
            AppLogger.warn(
              'BilibiliDownloader',
              '音频流下载失败，尝试备用流 (${Uri.tryParse(url)?.host ?? 'cdn'}): $error',
            );
          }
        }
        if (downloaded) break;
      }
      if (!downloaded) {
        throw lastDownloadError ?? StateError('所有音频流下载均失败');
      }

      // 元数据会改变字节布局，后续重试不得将该文件当作原始 Range 片段。
      await _safeDelete(File('${source.path}.json'));

      progress(70, 'downloading_cover');
      final coverUrl = info['pic'] ?? info['cover'];
      File? downloadedCover;
      if (downloadCover && coverUrl is String && coverUrl.isNotEmpty) {
        try {
          final response = await _dio.get<List<int>>(
            normalizeBilibiliUrl(coverUrl),
            options: Options(
              responseType: ResponseType.bytes,
              headers: bilibiliHeaders,
            ),
            cancelToken: token,
          );
          if (response.data != null && response.data!.isNotEmpty) {
            await cover.writeAsBytes(response.data!, flush: true);
            downloadedCover = cover;
          }
        } catch (error) {
          if (token.isCancelled) throw const TaskCanceledException();
          AppLogger.warn('BilibiliDownloader', '封面下载失败: $error');
        }
      }

      progress(80, 'writing_metadata');
      final owner = info['owner'];
      String? warning;
      final metadataWritten = await _writeMetadata(
        source.path,
        AudioMetadata(
          title: albumTitle != null
              ? fileName
              : info['title'] as String? ?? fileName,
          artist: owner is Map ? owner['name'] as String? ?? '未知艺术家' : '未知艺术家',
          album: albumTitle,
          coverFile: downloadedCover,
        ),
      );
      if (!metadataWritten) {
        warning = _appendWarning(warning, '元数据写入失败，已保留音频文件');
        AppLogger.warn('BilibiliDownloader', '元数据写入返回 false: ${source.path}');
      }

      var resultFormat = AudioOutputFormat.m4a;
      if (format != null && format != AudioOutputFormat.m4a) {
        progress(85, 'converting');
        try {
          converted = await _ffmpeg.convert(
            inputPath: source.path,
            outputFormat: format,
            cancelToken: token,
          );
          resultFormat = format;
        } catch (error) {
          if (token.isCancelled || error is TaskCanceledException) rethrow;
          warning = _appendWarning(warning, '格式转换失败，已保存 M4A');
          AppLogger.warn('BilibiliDownloader', '格式转换失败，已保存 M4A: $error');
        }
      }

      progress(95, 'processing_file');
      final candidate = File(converted ?? source.path);
      final extension = resultFormat.extension;
      final stem = '$safeName [$bvid${cid == null ? '' : '-$cid'}]';
      var target = p.join(saveDir, '$stem.$extension');
      var index = 1;
      while (await File(target).exists()) {
        target = p.join(saveDir, '$stem (${index++}).$extension');
      }
      if (token.isCancelled) throw const TaskCanceledException();
      final output = await _moveFile(candidate, target);
      if (token.isCancelled) {
        // 发布过程中取消：移回任务私有临时路径，保留可恢复的源文件。
        await _moveFile(output, candidate.path);
        throw const TaskCanceledException();
      }
      published = true;

      // 完成事件由 Repository 在提交数据库后发出。
      return DownloadResult(
        success: true,
        filePath: output.path,
        fileSize: await output.length(),
        format: extension,
        warning: warning,
      );
    } catch (error) {
      if (token.isCancelled || error is TaskCanceledException) {
        throw const TaskCanceledException();
      }
      return DownloadResult(success: false, error: error.toString());
    } finally {
      await _safeDelete(cover);
      if (converted != null) {
        await _safeDelete(File(converted));
      }
      // 独立调用（未由 DownloadRepository 管理 tempPath）且格式转换并发布成功后，清理中间源 m4a
      if (tempPath == null && published && converted != null) {
        await _safeDelete(source);
        await _safeDelete(File('${source.path}.json'));
      }
    }
  }

  int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  String _appendWarning(String? existing, String message) {
    if (existing == null || existing.isEmpty) return message;
    return '$existing；$message';
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      AppLogger.warn('BilibiliDownloader', '清理临时文件失败: ${file.path} - $e');
    }
  }

  /// 移动文件；跨挂载点/分区导致 rename 失败时回退为 copy + delete。
  Future<File> _moveFile(File source, String targetPath) async {
    try {
      return await source.rename(targetPath);
    } on FileSystemException {
      final copied = await source.copy(targetPath);
      await _safeDelete(source);
      return copied;
    }
  }

  String _sanitize(String text) {
    var value = text.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    if (value.length > 140) {
      value = value.substring(0, 140);
    }
    // 必须在截断之后再去除末尾点号和空格，避免截断后在 Windows 上形成非法文件名
    value = value.replaceAll(RegExp(r'[. ]+$'), '');
    if (value.isEmpty) value = 'audio';
    if (RegExp(
      r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$',
      caseSensitive: false,
    ).hasMatch(value)) {
      value = '_$value';
    }
    return value;
  }

  void dispose() {
    if (_ownsDio) _dio.close(force: true);
  }
}
