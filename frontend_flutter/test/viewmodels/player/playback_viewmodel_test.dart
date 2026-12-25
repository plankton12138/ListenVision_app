import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:listenvision/core/constants/storage_constants.dart';
import 'package:listenvision/core/storage/shared_storage_service.dart';
import 'package:listenvision/core/utils/playback_state_validator.dart';
import 'package:listenvision/models/audio.dart';
import 'package:listenvision/models/local_audio.dart';
import 'package:listenvision/models/local_playable.dart';
import 'package:listenvision/models/online_playable.dart';
import 'package:listenvision/models/play_mode.dart';
import 'package:listenvision/presentation/viewmodels/library/history_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/player/playback_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/player/queue_viewmodel.dart';
import 'package:listenvision/services/audio_player_service.dart';
import 'package:listenvision/services/background_audio_service.dart';
import 'package:listenvision/services/bilibili_api_service.dart';

class _FakeAudioPlayerService extends Mock implements AudioPlayerService {
  final positionController = StreamController<Duration>.broadcast();
  final durationController = StreamController<Duration?>.broadcast();
  final stateController = StreamController<AudioPlaybackState>.broadcast();
  final completeController = StreamController<void>.broadcast();
  final errorController = StreamController<String>.broadcast();

  final openedUrls = <String>[];
  final playedUrls = <String>[];
  final seekedPositions = <Duration>[];
  double lastVolume = 1.0;
  double lastRate = 1.0;
  bool seekable = true;
  bool ready = false;
  int stopCount = 0;
  String? currentUrl;

  @override
  Stream<Duration> get positionStream => positionController.stream;
  @override
  Stream<Duration?> get durationStream => durationController.stream;
  @override
  Stream<AudioPlaybackState> get playbackStateStream => stateController.stream;
  @override
  Stream<void> get onPlayerComplete => completeController.stream;
  @override
  Stream<String> get errorStream => errorController.stream;
  @override
  Duration get position => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  bool get isReady => ready;

  @override
  Future<void> setVolume(double value) async {
    lastVolume = value;
  }

  @override
  Future<void> setPlaybackRate(double value) async {
    lastRate = value;
  }

  @override
  Future<void> setSource(String filePath) async {
    openedUrls.add(filePath);
    currentUrl = filePath;
  }

  @override
  Future<void> setUrlSource(
    String url, {
    Map<String, String>? httpHeaders,
  }) async {
    openedUrls.add(url);
    currentUrl = url;
  }

  @override
  Future<void> play() async {
    if (currentUrl != null) {
      playedUrls.add(currentUrl!);
    }
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> stop() async {
    stopCount++;
    currentUrl = null;
  }

  @override
  Future<void> seek(Duration position) async {
    seekedPositions.add(position);
  }

  @override
  Future<bool> waitUntilSeekable({
    Duration timeout = const Duration(seconds: 3),
  }) async => seekable;

  void close() {
    positionController.close();
    durationController.close();
    stateController.close();
    completeController.close();
    errorController.close();
  }
}

class _FakeBilibiliApiService extends BilibiliApiService {
  int fetchCount = 0;
  final List<String> fetchedBvids = [];

  @override
  Future<AudioStreamsData> getAudioStreams(
    String bvid, {
    int? cid,
    CancelToken? cancelToken,
  }) async {
    fetchCount++;
    fetchedBvids.add(bvid);
    final futureDeadline =
        DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
        1000;
    return AudioStreamsData(
      bvid: bvid,
      cid: cid ?? 1,
      title: bvid,
      streams: [
        AudioStreamInfo(
          url: 'https://cdn.example.com/$bvid/v$fetchCount.m4s?deadline=$futureDeadline',
          qualityId: 30280,
          size: 1024,
          codecs: 'mp4a',
          backupUrls: [
            'https://backup.example.com/$bvid/v$fetchCount.m4s?deadline=$futureDeadline',
          ],
        ),
      ],
    );
  }
}

class _NoopHistoryViewModel extends HistoryViewModel {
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

OnlinePlayable _onlineTrack(String id, {String? streamUrl}) => OnlinePlayable(
  Audio(
    id: id,
    title: 'Title-$id',
    artist: 'Artist-$id',
    streamUrl: streamUrl ?? 'https://example.com/$id.m4s',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlaybackViewModel 真实播放控制与模式测试', () {
    late _FakeAudioPlayerService audio;
    late _FakeBilibiliApiService api;
    late BackgroundAudioService background;
    late ProviderContainer container;
    late PlaybackViewModel vm;
    late QueueViewModel queueVm;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await SharedStorageService.init();

      audio = _FakeAudioPlayerService();
      api = _FakeBilibiliApiService();
      background = BackgroundAudioService(enabled: false);
      container = ProviderContainer(
        overrides: [
          audioPlayerServiceProvider.overrideWithValue(audio),
          bilibiliApiServiceProvider.overrideWithValue(api),
          historyViewModelProvider.overrideWith(_NoopHistoryViewModel.new),
          backgroundAudioServiceProvider.overrideWithValue(background),
        ],
      );
      await container.read(historyViewModelProvider.future);
      // 等待 QueueViewModel 和 PlaybackViewModel 初始化完成
      container.read(queueViewModelProvider);
      queueVm = container.read(queueViewModelProvider.notifier);
      vm = container.read(playbackViewModelProvider.notifier);
      final ready = Completer<void>();
      vm.onInitialized(ready.complete);
      await ready.future;
      await Future<void>.delayed(Duration.zero);
    });

    tearDown(() {
      container.dispose();
      audio.close();
      background.dispose();
    });

    test('PlayMode.sequence 播完最后一首时停止自动切歌，不回绕到第 0 首', () async {
      final tracks = [_onlineTrack('A'), _onlineTrack('B')];
      await queueVm.setQueue(tracks, initialIndex: 0);
      queueVm.setPlayMode(PlayMode.sequence);

      await vm.play(tracks[0], index: 0);
      expect(container.read(playbackViewModelProvider).currentIndex, 0);

      // 第 1 首播完 -> 自动切到第 2 首
      audio.completeController.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(playbackViewModelProvider).currentIndex, 1);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 1);

      // 最后一首播完 -> 顺序模式应停止，不得回绕到第 0 首
      audio.completeController.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final finalState = container.read(playbackViewModelProvider);
      expect(finalState.currentIndex, 1);
      expect(finalState.isCompleted, isTrue);
      expect(finalState.isPlaying, isFalse);
      expect(audio.playedUrls, [
        'https://example.com/A.m4s',
        'https://example.com/B.m4s',
      ]);
    });

    test('PlayMode.loopAll 播完最后一首时自动回绕到第 0 首', () async {
      final tracks = [_onlineTrack('A'), _onlineTrack('B')];
      await queueVm.setQueue(tracks, initialIndex: 1);
      queueVm.setPlayMode(PlayMode.loopAll);

      await vm.play(tracks[1], index: 1);
      audio.completeController.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(container.read(playbackViewModelProvider).currentIndex, 0);
      expect(container.read(queueViewModelProvider).queue!.currentIndex, 0);
      expect(audio.playedUrls.last, 'https://example.com/A.m4s');
    });

    test('PlayMode.loopOne 播完当前曲目时单曲循环重播', () async {
      final tracks = [_onlineTrack('A'), _onlineTrack('B')];
      await queueVm.setQueue(tracks, initialIndex: 0);
      queueVm.setPlayMode(PlayMode.loopOne);

      await vm.play(tracks[0], index: 0);
      audio.completeController.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(container.read(playbackViewModelProvider).currentIndex, 0);
      expect(audio.playedUrls, [
        'https://example.com/A.m4s',
        'https://example.com/A.m4s',
      ]);
    });

    test('PlayMode.shuffle 按 shuffleOrder 播放并在 next/previous 间保持一致', () async {
      final tracks = [
        _onlineTrack('T0'),
        _onlineTrack('T1'),
        _onlineTrack('T2'),
        _onlineTrack('T3'),
      ];
      await queueVm.setQueue(tracks, initialIndex: 0);
      queueVm.setPlayMode(PlayMode.shuffle);

      final order = container.read(queueViewModelProvider).queue!.shuffleOrder;
      expect(order.length, 4);
      expect(order.toSet(), {0, 1, 2, 3});
      expect(order.first, 0);

      await vm.play(tracks[0], index: 0);

      // 连续自动切歌 3 次应严格遵循 shuffleOrder 且不重复
      final visited = <int>[0];
      for (var i = 0; i < 3; i++) {
        audio.completeController.add(null);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        visited.add(container.read(playbackViewModelProvider).currentIndex);
      }
      expect(visited, order);

      // 手动 previous() 应沿着 shuffleOrder 退回到倒数第二首
      await vm.previous();
      expect(container.read(playbackViewModelProvider).currentIndex, order[2]);

      // 手动 next() 应重新前进到 order[3]
      await vm.next();
      expect(container.read(playbackViewModelProvider).currentIndex, order[3]);
    });

    test('在线音频遇到异步 403 流错误时自动刷新流地址重试一次，二次失败则上报错误不死循环', () async {
      final expiredLike = _onlineTrack('BV403');
      await vm.play(expiredLike, index: 0);
      expect(api.fetchCount, 0);

      // 第一次 403 -> 自动调用 API 刷新流地址并重播
      audio.errorController.add('mpv: HTTP 403 Forbidden');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(api.fetchCount, 1);
      expect(api.fetchedBvids, ['BV403']);
      expect(audio.playedUrls.last, contains('cdn.example.com/BV403/v1.m4s'));
      expect(container.read(playbackViewModelProvider).errorMessage, isNull);

      // 第二次 403 -> 不再无限重试，直接暴露网络错误提示
      audio.errorController.add('mpv: HTTP 403 Forbidden');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(api.fetchCount, 1);
      final state = container.read(playbackViewModelProvider);
      expect(state.isPlaying, isFalse);
      expect(state.errorMessage, contains('网络'));
    });

    test('已过期或即将过期的 Bilibili deadline URL 忽略缓存并重新拉取流地址', () async {
      final expiredSec =
          DateTime.now().subtract(const Duration(minutes: 5)).millisecondsSinceEpoch ~/
          1000;
      final expiredTrack = _onlineTrack(
        'BVexpired',
        streamUrl: 'https://old.bilivideo.com/audio.m4s?deadline=$expiredSec',
      );

      await vm.play(expiredTrack, index: 0);
      expect(api.fetchCount, 1);
      expect(audio.openedUrls.single, contains('cdn.example.com/BVexpired/v1.m4s'));

      // 未过期（2小时后）的 URL 应直接复用，不额外请求 API
      final validSec =
          DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
          1000;
      final validTrack = _onlineTrack(
        'BVvalid',
        streamUrl: 'https://fresh.bilivideo.com/audio.m4s?deadline=$validSec',
      );
      await vm.play(validTrack, index: 1);
      expect(api.fetchCount, 1);
      expect(audio.openedUrls.last, validTrack.url);
    });

    test('prepareCurrentFromQueue 传递正确 currentIndex，且仅在 seek 成功时更新 position', () async {
      final tracks = [_onlineTrack('A'), _onlineTrack('B')];
      await queueVm.setQueue(tracks, initialIndex: 1);
      await queueVm.savePosition(75);

      // waitUntilSeekable 返回 false 时，position 保持 Duration.zero
      audio.seekable = false;
      await vm.prepareCurrentFromQueue();
      var state = container.read(playbackViewModelProvider);
      expect(state.currentIndex, 1);
      expect(state.position, Duration.zero);
      expect(audio.seekedPositions, isEmpty);

      // waitUntilSeekable 返回 true 时，seek 成功并设置 position
      audio.seekable = true;
      await vm.prepareCurrentFromQueue();
      state = container.read(playbackViewModelProvider);
      expect(state.currentIndex, 1);
      expect(state.position, const Duration(seconds: 75));
      expect(audio.seekedPositions, [const Duration(seconds: 75)]);
    });

    test('setVolume 与 setSpeed 正确限幅并持久化到存储', () async {
      await vm.setVolume(1.5);
      await vm.setSpeed(0.2);

      final state = container.read(playbackViewModelProvider);
      expect(state.volume, 1.0);
      expect(state.speed, 0.5);
      expect(audio.lastVolume, 1.0);
      expect(audio.lastRate, 0.5);
      expect(
        SharedStorageService.instance.getDouble(StorageKeys.playbackVolume),
        1.0,
      );
      expect(
        SharedStorageService.instance.getDouble(StorageKeys.playbackSpeed),
        0.5,
      );
    });
  });

  /// PlaybackStateValidator 状态验证测试
  group('PlaybackStateValidator 测试', () {
    test('应检测到 isPlaying=true 且 currentPlayable=null 的不一致', () {
      // Arrange
      final state = PlaybackState(isPlaying: true, currentPlayable: null);

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, false);
      expect(result.issues, contains(contains('currentPlayable')));
    });

    test('应检测到 currentIndex>=0 且 currentPlayable=null 的不一致', () {
      // Arrange
      final state = PlaybackState(currentIndex: 0, currentPlayable: null);

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, false);
      expect(result.issues, contains(contains('currentPlayable')));
    });

    test('应检测到 isLoading 和 isPlaying 同时为 true', () {
      // Arrange
      final localAudio = LocalAudio(
        filePath: '/path/to/audio.mp3',
        title: '测试音频',
        artist: '测试艺术家',
        duration: 180,
      );
      final playable = LocalPlayable(localAudio);
      final state = PlaybackState(
        isLoading: true,
        isPlaying: true,
        currentPlayable: playable,
      );

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, false);
      expect(result.issues, contains(contains('isLoading')));
    });

    test('应检测到 isPlaying 和 isPaused 同时为 true', () {
      // Arrange
      final localAudio = LocalAudio(
        filePath: '/path/to/audio.mp3',
        title: '测试音频',
        artist: '测试艺术家',
        duration: 180,
      );
      final playable = LocalPlayable(localAudio);
      final state = PlaybackState(
        isPlaying: true,
        isPaused: true,
        currentPlayable: playable,
      );

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, false);
      expect(result.issues, contains(contains('isPlaying')));
    });

    test('有效状态应通过验证', () {
      // Arrange
      final localAudio = LocalAudio(
        filePath: '/path/to/audio.mp3',
        title: '测试音频',
        artist: '测试艺术家',
        duration: 180,
      );
      final playable = LocalPlayable(localAudio);
      final state = PlaybackState(
        isPlaying: true,
        isPaused: false,
        isLoading: false,
        currentPlayable: playable,
        currentIndex: 0,
      );

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, true);
      expect(result.issues, isEmpty);
    });

    test('默认状态应通过验证', () {
      // Arrange
      const state = PlaybackState();

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, true);
      expect(result.issues, isEmpty);
    });

    test('repair 应重置无效的 currentIndex', () {
      // Arrange
      final state = PlaybackState(currentIndex: 5, currentPlayable: null);

      // Act
      final repaired = PlaybackStateValidator.repair(state);

      // Assert
      expect(repaired.currentIndex, -1);
    });

    test('repair 应修复 isPlaying=true 且 currentPlayable=null 的不一致', () {
      // Arrange
      final state = PlaybackState(isPlaying: true, currentPlayable: null);

      // Act
      final repaired = PlaybackStateValidator.repair(state);

      // Assert
      expect(repaired.isPlaying, false);
    });

    test('repair 应修复 isLoading 和 isPlaying 同时为 true', () {
      // Arrange
      final localAudio = LocalAudio(
        filePath: '/path/to/audio.mp3',
        title: '测试音频',
        artist: '测试艺术家',
        duration: 180,
      );
      final playable = LocalPlayable(localAudio);
      final state = PlaybackState(
        isLoading: true,
        isPlaying: true,
        currentPlayable: playable,
      );

      // Act
      final repaired = PlaybackStateValidator.repair(state);

      // Assert
      expect(repaired.isPlaying, false);
      expect(repaired.isLoading, true);
    });

    test('repair 应修复 isPlaying 和 isPaused 同时为 true', () {
      // Arrange
      final localAudio = LocalAudio(
        filePath: '/path/to/audio.mp3',
        title: '测试音频',
        artist: '测试艺术家',
        duration: 180,
      );
      final playable = LocalPlayable(localAudio);
      final state = PlaybackState(
        isPlaying: true,
        isPaused: true,
        currentPlayable: playable,
      );

      // Act
      final repaired = PlaybackStateValidator.repair(state);

      // Assert
      expect(repaired.isPlaying, true);
      expect(repaired.isPaused, false);
    });

    test('repair 应保持有效状态不变', () {
      // Arrange
      final localAudio = LocalAudio(
        filePath: '/path/to/audio.mp3',
        title: '测试音频',
        artist: '测试艺术家',
        duration: 180,
      );
      final playable = LocalPlayable(localAudio);
      final state = PlaybackState(
        isPlaying: true,
        currentPlayable: playable,
        currentIndex: 0,
        title: '测试标题',
      );

      // Act
      final repaired = PlaybackStateValidator.repair(state);

      // Assert
      expect(repaired.isPlaying, true);
      expect(repaired.currentPlayable, equals(playable));
      expect(repaired.currentIndex, 0);
      expect(repaired.title, '测试标题');
    });

    test('验证结果应包含所有发现的问题', () {
      // Arrange: 创建一个有多个问题的状态
      final state = PlaybackState(
        isPlaying: true,
        isPaused: true,
        isLoading: true,
        currentIndex: 0,
        currentPlayable: null,
      );

      // Act
      final result = PlaybackStateValidator.validate(state);

      // Assert
      expect(result.isValid, false);
      expect(result.issues.length, greaterThanOrEqualTo(3));
    });
  });
}