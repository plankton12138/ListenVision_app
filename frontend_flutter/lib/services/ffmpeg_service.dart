import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import '../core/errors/exceptions.dart';
import '../core/utils/app_logger.dart';

enum AudioOutputFormat {
  m4a('m4a'),
  mp3('mp3'),
  aac('aac');

  final String extension;
  const AudioOutputFormat(this.extension);
}

typedef AudioProcessStarter =
    Future<Process> Function(String command, List<String> args);

class FfmpegService {
  FfmpegService({
    AudioProcessStarter? startProcess,
    this.timeout = const Duration(minutes: 20),
    bool? supportsConversion,
  }) : _startProcess =
           startProcess ?? ((command, args) => Process.start(command, args)),
       supportsConversion =
           supportsConversion ??
           (!kIsWeb &&
               (Platform.isWindows || Platform.isLinux || Platform.isMacOS));
  final AudioProcessStarter _startProcess;
  final Duration timeout;
  final bool supportsConversion;
  Process? _process;
  bool _busy = false;
  bool _cancelled = false;

  Future<String> convert({
    required String inputPath,
    required AudioOutputFormat outputFormat,
    CancelToken? cancelToken,
  }) async {
    if (outputFormat == AudioOutputFormat.m4a) return inputPath;
    if (!supportsConversion) throw FfmpegException('此平台暂不支持格式转换');
    if (_busy) throw StateError('转换任务正在运行');

    final trimmedInput = inputPath.trim();
    if (trimmedInput.isEmpty) {
      throw FfmpegException('输入文件路径为空');
    }
    final resolvedInput = p.normalize(p.absolute(trimmedInput));
    if (!File(resolvedInput).existsSync()) {
      throw FfmpegException('输入文件不存在: $resolvedInput');
    }

    _busy = true;
    _cancelled = false;
    var finished = false;
    final requested = p.setExtension(resolvedInput, '.${outputFormat.extension}');
    var outputPath = requested;
    var suffix = 1;
    File? temp;
    Timer? timer;
    var timedOut = false;

    List<String> buildArgs(String targetPath, {required bool preserveCover}) {
      if (outputFormat == AudioOutputFormat.mp3) {
        return [
          '-nostdin',
          '-i',
          resolvedInput,
          '-map',
          '0:a',
          if (preserveCover) ...[
            '-map',
            '0:v?',
            '-c:v',
            'copy',
            '-id3v2_version',
            '3',
          ],
          '-codec:a',
          'libmp3lame',
          '-q:a',
          '2',
          '-y',
          targetPath,
        ];
      }
      return [
        '-nostdin',
        '-i',
        resolvedInput,
        '-map',
        '0:a',
        '-codec:a',
        'aac',
        '-b:a',
        '256k',
        '-y',
        targetPath,
      ];
    }

    Future<({int exitCode, String errorText})> runFfmpeg(
      List<String> args,
    ) async {
      _process = await _startProcess('ffmpeg', args);
      if (_cancelled || (cancelToken?.isCancelled ?? false)) {
        _process!.kill();
      }
      timer?.cancel();
      timedOut = false;
      timer = Timer(timeout, () {
        timedOut = true;
        _process?.kill();
      });
      // 始终消费两个管道，避免大输出阻塞子进程；允许非 UTF-8 字节防止 Windows GBK 输出导致解码崩溃。
      final stdoutDone = _process!.stdout.drain<void>();
      final errorText = StringBuffer();
      final stderrDone = _process!.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .forEach((text) {
            if (errorText.length < 8192) errorText.write(text);
          });
      final exitCode = await _process!.exitCode;
      await Future.wait([stdoutDone, stderrDone]);
      timer?.cancel();
      return (exitCode: exitCode, errorText: errorText.toString());
    }

    try {
      while (await File(outputPath).exists()) {
        outputPath =
            '${p.withoutExtension(requested)} (${suffix++}).${outputFormat.extension}';
      }
      temp = File(
        p.join(
          p.dirname(outputPath),
          '.${p.basenameWithoutExtension(outputPath)}.${DateTime.now().microsecondsSinceEpoch}.part.${outputFormat.extension}',
        ),
      );
      if (cancelToken?.isCancelled ?? false) {
        throw const TaskCanceledException();
      }
      unawaited(
        cancelToken?.whenCancel.then((_) async {
          if (!finished) await cancel();
        }),
      );

      final wantCover = outputFormat == AudioOutputFormat.mp3;
      var run = await runFfmpeg(
        buildArgs(temp.path, preserveCover: wantCover),
      );
      if (_cancelled || (cancelToken?.isCancelled ?? false)) {
        throw const TaskCanceledException();
      }
      if (timedOut) throw FfmpegException('格式转换超时');

      // 若 MP3 保留封面流失败（如封面编码与 ID3v2 copy 不兼容），回退到纯音频流再试一次
      if (wantCover &&
          (run.exitCode != 0 ||
              !await temp.exists() ||
              await temp.length() == 0)) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
        AppLogger.warn(
          'FfmpegService',
          'MP3 保留封面转换失败，回退纯音频转换: ${run.errorText}',
        );
        run = await runFfmpeg(buildArgs(temp.path, preserveCover: false));
        if (_cancelled || (cancelToken?.isCancelled ?? false)) {
          throw const TaskCanceledException();
        }
        if (timedOut) throw FfmpegException('格式转换超时');
      }

      if (run.exitCode != 0 ||
          !await temp.exists() ||
          await temp.length() == 0) {
        throw FfmpegException('格式转换失败: ${run.errorText}');
      }
      await temp.rename(outputPath);
      AppLogger.info('FfmpegService', '转换完成: $outputPath');
      return outputPath;
    } finally {
      finished = true;
      timer?.cancel();
      _process = null;
      _busy = false;
      if (temp != null) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (e) {
          AppLogger.warn('FfmpegService', '清理转换临时文件失败: $e');
        }
      }
    }
  }

  Future<void> cancel() async {
    _cancelled = true;
    _process?.kill();
  }

  Future<bool> isAvailable() async {
    if (!supportsConversion) return false;
    try {
      final result = await Process.run('ffmpeg', [
        '-version',
      ]).timeout(const Duration(seconds: 5));
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}

class FfmpegException implements Exception {
  final String message;
  FfmpegException(this.message);
  @override
  String toString() => message;
}
