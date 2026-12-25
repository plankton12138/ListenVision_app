import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:listenvision/core/storage/shared_storage_service.dart';
import 'package:listenvision/models/audio.dart';
import 'package:listenvision/models/local_audio.dart';
import 'package:listenvision/models/local_playable.dart';
import 'package:listenvision/models/online_playable.dart';
import 'package:listenvision/models/play_mode.dart';
import 'package:listenvision/models/play_queue.dart';
import 'package:listenvision/presentation/viewmodels/library/history_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/player/playback_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/player/queue_viewmodel.dart';
import 'package:listenvision/services/audio_player_service.dart';
import 'package:listenvision/services/background_audio_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubAudioService extends Mock implements AudioPlayerService {
  final played = <String>[];
  int stopCount = 0;
  String? current;

  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Stream<AudioPlaybackState> get playbackStateStream => const Stream.empty();
  @override
  Stream<void> get onPlayerComplete => const Stream.empty();
  @override
  Stream<String> get errorStream => const Stream.empty();
  @override
  Duration get position => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  Future<void> setVolume(double value) async {}
  @override
  Future<void> setPlaybackRate(double value) async {}
  @override
  Future<void> setUrlSource(
    String url, {
    Map<String, String>? httpHeaders,
  }) async {
    current = url;
  }

  @override
  Future<void> setSource(String filePath) async {
    current = filePath;
  }

  @override
  Future<void> play() async {
    if (current != null) played.add(current!);
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {
    current = null;
    stopCount++;
  }

  @override
  Future<bool> waitUntilSeekable({
    Duration timeout = const Duration(seconds: 3),
  }) async => true;
}

class _NoopHistory extends HistoryViewModel {
  @override
  Future<HistoryState> build() async => const HistoryState.loaded(history: []);
  @override
  Future<void> recordPlay({
    String? bvid,
    int? cid,
    String? localPath,
    String? title,
    String? artist,
    String? albumTitle,
    int? duration,
    String? coverUrl,
    String? streamUrl,
    int progress = 0,
    String? sourceType,
    String? sourceId,
  }) async {}
}

/// 播放队列顺序测试
///
/// 覆盖"正在播放的音乐显示在播放列表第一项"的队列排序规则：
/// 新增并立即播放的音频插入列表首位，普通添加仍追加到末尾。
OnlinePlayable _track(String id, String title) => OnlinePlayable.withProxyUrl(
  Audio(id: id, title: title, streamUrl: 'https://example.com/$id.m4s'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedStorageService.init();
  });

  /// 创建容器并写入初始队列
  Future<ProviderContainer> createContainer(
    List<OnlinePlayable> tracks, {
    int currentIndex = 0,
  }) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    // 等待 build() 中排队的恢复任务执行，避免覆盖测试初始状态
    container.read(queueViewModelProvider);
    await Future<void>.delayed(Duration.zero);

    container.read(queueViewModelProvider.notifier).state = QueueState(
      queue: PlayQueue(tracks: tracks, currentIndex: currentIndex),
    );
    return container;
  }

  List<String> trackIds(ProviderContainer container) => container
      .read(queueViewModelProvider)
      .queue!
      .tracks
      .map((playable) => playable.id)
      .toList();

  group('QueueViewModel 队列排序', () {
    test('新增并立即播放的音频应位于播放列表第一项', () async {
      final container = await createContainer([
        _track('a', '旧歌A'),
        _track('b', '旧歌B'),
      ], currentIndex: 1);

      await container
          .read(queueViewModelProvider.notifier)
          .add(_track('c', '新歌C'), playImmediately: true);

      expect(trackIds(container), ['c', 'a', 'b']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
    });

    test('立即播放已存在的音频时应移到播放列表第一项', () async {
      final container = await createContainer([
        _track('a', '旧歌A'),
        _track('b', '旧歌B'),
      ]);

      await container
          .read(queueViewModelProvider.notifier)
          .add(_track('b', '旧歌B'), playImmediately: true);

      expect(trackIds(container), ['b', 'a']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
    });

    test('普通添加仍追加到播放列表末尾且不改变当前索引', () async {
      final container = await createContainer([
        _track('a', '旧歌A'),
        _track('b', '旧歌B'),
      ], currentIndex: 0);

      await container
          .read(queueViewModelProvider.notifier)
          .add(_track('c', '新歌C'));

      expect(trackIds(container), ['a', 'b', 'c']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
    });

    test('批量添加并播放时整组保持原顺序置于列表首位', () async {
      final container = await createContainer([
        _track('a', '旧歌A'),
        _track('b', '旧歌B'),
      ], currentIndex: 1);

      await container.read(queueViewModelProvider.notifier).addAllAndPlayFirst([
        _track('c', '分P1'),
        _track('d', '分P2'),
      ]);

      expect(trackIds(container), ['c', 'd', 'a', 'b']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
    });

    test('批量添加并播放时去除已存在的重复项', () async {
      final container = await createContainer([
        _track('a', '旧歌A'),
        _track('b', '旧歌B'),
      ]);

      await container.read(queueViewModelProvider.notifier).addAllAndPlayFirst([
        _track('b', '旧歌B'),
        _track('c', '分P1'),
        _track('c', '分P1'),
      ]);

      expect(trackIds(container), ['b', 'c', 'a']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
    });
  });

  group('QueueViewModel 边界条件与状态同步', () {
    test('空队列或 queue == null 时 previousIndex 与 nextIndex 安全返回 -1', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(queueViewModelProvider);
      await Future<void>.delayed(Duration.zero);

      final notifier = container.read(queueViewModelProvider.notifier);
      expect(notifier.previousIndex, -1);
      expect(notifier.nextIndex, -1);
      expect(notifier.hasPrevious, isFalse);
      expect(notifier.hasNext, isFalse);
    });

    test('insertNext 对当前正在播放的曲目执行时保持原位且索引不越界', () async {
      final container = await createContainer([
        _track('a', 'A'),
        _track('b', 'B'),
      ], currentIndex: 1);

      final notifier = container.read(queueViewModelProvider.notifier);
      await notifier.insertNext(_track('b', 'B'));

      expect(trackIds(container), ['a', 'b']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 1);
    });

    test('insertNext 移动当前曲目之前或之后的曲目时正确维护 currentIndex', () async {
      final container = await createContainer([
        _track('a', 'A'),
        _track('b', 'B'),
        _track('c', 'C'),
      ], currentIndex: 1);

      final notifier = container.read(queueViewModelProvider.notifier);
      // 将前面的 A 插到当前 B 的下一首 -> [b, a, c], currentIndex 应前移为 0
      await notifier.insertNext(_track('a', 'A'));
      expect(trackIds(container), ['b', 'a', 'c']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);

      // 将后面的 C 插到当前 B 的下一首 -> [b, c, a], currentIndex 仍为 0
      await notifier.insertNext(_track('c', 'C'));
      expect(trackIds(container), ['b', 'c', 'a']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
    });

    test('removeAt 移除当前播放项及前项时与 PlaybackViewModel 保持同步', () async {
      final audio = _StubAudioService();
      final bg = BackgroundAudioService(enabled: false);
      final container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(audio),
          historyViewModelProvider.overrideWith(_NoopHistory.new),
          backgroundAudioServiceProvider.overrideWithValue(bg),
        ],
      );
      addTearDown(() {
        container.dispose();
        bg.dispose();
      });

      await container.read(historyViewModelProvider.future);
      container.read(queueViewModelProvider);
      final queueNotifier = container.read(queueViewModelProvider.notifier);
      final playbackNotifier = container.read(playbackViewModelProvider.notifier);
      final ready = Completer<void>();
      playbackNotifier.onInitialized(ready.complete);
      await ready.future;
      await Future<void>.delayed(Duration.zero);

      final tracks = [_track('a', 'A'), _track('b', 'B'), _track('c', 'C')];
      await queueNotifier.setQueue(tracks, initialIndex: 1);
      await playbackNotifier.play(tracks[1], index: 1);
      expect(container.read(playbackViewModelProvider).currentIndex, 1);

      // 移除前项 index 0 -> currentIndex 应同步前移到 0
      await queueNotifier.removeAt(0);
      expect(trackIds(container), ['b', 'c']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
      expect(container.read(playbackViewModelProvider).currentIndex, 0);

      // 移除正在播放的 index 0 -> 自动切到下一首 C
      await queueNotifier.removeAt(0);
      expect(trackIds(container), ['c']);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
      expect(container.read(playbackViewModelProvider).title, 'C');
      expect(audio.played.last, 'https://example.com/c.m4s');

      // 移除最后一首 -> 队列清空并停止播放
      await queueNotifier.removeAt(0);
      expect(container.read(queueViewModelProvider).queue, isNull);
      expect(audio.stopCount, 1);
      expect(container.read(playbackViewModelProvider).currentPlayable, isNull);
    });

    test('removeLocalAudio 移除当前曲目之前的本地项时正确递减 currentIndex', () async {
      final container = await createContainer([], currentIndex: -1);
      final notifier = container.read(queueViewModelProvider.notifier);

      final local1 = LocalAudio(
        filePath: '/music/1.mp3',
        title: 'Local 1',
        artist: 'A',
        duration: 120,
      );
      final local2 = LocalAudio(
        filePath: '/music/2.mp3',
        title: 'Local 2',
        artist: 'B',
        duration: 120,
      );
      await notifier.setQueue([
        LocalPlayable(local1),
        LocalPlayable(local2),
        _track('online', 'Online'),
      ], initialIndex: 2);

      await notifier.removeLocalAudio('/music/1.mp3');
      expect(container.read(queueViewModelProvider).queue!.tracks.length, 2);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 1);
    });

    test('togglePlayMode、setPlayMode 与 setCurrentIndex 均持久化到存储', () async {
      final container1 = await createContainer([
        _track('a', 'A'),
        _track('b', 'B'),
        _track('c', 'C'),
      ], currentIndex: 0);

      final notifier1 = container1.read(queueViewModelProvider.notifier);
      notifier1.setCurrentIndex(2);
      notifier1.setPlayMode(PlayMode.shuffle);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 新建容器验证是否从 SharedStorageService 恢复了模式、索引和随机顺序
      final container2 = ProviderContainer();
      addTearDown(container2.dispose);
      final restored = Completer<void>();
      container2.read(queueViewModelProvider.notifier).onQueueRestored(() {
        if (!restored.isCompleted) restored.complete();
      });
      await restored.future;

      final restoredQueue = container2.read(queueViewModelProvider).queue;
      expect(restoredQueue, isNotNull);
      expect(restoredQueue!.currentIndex, 2);
      expect(restoredQueue.playMode, PlayMode.shuffle);
      expect(restoredQueue.shuffleOrder.length, 3);
      expect(restoredQueue.shuffleOrder.toSet(), {0, 1, 2});
    });

    test('初始化恢复完成前用户主动写入队列时，不被旧存储队列覆盖', () async {
      // 先在存储中写入旧队列
      final seed = await createContainer([_track('old', '旧歌')], currentIndex: 0);
      await seed.read(queueViewModelProvider.notifier).setQueue(
        [_track('old', '旧歌')],
        initialIndex: 0,
      );

      // 新容器在初始恢复微任务运行前立刻主动 setQueue
      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      final freshNotifier = fresh.read(queueViewModelProvider.notifier);
      await freshNotifier.setQueue([_track('new', '新歌')], initialIndex: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(trackIds(fresh), ['new']);
    });
  });
}
