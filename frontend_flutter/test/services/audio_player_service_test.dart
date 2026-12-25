import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:mocktail/mocktail.dart';
import 'package:listenvision/services/audio_player_service.dart';

class MockMediaPlayer extends Mock implements Player {}

class EmptyPlayerStreams extends Mock implements PlayerStream {
  final positionController = StreamController<Duration>.broadcast();
  final durationController = StreamController<Duration>.broadcast();
  final completedController = StreamController<bool>.broadcast();
  final playingController = StreamController<bool>.broadcast();
  final errorController = StreamController<String>.broadcast();

  @override
  Stream<Duration> get position => positionController.stream;
  @override
  Stream<Duration> get duration => durationController.stream;
  @override
  Stream<bool> get completed => completedController.stream;
  @override
  Stream<bool> get playing => playingController.stream;
  @override
  Stream<String> get error => errorController.stream;

  void close() {
    positionController.close();
    durationController.close();
    completedController.close();
    playingController.close();
    errorController.close();
  }
}

void main() {
  setUpAll(() => registerFallbackValue(Media('https://example.com/test.m4a')));
  group('准备音源与状态流', () {
    late MockMediaPlayer player;
    late EmptyPlayerStreams streams;
    late AudioPlayerService service;
    setUp(() {
      player = MockMediaPlayer();
      streams = EmptyPlayerStreams();
      when(() => player.stream).thenReturn(streams);
      when(() => player.open(any(), play: false)).thenAnswer((_) async {});
      when(() => player.open(any())).thenAnswer((_) async {});
      when(() => player.stop()).thenAnswer((_) async {
        streams.playingController.add(false);
      });
      when(() => player.dispose()).thenAnswer((_) async {
        streams.close();
      });
      service = AudioPlayerService(player: player);
    });
    tearDown(() => service.dispose());

    test('准备本地音源明确禁用自动播放', () async {
      await service.setSource('/music/test.m4a');
      verify(() => player.open(any(), play: false)).called(1);
    });

    test('准备在线音源禁用自动播放并保留请求头', () async {
      await service.setUrlSource(
        'https://example.com/test.m4a',
        httpHeaders: {'Referer': 'https://www.bilibili.com/'},
      );
      final media =
          verify(() => player.open(captureAny(), play: false)).captured.single
              as Media;
      expect(media.httpHeaders?['Referer'], 'https://www.bilibili.com/');
    });

    test('errorStream 透传底层播放器错误', () async {
      final errors = <String>[];
      final sub = service.errorStream.listen(errors.add);
      addTearDown(sub.cancel);

      streams.errorController.add('mpv: HTTP 403 Forbidden');
      await Future<void>.delayed(Duration.zero);

      expect(errors, ['mpv: HTTP 403 Forbidden']);
    });

    test('stop() 清除缓存时间并准确发出 idle 而非 paused', () async {
      await service.playFile('/music/song.m4a');
      streams.positionController.add(const Duration(seconds: 42));
      streams.durationController.add(const Duration(minutes: 3));
      streams.playingController.add(true);
      await Future<void>.delayed(Duration.zero);
      expect(service.position, const Duration(seconds: 42));
      expect(service.duration, const Duration(minutes: 3));

      final states = <AudioPlaybackState>[];
      final sub = service.playbackStateStream.listen(states.add);
      addTearDown(sub.cancel);

      await service.stop();
      await Future<void>.delayed(Duration.zero);

      expect(service.position, Duration.zero);
      expect(service.duration, isNull);
      expect(service.isIdle, isTrue);
      expect(states, [AudioPlaybackState.idle]);
    });

    test('playFile 切歌前重置缓存的 position 与 duration', () async {
      await service.playFile('/music/a.m4a');
      streams.positionController.add(const Duration(seconds: 25));
      streams.durationController.add(const Duration(minutes: 4));
      await Future<void>.delayed(Duration.zero);

      await service.playFile('/music/b.m4a');
      expect(service.position, Duration.zero);
      expect(service.duration, isNull);
    });

    test('waitUntilSeekable 通过 duration 流事件驱动就绪', () async {
      await service.setSource('/music/a.m4a');
      final waiting = service.waitUntilSeekable(
        timeout: const Duration(seconds: 1),
      );
      streams.durationController.add(const Duration(minutes: 2));
      expect(await waiting, isTrue);
      expect(service.isReady, isTrue);
    });

    test('waitUntilSeekable 超时时返回 false', () async {
      await service.setSource('/music/a.m4a');
      final ready = await service.waitUntilSeekable(
        timeout: const Duration(milliseconds: 20),
      );
      expect(ready, isFalse);
    });
  });

  group('AudioPlayerService 错误分类测试', () {
    test('classifyError 应正确识别平台错误', () {
      expect(
        classifyError(
          'PlatformException(WindowsAudioError, Failed to set source)',
        ),
        AudioPlayerErrorType.platformError,
      );
      expect(
        classifyError(Exception('windowsaudioerror: something went wrong')),
        AudioPlayerErrorType.platformError,
      );
      expect(
        classifyError('media_kit player error'),
        AudioPlayerErrorType.platformError,
      );
    });

    test('classifyError 应优先识别带 mpv/media_kit 前缀的网络、文件和格式错误', () {
      expect(
        classifyError('mpv: HTTP 403 Forbidden'),
        AudioPlayerErrorType.networkError,
      );
      expect(
        classifyError('media_kit: socket timeout'),
        AudioPlayerErrorType.networkError,
      );
      expect(
        classifyError('mpv: ENOENT no such file or directory'),
        AudioPlayerErrorType.fileNotFound,
      );
      expect(
        classifyError('media_kit: unsupported audio format'),
        AudioPlayerErrorType.formatNotSupported,
      );
    });

    test('classifyError 应正确识别网络错误', () {
      expect(
        classifyError('SocketException: Connection failed'),
        AudioPlayerErrorType.networkError,
      );
      expect(
        classifyError('NetworkException: timeout'),
        AudioPlayerErrorType.networkError,
      );
      expect(
        classifyError('Connection refused'),
        AudioPlayerErrorType.networkError,
      );
      expect(
        classifyError('HTTP 403 Forbidden'),
        AudioPlayerErrorType.networkError,
      );
    });

    test('classifyError 应正确识别文件不存在错误', () {
      expect(
        classifyError('FileSystemException: File not found'),
        AudioPlayerErrorType.fileNotFound,
      );
      expect(
        classifyError('ENOENT: no such file or directory'),
        AudioPlayerErrorType.fileNotFound,
      );
      expect(
        classifyError('Could not find file at path'),
        AudioPlayerErrorType.fileNotFound,
      );
    });

    test('classifyError 应正确识别格式不支持错误', () {
      expect(
        classifyError('FormatException: unsupported codec'),
        AudioPlayerErrorType.formatNotSupported,
      );
      expect(
        classifyError('Invalid audio format'),
        AudioPlayerErrorType.formatNotSupported,
      );
    });

    test('classifyError 应正确识别源加载失败错误', () {
      expect(
        classifyError('Failed to load source'),
        AudioPlayerErrorType.sourceLoadFailed,
      );
      expect(
        classifyError('Source load failed'),
        AudioPlayerErrorType.sourceLoadFailed,
      );
      expect(
        classifyError('Failed to open media'),
        AudioPlayerErrorType.sourceLoadFailed,
      );
    });

    test('classifyError 对未知错误应返回 unknown', () {
      expect(
        classifyError('Some random error message'),
        AudioPlayerErrorType.unknown,
      );
      expect(
        classifyError(Exception('Unexpected issue')),
        AudioPlayerErrorType.unknown,
      );
    });

    test('getUserFriendlyMessage 应返回可读消息', () {
      expect(
        getUserFriendlyMessage(AudioPlayerErrorType.networkError),
        contains('网络'),
      );
      expect(
        getUserFriendlyMessage(AudioPlayerErrorType.fileNotFound),
        contains('文件'),
      );
      expect(
        getUserFriendlyMessage(AudioPlayerErrorType.platformError),
        contains('播放器'),
      );
      expect(
        getUserFriendlyMessage(AudioPlayerErrorType.formatNotSupported),
        contains('格式'),
      );
      expect(
        getUserFriendlyMessage(AudioPlayerErrorType.sourceLoadFailed),
        contains('加载'),
      );
      expect(
        getUserFriendlyMessage(AudioPlayerErrorType.unknown),
        contains('失败'),
      );
    });
  });
}
