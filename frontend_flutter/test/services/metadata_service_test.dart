import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/core/utils/audio_metadata_helper.dart';
import 'package:listenvision/services/metadata_service.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  bool closed = false;
  final List<RequestOptions> requests = [];

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

void main() {
  group('MetadataService', () {
    late MetadataService service;

    setUp(() {
      service = MetadataService();
    });

    tearDown(() {
      service.dispose();
    });

    test('should create service with default values', () {
      expect(service.cacheSize, 0);
      expect(service.cacheBytes, 0);
    });

    test('should extract metadata from path', () {
      const filePath = 'C:/Music/Artist - Title.mp3';
      final result = service.extractMetadataFromPath(filePath);

      expect(result.title, 'Title');
      expect(result.artist, 'Artist');
      expect(result.album, '');
      expect(result.cover, null);
    });

    test('should handle Chinese filenames', () {
      const filePath = 'C:/Music/艺术家 - 标题.mp3';
      final result = service.extractMetadataFromPath(filePath);

      expect(result.title, '标题');
      expect(result.artist, '艺术家');
    });

    test('should handle filename without separator', () {
      const filePath = 'C:/Music/SongTitle.mp3';
      final result = service.extractMetadataFromPath(filePath);

      expect(result.title, 'SongTitle');
      expect(result.artist, '未知艺术家');
    });

    test('should get file extension', () {
      expect(service.getFileExtension('test.mp3'), 'mp3');
      expect(service.getFileExtension('test.MP3'), 'mp3');
      expect(service.getFileExtension('test.flac'), 'flac');
      expect(service.getFileExtension('noextension'), '');
      expect(service.getFileExtension('multiple.dots.name.wav'), 'wav');
    });

    test('should check supported audio formats', () {
      expect(service.isSupportedAudioFormat('test.mp3'), true);
      expect(service.isSupportedAudioFormat('test.flac'), true);
      expect(service.isSupportedAudioFormat('test.wav'), true);
      expect(service.isSupportedAudioFormat('test.txt'), false);
      expect(service.isSupportedAudioFormat('test.doc'), false);
    });

    test('should format duration correctly', () {
      expect(service.formatDuration(0), '00:00');
      expect(service.formatDuration(5), '00:05');
      expect(service.formatDuration(65), '01:05');
      expect(service.formatDuration(3665), '61:05');
    });

    test('should clear cache', () {
      expect(service.cacheSize, 0);
      expect(() => service.clearCache(), returnsNormally);
      expect(service.cacheSize, 0);
      expect(service.cacheBytes, 0);
    });

    test('should dispose without errors', () {
      expect(() => service.dispose(), returnsNormally);
    });

    test('should handle multiple dispose calls', () {
      service.dispose();
      expect(() => service.dispose(), returnsNormally);
    });

    test('should not close injected external Dio on dispose', () {
      final externalDio = Dio();
      final adapter = _StubAdapter(
        (_) async => ResponseBody.fromBytes([1, 2, 3], 200),
      );
      externalDio.httpClientAdapter = adapter;

      final customService = MetadataService(dio: externalDio);
      customService.dispose();

      expect(adapter.closed, isFalse);
      externalDio.close();
    });

    test('loadOnlineCover normalizes Bilibili URL, sends headers, and enforces byte cache cap', () async {
      final adapter = _StubAdapter((options) async {
        return ResponseBody.fromBytes(List<int>.filled(60, 7), 200);
      });
      final bounded = MetadataService(maxCacheSize: 10, maxCacheBytes: 100);
      bounded.setHttpClientAdapter(adapter);
      addTearDown(bounded.dispose);

      final first = await bounded.loadOnlineCover('//i0.hdslb.com/cover1.jpg');
      expect(first, hasLength(60));
      expect(adapter.requests.first.uri.toString(), 'https://i0.hdslb.com/cover1.jpg');
      expect(adapter.requests.first.headers['Referer'], 'https://www.bilibili.com/');
      expect(bounded.cacheSize, 1);
      expect(bounded.cacheBytes, 60);

      // 第二张 60B 超过 100B 上限时应淘汰第一张
      final second = await bounded.loadOnlineCover('http://i0.hdslb.com/cover2.jpg');
      expect(second, hasLength(60));
      expect(bounded.cacheSize, 1);
      expect(bounded.cacheBytes, 60);
    });

    test('AudioMetadataHelper.isM4sFormat handles .m4s without file and closes FD for .m4a', () async {
      expect(AudioMetadataHelper.isM4sFormat('virtual_only.m4s'), isTrue);

      final dir = await Directory.systemTemp.createTemp('listenvision-meta-');
      addTearDown(() => dir.delete(recursive: true));

      final validM4a = File('${dir.path}/valid.m4a');
      await validM4a.writeAsBytes([
        0x00, 0x00, 0x00, 0x18,
        0x66, 0x74, 0x79, 0x70, // 'ftyp'
        0x4D, 0x34, 0x41, 0x20,
        0x00, 0x00, 0x00, 0x00,
      ]);
      expect(AudioMetadataHelper.isM4sFormat(validM4a.path), isFalse);

      final rawM4sAsM4a = File('${dir.path}/segment.m4a');
      await rawM4sAsM4a.writeAsBytes(List<int>.filled(16, 0x11));
      expect(AudioMetadataHelper.isM4sFormat(rawM4sAsM4a.path), isTrue);

      // 能正常删除说明文件句柄已正确关闭（尤其在 Windows 上）
      await validM4a.delete();
      await rawM4sAsM4a.delete();
    });

    test('should create MetadataResult with default values', () {
      const result = MetadataResult();

      expect(result.title, '');
      expect(result.artist, '');
      expect(result.album, '');
      expect(result.cover, null);
      expect(result.duration, null);
      expect(result.isEmpty, true);
    });

    test('should create MetadataResult with values', () {
      const result = MetadataResult(
        title: 'Test Title',
        artist: 'Test Artist',
        album: 'Test Album',
        duration: 180,
      );

      expect(result.title, 'Test Title');
      expect(result.artist, 'Test Artist');
      expect(result.album, 'Test Album');
      expect(result.duration, 180);
      expect(result.isEmpty, false);
    });

    test('should convert MetadataResult to Map', () {
      const result = MetadataResult(
        title: 'Test Title',
        artist: 'Test Artist',
      );

      final map = result.toMap();

      expect(map['title'], 'Test Title');
      expect(map['artist'], 'Test Artist');
      expect(map['album'], '');
      expect(map['cover'], null);
    });

    test('should generate correct toString', () {
      const result = MetadataResult(
        title: 'Test Title',
        artist: 'Test Artist',
        cover: null,
      );

      final str = result.toString();
      expect(str, contains('Test Title'));
      expect(str, contains('Test Artist'));
      expect(str, contains('hasCover: false'));
    });
  });
}
