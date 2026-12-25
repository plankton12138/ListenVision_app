import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../../../core/utils/app_logger.dart';
import '../../../core/utils/audio_metadata_helper.dart';
import '../../../data/repositories/local_music_repository.dart';
import '../../../models/local_audio.dart';
import 'media_scanner_platform.dart';

const _supportedExtensions = ['.mp3', '.flac', '.m4a', '.mp4', '.wav', '.ogg', '.wma'];

class WindowsMediaScanner implements MediaScannerPlatform {
  final LocalMusicRepository _repository;
  final AudioMetadataHelper _metadataHelper = AudioMetadataHelper();

  WindowsMediaScanner(this._repository);

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  String _normalizePathKey(String filePath) {
    final normalized = p.normalize(filePath);
    return Platform.isWindows
        ? normalized.replaceAll('/', '\\').toLowerCase()
        : normalized;
  }

  @override
  Future<ScanResult> scanDeviceAudio({
    int minDurationSeconds = 10,
    bool skipExisting = true,
    ScanCancelToken? cancelToken,
    void Function(int current, int total, String fileName)? onProgress,
    List<String>? scanDirs,
  }) async {
    AppLogger.info('WindowsMediaScanner', '开始扫描本地音频');

    final directories = scanDirs ?? await _getDefaultScanDirectories();
    if (directories.isEmpty) {
      AppLogger.warn('WindowsMediaScanner', '未找到可扫描的目录');
      return const ScanResult(
        addedCount: 0,
        skippedCount: 0,
        filteredCount: 0,
        addedAudios: [],
      );
    }

    final audioFiles = await _collectAudioFiles(directories, cancelToken);
    if (audioFiles.isEmpty) {
      AppLogger.info('WindowsMediaScanner', '未找到音频文件');
      return const ScanResult(
        addedCount: 0,
        skippedCount: 0,
        filteredCount: 0,
        addedAudios: [],
      );
    }

    AppLogger.info('WindowsMediaScanner', '找到 ${audioFiles.length} 个音频文件');

    // 预加载已有路径集合，避免 N+1 数据库查询
    final existingPaths = <String>{};
    if (skipExisting) {
      final existingAudios = await _repository.getAllLocalMusic();
      for (final audio in existingAudios) {
        existingPaths.add(_normalizePathKey(audio.filePath));
      }
    }

    final addedAudios = <LocalAudio>[];
    int skippedCount = 0;
    int filteredCount = 0;

    for (int i = 0; i < audioFiles.length; i++) {
      if (cancelToken?.isCancelled ?? false) {
        AppLogger.info('WindowsMediaScanner', '扫描已取消');
        break;
      }

      final filePath = audioFiles[i];
      final fileName = p.basename(filePath);
      onProgress?.call(i + 1, audioFiles.length, fileName);

      final pathKey = _normalizePathKey(filePath);
      if (skipExisting && existingPaths.contains(pathKey)) {
        skippedCount++;
        continue;
      }

      try {
        final localAudio = await _processAudioFile(filePath);
        if (minDurationSeconds > 0 &&
            localAudio.duration < minDurationSeconds) {
          filteredCount++;
          continue;
        }
        await _repository.addLocalMusic(localAudio);
        existingPaths.add(pathKey);
        addedAudios.add(localAudio);
        AppLogger.debug('WindowsMediaScanner', '添加: ${localAudio.title}');
      } catch (e) {
        AppLogger.warn('WindowsMediaScanner', '处理文件失败: $filePath - $e');
        skippedCount++;
      }
    }

    final result = ScanResult(
      addedCount: addedAudios.length,
      skippedCount: skippedCount,
      filteredCount: filteredCount,
      addedAudios: addedAudios,
    );

    AppLogger.info(
      'WindowsMediaScanner',
      '扫描完成: 新增 ${result.addedCount}, 跳过 ${result.skippedCount}, 过滤 ${result.filteredCount}',
    );

    return result;
  }

  Future<List<String>> _getDefaultScanDirectories() async {
    final directories = <String>[];

    if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        final downloadsDir = p.join(userProfile, 'Downloads', 'ListenVision');
        final musicDir = p.join(userProfile, 'Music');

        if (await Directory(downloadsDir).exists()) {
          directories.add(downloadsDir);
        }
        if (await Directory(musicDir).exists()) {
          directories.add(musicDir);
        }
      }

      const dMusic = r'D:\Music';
      if (await Directory(dMusic).exists()) {
        directories.add(dMusic);
      }
    } else {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        final downloadsDir = p.join(home, 'Downloads', 'ListenVision');
        final musicDir = p.join(home, 'Music');

        if (await Directory(downloadsDir).exists()) {
          directories.add(downloadsDir);
        }
        if (await Directory(musicDir).exists()) {
          directories.add(musicDir);
        }
      }
    }

    return directories;
  }

  Future<List<String>> _collectAudioFiles(
    List<String> directories,
    ScanCancelToken? cancelToken,
  ) async {
    final audioFiles = <String>[];
    final pendingDirs = <Directory>[
      for (final dirPath in directories) Directory(dirPath),
    ];
    final visitedDirs = <String>{};

    while (pendingDirs.isNotEmpty) {
      if (cancelToken?.isCancelled ?? false) break;

      final dir = pendingDirs.removeLast();
      final dirKey = _normalizePathKey(dir.path);
      if (!visitedDirs.add(dirKey)) continue;

      try {
        if (!await dir.exists()) continue;

        await for (final entity in dir.list(
          recursive: false,
          followLinks: false,
        )) {
          if (cancelToken?.isCancelled ?? false) break;
          if (entity is Directory) {
            pendingDirs.add(entity);
          } else if (entity is File) {
            final extension = p.extension(entity.path).toLowerCase();
            if (_supportedExtensions.contains(extension)) {
              audioFiles.add(entity.path);
            }
          }
        }
      } on PathAccessException catch (e) {
        AppLogger.warn('WindowsMediaScanner', '无权限访问目录，跳过: ${dir.path} - $e');
      } on FileSystemException catch (e) {
        AppLogger.warn('WindowsMediaScanner', '扫描目录失败，跳过: ${dir.path} - $e');
      } catch (e) {
        AppLogger.warn('WindowsMediaScanner', '扫描目录异常，跳过: ${dir.path} - $e');
      }
    }

    return audioFiles;
  }

  Future<LocalAudio> _processAudioFile(String filePath) async {
    String title = '';
    String artist = '未知艺术家';
    Uint8List? albumArt;
    int durationSec = 0;

    // 1. 尝试从 audio_metadata_reader 读取元数据
    try {
      final result = await _metadataHelper.readMetadataAsync(
        filePath: filePath,
        fetchCover: true,
      );
      title = result.title;
      artist = result.artist.isNotEmpty ? result.artist : '未知艺术家';
      albumArt = result.cover;
      durationSec = result.duration ?? 0;
      AppLogger.debug(
        'WindowsMediaScanner',
        '元数据读取: $filePath, durationSec: $durationSec',
      );
    } catch (e) {
      AppLogger.warn('WindowsMediaScanner', '读取元数据失败: $filePath - $e');
    }

    // 2. 后备方案：仅在元数据未能解析出时长时使用 media_kit，并始终在 finally 中释放 Player
    if (durationSec == 0) {
      Player? player;
      try {
        player = Player();
        await player.open(Media(filePath), play: false);
        var duration = player.state.duration;
        if (duration <= Duration.zero) {
          try {
            duration = await player.stream.duration
                .firstWhere((d) => d > Duration.zero)
                .timeout(const Duration(seconds: 2));
          } on TimeoutException {
            duration = player.state.duration;
          } on StateError {
            duration = player.state.duration;
          }
        }
        if (duration.inSeconds > 0) {
          durationSec = duration.inSeconds;
          AppLogger.debug(
            'WindowsMediaScanner',
            '从 media_kit 获取时长: ${durationSec}s',
          );
        }
      } catch (e) {
        AppLogger.warn('WindowsMediaScanner', 'media_kit 获取时长失败: $filePath - $e');
      } finally {
        await player?.dispose();
      }
    }

    // 3. 补充标题（如果元数据未读取到）
    if (title.isEmpty) {
      title = _extractFileName(filePath);
    }

    return LocalAudio(
      id: null,
      filePath: filePath,
      title: title,
      artist: artist,
      duration: durationSec,
      albumArt: albumArt,
      url: null,
      isFavorite: false,
    );
  }

  String _extractFileName(String filePath) {
    if (filePath.isEmpty) return '未知标题';
    final fileName = p.basenameWithoutExtension(filePath);
    return fileName.isEmpty ? '未知标题' : fileName;
  }

  @override
  void dispose() {
    AppLogger.debug('WindowsMediaScanner', '服务已释放');
  }
}
