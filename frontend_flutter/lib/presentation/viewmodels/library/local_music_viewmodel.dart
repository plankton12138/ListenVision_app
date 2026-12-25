import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/app_logger.dart';
import '../../../core/utils/blob_url.dart';
import '../../../data/repositories/local_music_repository.dart';
import '../../../data/repositories/repository_providers.dart';
import '../../../models/local_audio.dart';
import '../../../models/local_playable.dart';
import '../../../models/playable_audio.dart';
import '../../providers.dart' show queueViewModelProvider;
import '../player/metadata_viewmodel.dart';
import '../player/playback_viewmodel.dart';

part 'local_music_viewmodel.freezed.dart';
part 'local_music_viewmodel.g.dart';

/// 本地音乐状态
@freezed
abstract class LocalMusicState with _$LocalMusicState {
  const factory LocalMusicState.initial() = LocalMusicStateInitial;
  const factory LocalMusicState.loading() = LocalMusicStateLoading;
  const factory LocalMusicState.loaded({
    required List<LocalAudio> audios,
  }) = LocalMusicStateLoaded;
  const factory LocalMusicState.importing({
    required int current,
    required int total,
    required String currentFile,
  }) = LocalMusicStateImporting;
  const factory LocalMusicState.error({
    required String message,
  }) = LocalMusicStateError;
}

/// 本地音乐 ViewModel
///
/// 负责本地音乐歌单的管理和导入
@Riverpod(keepAlive: true)
class LocalMusicViewModel extends _$LocalMusicViewModel {
  LocalMusicRepository? _repository;
  MetadataViewModel? _metadataViewModel;
  final Map<String, String> _webBlobUrls = {};

  @override
  Future<LocalMusicState> build() async {
    _repository = ref.watch(localMusicRepositoryProvider);
    _metadataViewModel = ref.read(metadataViewModelProvider.notifier);

    ref.onDispose(() {
      for (final blobUrl in _webBlobUrls.values) {
        revokeBlobUrl(blobUrl);
      }
      _webBlobUrls.clear();
    });

    return await _loadPlaylist();
  }

  /// 加载本地音乐歌单
  Future<LocalMusicState> _loadPlaylist() async {
    try {
      final audios = await _repository!.getAllLocalMusic();
      return LocalMusicState.loaded(audios: audios);
    } catch (e) {
      AppLogger.error('LocalMusicViewModel', '加载歌单失败: $e');
      return LocalMusicState.error(message: e.toString());
    }
  }

  /// 刷新列表
  Future<void> refresh() async {
    if (!ref.mounted) return;
    state = const AsyncLoading();
    final next = await _loadPlaylist();
    if (!ref.mounted) return;
    state = AsyncData(next);
  }

  /// 注册并追踪 Web Blob URL（若同名已有旧 URL 则先释放）
  void _trackWebBlobUrl(String key, String blobUrl) {
    final previous = _webBlobUrls[key];
    if (previous != null && previous != blobUrl) {
      revokeBlobUrl(previous);
    }
    _webBlobUrls[key] = blobUrl;
  }

  /// 释放指定音频关联的 Web Blob URL
  void _revokeAudioBlobIfAny(LocalAudio? audio) {
    if (audio == null) return;
    final tracked = _webBlobUrls.remove(audio.filePath);
    if (tracked != null) {
      revokeBlobUrl(tracked);
    }
    final url = audio.url;
    if (url != null && url.startsWith('blob:') && url != tracked) {
      revokeBlobUrl(url);
    }
  }

  /// 导入音频文件
  ///
  /// 选择文件并提取元数据，保存到"本地音乐"歌单
  Future<void> importAudioFiles() async {
    try {
      // 选择文件
      const XTypeGroup audioType = XTypeGroup(
        label: 'audio',
        extensions: ['mp3', 'm4a', 'flac', 'wav', 'aac', 'ogg'],
      );

      final XFile? file = await openFile(acceptedTypeGroups: [audioType]);
      if (file == null || !ref.mounted) return;

      // Web：仅会话内播放，不写入数据库（避免刷新后遗留不可播放记录）
      if (kIsWeb) {
        final bytes = await file.readAsBytes();
        if (!ref.mounted) return;
        final blobUrl = createBlobUrl(bytes, mimeType: 'audio/mpeg');
        _trackWebBlobUrl(file.name, blobUrl);

        final metadata = _metadataViewModel!.extractFromPath(file.name);
        final playable = LocalPlayable(
          LocalAudio(
            filePath: file.name,
            url: blobUrl,
            title: metadata.title.isNotEmpty
                ? metadata.title
                : _getFileName(file.name),
            artist: metadata.artist.isNotEmpty ? metadata.artist : '未知艺术家',
            duration: 0,
            albumArt: metadata.cover,
          ),
        );

        await ref
            .read(queueViewModelProvider.notifier)
            .add(playable, playImmediately: true);
        if (!ref.mounted) return;

        final queueState = ref.read(queueViewModelProvider);
        final queueIndex = queueState.queue?.currentIndex ?? 0;
        final tracks = queueState.queue?.tracks;
        if (tracks != null && queueIndex >= 0 && queueIndex < tracks.length) {
          await ref
              .read(playbackViewModelProvider.notifier)
              .play(tracks[queueIndex], index: queueIndex);
        } else {
          await ref
              .read(playbackViewModelProvider.notifier)
              .play(playable, index: 0);
        }

        AppLogger.info('LocalMusicViewModel', 'Web 导入：已加入队列并播放: ${file.name}');
        return;
      }

      final filePath = file.path;

      // 检查文件是否已导入
      final isImported = await _repository!.isFileImported(filePath);
      if (!ref.mounted) return;
      if (isImported) {
        AppLogger.info('LocalMusicViewModel', '文件已导入: $filePath');
        state = AsyncData(LocalMusicState.error(message: '该文件已存在于本地音乐中'));
        return;
      }

      state = AsyncData(
        const LocalMusicState.importing(
          current: 1,
          total: 1,
          currentFile: '',
        ),
      );

      // 提取元数据
      final metadata = await _metadataViewModel!.extractFromFile(filePath);
      if (!ref.mounted) return;

      // 创建本地音频对象
      final localAudio = LocalAudio(
        filePath: filePath,
        title: metadata.title.isNotEmpty
            ? metadata.title
            : _getFileName(filePath),
        artist: metadata.artist.isNotEmpty ? metadata.artist : '未知艺术家',
        duration: metadata.duration ?? 0,
        albumArt: metadata.cover,
      );

      // 保存到数据库
      await _repository!.addLocalMusic(localAudio);
      if (!ref.mounted) return;

      // 刷新列表
      final next = await _loadPlaylist();
      if (!ref.mounted) return;
      state = AsyncData(next);

      AppLogger.info('LocalMusicViewModel', '导入成功: ${localAudio.title}');
    } catch (e) {
      AppLogger.error('LocalMusicViewModel', '导入失败: $e');
      if (!ref.mounted) return;
      state = AsyncData(LocalMusicState.error(message: e.toString()));
    }
  }

  /// 批量导入音频文件
  Future<void> importMultipleFiles() async {
    try {
      const XTypeGroup audioType = XTypeGroup(
        label: 'audio',
        extensions: ['mp3', 'm4a', 'flac', 'wav', 'aac', 'ogg'],
      );

      final List<XFile> files = await openFiles(
        acceptedTypeGroups: [audioType],
      );
      if (files.isEmpty || !ref.mounted) return;

      // Web：批量也只做会话内播放（依次加入队列）
      if (kIsWeb) {
        PlayableAudio? firstPlayable;
        for (final file in files) {
          final bytes = await file.readAsBytes();
          if (!ref.mounted) return;
          final blobUrl = createBlobUrl(bytes, mimeType: 'audio/mpeg');
          _trackWebBlobUrl(file.name, blobUrl);
          final metadata = _metadataViewModel!.extractFromPath(file.name);

          final playable = LocalPlayable(
            LocalAudio(
              filePath: file.name,
              url: blobUrl,
              title: metadata.title.isNotEmpty
                  ? metadata.title
                  : _getFileName(file.name),
              artist: metadata.artist.isNotEmpty ? metadata.artist : '未知艺术家',
              duration: 0,
              albumArt: metadata.cover,
            ),
          );

          firstPlayable ??= playable;
          await ref
              .read(queueViewModelProvider.notifier)
              .add(playable, playImmediately: false);
          if (!ref.mounted) return;
        }

        // 播放本批次第一首（按实际 ID 查找索引，避免重复去重导致索引越界）
        final queueState = ref.read(queueViewModelProvider);
        final tracks = queueState.queue?.tracks;
        if (tracks != null && tracks.isNotEmpty && firstPlayable != null) {
          final firstIndex = tracks.indexWhere(
            (t) => t.id == firstPlayable!.id,
          );
          if (firstIndex >= 0 && firstIndex < tracks.length) {
            await ref
                .read(playbackViewModelProvider.notifier)
                .play(tracks[firstIndex], index: firstIndex);
          }
        }

        AppLogger.info(
          'LocalMusicViewModel',
          'Web 批量导入：已加入队列 ${files.length} 首',
        );
        return;
      }

      int successCount = 0;
      int skipCount = 0;
      int failCount = 0;

      for (int i = 0; i < files.length; i++) {
        final file = files[i];
        final filePath = file.path;

        if (!ref.mounted) return;
        state = AsyncData(
          LocalMusicState.importing(
            current: i + 1,
            total: files.length,
            currentFile: file.name,
          ),
        );

        try {
          // 检查是否已导入
          final isImported = await _repository!.isFileImported(filePath);
          if (!ref.mounted) return;
          if (isImported) {
            skipCount++;
            continue;
          }

          // 提取元数据
          final metadata = await _metadataViewModel!.extractFromFile(filePath);
          if (!ref.mounted) return;

          // 创建并保存
          final localAudio = LocalAudio(
            filePath: filePath,
            title: metadata.title.isNotEmpty
                ? metadata.title
                : _getFileName(filePath),
            artist: metadata.artist.isNotEmpty ? metadata.artist : '未知艺术家',
            duration: metadata.duration ?? 0,
            albumArt: metadata.cover,
          );

          await _repository!.addLocalMusic(localAudio);
          if (!ref.mounted) return;
          successCount++;
        } catch (e) {
          AppLogger.error('LocalMusicViewModel', '导入文件失败: $filePath - $e');
          failCount++;
        }
      }

      if (!ref.mounted) return;
      final next = await _loadPlaylist();
      if (!ref.mounted) return;
      state = AsyncData(next);

      AppLogger.info(
        'LocalMusicViewModel',
        '批量导入完成: 成功 $successCount, 跳过 $skipCount, 失败 $failCount',
      );
    } catch (e) {
      AppLogger.error('LocalMusicViewModel', '批量导入失败: $e');
      if (!ref.mounted) return;
      state = AsyncData(LocalMusicState.error(message: e.toString()));
    }
  }

  /// 删除本地音乐（仅从歌单移除，不删除文件）
  Future<void> deleteLocalMusic(int id) async {
    try {
      final currentAudios = state.value?.maybeWhen(
        loaded: (audios) => audios,
        orElse: () => const <LocalAudio>[],
      );
      LocalAudio? removedAudio;
      if (currentAudios != null) {
        for (final audio in currentAudios) {
          if (audio.id == id) {
            removedAudio = audio;
            break;
          }
        }
      }

      final success = await _repository!.deleteLocalMusic(id);
      if (success) {
        _revokeAudioBlobIfAny(removedAudio);
      }
      if (success && ref.mounted) {
        final next = await _loadPlaylist();
        if (!ref.mounted) return;
        state = AsyncData(next);
      }
    } catch (e) {
      AppLogger.error('LocalMusicViewModel', '删除失败: $e');
    }
  }

  /// 批量删除本地音乐（单次刷新列表，释放 Web Blob URL）
  Future<int> batchDeleteLocalMusic(List<int> ids) async {
    final idsCopy = List<int>.from(ids);
    if (idsCopy.isEmpty) return 0;

    final currentAudios = state.value?.maybeWhen(
      loaded: (audios) => audios,
      orElse: () => const <LocalAudio>[],
    );
    final byId = <int, LocalAudio>{
      if (currentAudios != null)
        for (final audio in currentAudios)
          if (audio.id != null) audio.id!: audio,
    };

    int successCount = 0;
    for (final id in idsCopy) {
      try {
        final ok = await _repository!.deleteLocalMusic(id);
        if (ok) {
          _revokeAudioBlobIfAny(byId[id]);
          successCount++;
        }
      } catch (e) {
        AppLogger.error('LocalMusicViewModel', '批量删除失败 id=$id: $e');
      }
    }

    if (successCount > 0 && ref.mounted) {
      final next = await _loadPlaylist();
      if (!ref.mounted) return successCount;
      state = AsyncData(next);
    }

    return successCount;
  }

  /// 切换收藏状态
  Future<void> toggleFavorite(int id, bool isFavorite) async {
    try {
      final success = await _repository!.toggleFavorite(id, isFavorite);
      if (success && ref.mounted) {
        final next = await _loadPlaylist();
        if (!ref.mounted) return;
        state = AsyncData(next);
      }
    } catch (e) {
      AppLogger.error('LocalMusicViewModel', '切换收藏状态失败: $e');
    }
  }

  /// 从文件路径获取文件名（无扩展名）
  String _getFileName(String filePath) {
    final fileName = filePath.split(RegExp(r'[\\/]')).last;
    final lastDotIndex = fileName.lastIndexOf('.');
    if (lastDotIndex > 0) {
      return fileName.substring(0, lastDotIndex);
    }
    return fileName;
  }
}
