import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/core/storage/shared_storage_service.dart';
import 'package:listenvision/data/database/track_dao.dart';
import 'package:listenvision/data/repositories/history_repository.dart';
import 'package:listenvision/data/repositories/local_music_repository.dart';
import 'package:listenvision/data/repositories/playlist_repository.dart';
import 'package:listenvision/data/repositories/repository_providers.dart';
import 'package:listenvision/data/repositories/track_repository.dart';
import 'package:listenvision/models/audio.dart';
import 'package:listenvision/models/cached_track.dart';
import 'package:listenvision/models/local_audio.dart';
import 'package:listenvision/models/play_history.dart';
import 'package:listenvision/models/playable_audio.dart';
import 'package:listenvision/models/playlist.dart';
import 'package:listenvision/models/recommendation.dart';
import 'package:listenvision/presentation/viewmodels/discovery/explore_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/discovery/search_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/library/favorite_tracks_notifier.dart';
import 'package:listenvision/presentation/viewmodels/library/history_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/library/local_music_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/library/playlist_detail_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/player/playback_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/player/queue_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/settings/scan_viewmodel.dart';
import 'package:listenvision/presentation/viewmodels/system/theme_viewmodel.dart';
import 'package:listenvision/services/bilibili_api_service.dart';
import 'package:listenvision/services/media_scanner_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryTrackDao extends Fake implements TrackDao {
  int _nextId = 1;
  final Map<String, CachedTrack> tracksBySourceId = {};
  final List<Audio> savedAudios = [];

  CachedTrack seed({
    required String sourceId,
    required String title,
    bool isFavorite = false,
    String? artist,
    int? duration,
  }) {
    final track = CachedTrack(
      id: _nextId++,
      sourceId: sourceId,
      sourceType: TrackSource.bilibili,
      title: title,
      artist: artist,
      duration: duration,
      bvid: sourceId,
      isFavorite: isFavorite,
    );
    tracksBySourceId[sourceId] = track;
    return track;
  }

  @override
  Future<CachedTrack?> getBySourceId(String sourceId) async {
    return tracksBySourceId[sourceId];
  }

  @override
  Future<Map<String, CachedTrack>> getBySourceIds(
    Iterable<String> sourceIds,
  ) async {
    return {
      for (final id in sourceIds)
        if (tracksBySourceId.containsKey(id)) id: tracksBySourceId[id]!,
    };
  }

  @override
  Future<CachedTrack> saveFromAudio(Audio audio) async {
    savedAudios.add(audio);
    final existing = tracksBySourceId[audio.id];
    if (existing != null) {
      return existing;
    }
    final created = CachedTrack(
      id: _nextId++,
      sourceId: audio.id,
      sourceType: TrackSource.bilibili,
      title: audio.title,
      artist: audio.artist,
      duration: audio.duration,
      coverUrl: audio.coverUrl,
      bvid: audio.id,
      localPath: audio.localPath,
    );
    tracksBySourceId[audio.id] = created;
    return created;
  }

  @override
  Future<List<CachedTrack>> getFavoriteTracks() async {
    return tracksBySourceId.values.where((t) => t.isFavorite).toList();
  }

  @override
  Future<void> toggleFavorite(int trackId, bool isFavorite) async {
    for (final entry in tracksBySourceId.entries) {
      if (entry.value.id == trackId) {
        final t = entry.value;
        tracksBySourceId[entry.key] = CachedTrack(
          id: t.id,
          sourceId: t.sourceId,
          sourceType: t.sourceType,
          title: t.title,
          artist: t.artist,
          duration: t.duration,
          coverUrl: t.coverUrl,
          bvid: t.bvid,
          localPath: t.localPath,
          isFavorite: isFavorite,
        );
        break;
      }
    }
  }
}

class _FakeTrackRepository extends Fake implements TrackRepository {
  final _InMemoryTrackDao trackDao;
  final List<(int trackId, bool isFavorite)> toggleCalls = [];

  _FakeTrackRepository(this.trackDao);

  @override
  Future<void> toggleFavorite(
    int trackId,
    bool isFavorite, {
    String? title,
    String? artist,
    int? duration,
    String? coverUrl,
  }) async {
    toggleCalls.add((trackId, isFavorite));
    await trackDao.toggleFavorite(trackId, isFavorite);
  }
}

class _FakePlaylistRepository extends Fake implements PlaylistRepository {
  final _InMemoryTrackDao trackDao;
  final Map<String, PlaylistDetail> details = {};
  final Set<String> failingRemovals = {};
  final List<(String playlistId, String bvid)> removeItemCalls = [];

  _FakePlaylistRepository(this.trackDao);

  @override
  Future<Set<String>> getFavoriteTrackIds() async {
    return trackDao.tracksBySourceId.values
        .where((t) => t.isFavorite)
        .map((t) => t.sourceId)
        .toSet();
  }

  @override
  Future<List<Playlist>> getUserPlaylists() async {
    return details.values.map((d) => d.playlist).toList();
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(String id) async {
    final detail = details[id];
    if (detail == null) {
      throw Exception('歌单不存在: $id');
    }
    return detail;
  }

  @override
  Future<bool> removePlaylistItem({
    required String playlistId,
    required String bvid,
  }) async {
    removeItemCalls.add((playlistId, bvid));
    if (failingRemovals.contains(bvid)) {
      return false;
    }
    final detail = details[playlistId];
    if (detail != null) {
      details[playlistId] = detail.copyWith(
        items: detail.items.where((i) => i.bvid != bvid).toList(),
      );
    }
    return true;
  }
}

class _FakeLocalMusicRepository extends Fake implements LocalMusicRepository {
  @override
  Future<List<LocalAudio>> getAllLocalMusic() async => const [];
}

class _RecordingQueueViewModel extends QueueViewModel {
  List<PlayableAudio>? lastQueue;
  int? lastInitialIndex;

  @override
  QueueState build() => const QueueState();

  @override
  Future<void> setQueue(
    List<PlayableAudio> queue, {
    int initialIndex = -1,
  }) async {
    lastQueue = List<PlayableAudio>.from(queue);
    lastInitialIndex = initialIndex;
  }
}

class _RecordingPlaybackViewModel extends PlaybackViewModel {
  PlayableAudio? lastPlayed;
  int? lastPlayedIndex;

  @override
  PlaybackState build() => const PlaybackState();

  @override
  Future<void> play(PlayableAudio playable, {int index = -1}) async {
    lastPlayed = playable;
    lastPlayedIndex = index;
  }
}

class _FakeHistoryRepository extends Fake implements PlayHistoryRepository {
  late final StreamController<List<PlayHistory>> _controller;
  int activeListeners = 0;
  final Map<int, List<PlayHistory>> pages = {};
  final List<int> requestedPages = [];
  final List<int> deletedSingleIds = [];
  final List<List<int>> deletedBatches = [];

  _FakeHistoryRepository() {
    _controller = StreamController<List<PlayHistory>>.broadcast(
      onListen: () => activeListeners++,
      onCancel: () => activeListeners--,
    );
  }

  void emitHistory(List<PlayHistory> items) {
    _controller.add(items);
  }

  @override
  Stream<List<PlayHistory>> watchHistory() => _controller.stream;

  @override
  Future<List<PlayHistory>> getPlayHistory({
    int page = 1,
    int pageSize = 50,
  }) async {
    requestedPages.add(page);
    return List<PlayHistory>.from(pages[page] ?? const []);
  }

  @override
  Future<void> deleteById(int id) async {
    deletedSingleIds.add(id);
  }

  @override
  Future<void> deleteByIds(List<int> ids) async {
    deletedBatches.add(List<int>.from(ids));
  }

  @override
  Future<void> clearAll() async {
    pages.clear();
  }

  @override
  void dispose() {
    _controller.close();
  }
}

class _FakeExploreApi extends Fake implements BilibiliApiService {
  int recommendCalls = 0;
  int rankCalls = 0;
  bool failNextRecommend = false;
  Completer<List<Recommendation>>? recommendCompleter;
  List<Recommendation> recommendItems = const [];
  List<Recommendation> rankItems = const [];
  List<Audio> searchItems = const [];

  @override
  Future<List<Recommendation>> getRecommendations({
    int page = 1,
    CancelToken? cancelToken,
  }) async {
    recommendCalls++;
    if (recommendCompleter != null) {
      return recommendCompleter!.future;
    }
    if (failNextRecommend) {
      failNextRecommend = false;
      throw Exception('network down');
    }
    return recommendItems;
  }

  @override
  Future<List<Recommendation>> getRank({
    String type = 'music',
    CancelToken? cancelToken,
  }) async {
    rankCalls++;
    return rankItems;
  }

  @override
  Future<List<Audio>> search({
    required String keyword,
    int page = 1,
    int pageSize = 20,
    CancelToken? cancelToken,
  }) async {
    return searchItems;
  }
}

class _FakeMediaScannerService extends Fake implements MediaScannerService {
  Completer<bool>? permissionCompleter;
  Completer<ScanResult>? scanCompleter;
  ScanCancelToken? lastCancelToken;
  void Function(int current, int total, String fileName)? lastOnProgress;
  bool disposed = false;

  @override
  Future<bool> hasPermission() async {
    if (permissionCompleter != null) {
      return permissionCompleter!.future;
    }
    return true;
  }

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<ScanResult> scanDeviceAudio({
    int minDurationSeconds = 10,
    bool skipExisting = true,
    ScanCancelToken? cancelToken,
    void Function(int current, int total, String fileName)? onProgress,
  }) {
    lastCancelToken = cancelToken;
    lastOnProgress = onProgress;
    scanCompleter ??= Completer<ScanResult>();
    return scanCompleter!.future;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

PlayHistory _historyItem(String id, String bvid, DateTime playedAt) {
  return PlayHistory(
    id: id,
    userId: '',
    audio: Audio(id: bvid, title: 'Title $id', artist: 'Artist'),
    playedAt: playedAt,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ThemeViewModel', () {
    test('synchronously restores persisted theme mode in build()', () async {
      SharedPreferences.setMockInitialValues({'app_theme_mode': 'dark'});
      await SharedStorageService.init();

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Must be immediately dark without waiting for an async microtask
      expect(container.read(themeViewModelProvider), AppThemeMode.dark);
    });

    test('persists theme changes and restores them in a new container', () async {
      SharedPreferences.setMockInitialValues({});
      await SharedStorageService.init();

      final first = ProviderContainer();
      expect(first.read(themeViewModelProvider), AppThemeMode.light);
      first.read(themeViewModelProvider.notifier).setSystemMode();
      await Future<void>.delayed(Duration.zero);
      first.dispose();

      final second = ProviderContainer();
      addTearDown(second.dispose);
      expect(second.read(themeViewModelProvider), AppThemeMode.system);
    });

    test('falls back to light mode on corrupt saved value', () async {
      SharedPreferences.setMockInitialValues({'app_theme_mode': 'invalid_mode'});
      await SharedStorageService.init();

      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(themeViewModelProvider), AppThemeMode.light);
    });
  });

  group('FavoriteTracksNotifier', () {
    test('toggle() auto-inserts missing track and syncs state', () async {
      final trackDao = _InMemoryTrackDao();
      final trackRepo = _FakeTrackRepository(trackDao);
      final playlistRepo = _FakePlaylistRepository(trackDao);

      final container = ProviderContainer(
        overrides: [
          trackDaoProvider.overrideWithValue(trackDao),
          trackRepositoryProvider.overrideWithValue(trackRepo),
          playlistRepositoryProvider.overrideWithValue(playlistRepo),
        ],
      );
      addTearDown(container.dispose);

      final initial = await container.read(favoriteTracksProvider.future);
      expect(initial, isEmpty);

      final added = await container
          .read(favoriteTracksProvider.notifier)
          .toggle(
            'BV1AUTO001',
            title: 'Auto Inserted Track',
            artist: 'UP',
            duration: 180,
          );

      expect(added, isTrue);
      expect(trackDao.savedAudios.length, 1);
      expect(trackDao.savedAudios.first.id, 'BV1AUTO001');
      expect(trackRepo.toggleCalls, [(1, true)]);
      expect(
        container.read(favoriteTracksProvider).requireValue,
        contains('BV1AUTO001'),
      );

      final removed = await container
          .read(favoriteTracksProvider.notifier)
          .toggle('BV1AUTO001');
      expect(removed, isFalse);
      expect(trackRepo.toggleCalls.last, (1, false));
      expect(
        container.read(favoriteTracksProvider).requireValue,
        isNot(contains('BV1AUTO001')),
      );
    });
  });

  group('PlaylistDetailViewModel', () {
    test('removing from Playlist.favorites.id toggles track is_favorite instead of calling removePlaylistItem', () async {
      final trackDao = _InMemoryTrackDao();
      trackDao.seed(sourceId: 'BV1FAV1', title: 'Fav 1', isFavorite: true);
      trackDao.seed(sourceId: 'BV1FAV2', title: 'Fav 2', isFavorite: true);
      final trackRepo = _FakeTrackRepository(trackDao);
      final playlistRepo = _FakePlaylistRepository(trackDao);

      final container = ProviderContainer(
        overrides: [
          trackDaoProvider.overrideWithValue(trackDao),
          trackRepositoryProvider.overrideWithValue(trackRepo),
          playlistRepositoryProvider.overrideWithValue(playlistRepo),
        ],
      );
      addTearDown(container.dispose);

      await container.read(favoriteTracksProvider.future);
      final detailSub = container.listen(
        playlistDetailViewModelProvider(Playlist.favorites.id),
        (_, _) {},
      );
      final initialState = await container.read(
        playlistDetailViewModelProvider(Playlist.favorites.id).future,
      );
      expect(initialState, isA<PlaylistDetailStateLoaded>());
      expect((initialState as PlaylistDetailStateLoaded).items.length, 2);

      final notifier = container.read(
        playlistDetailViewModelProvider(Playlist.favorites.id).notifier,
      );

      // Remove BV1FAV1 and undo before commit
      await notifier.removeItem('BV1FAV1');
      final afterOptimistic =
          container
                  .read(playlistDetailViewModelProvider(Playlist.favorites.id))
                  .requireValue
              as PlaylistDetailStateLoaded;
      expect(afterOptimistic.items.map((i) => i.bvid), ['BV1FAV2']);

      notifier.undoRemove('BV1FAV1');
      final afterUndo =
          container
                  .read(playlistDetailViewModelProvider(Playlist.favorites.id))
                  .requireValue
              as PlaylistDetailStateLoaded;
      expect(afterUndo.items.map((i) => i.bvid), ['BV1FAV1', 'BV1FAV2']);

      // Remove BV1FAV2 and close subscription to trigger autoDispose flush
      await notifier.removeItem('BV1FAV2');
      detailSub.close();
      await Future<void>.delayed(Duration.zero);

      expect(playlistRepo.removeItemCalls, isEmpty);
      expect(trackDao.tracksBySourceId['BV1FAV2']!.isFavorite, isFalse);
      expect(trackDao.tracksBySourceId['BV1FAV1']!.isFavorite, isTrue);
      expect(
        container.read(favoriteTracksProvider).requireValue,
        equals({'BV1FAV1'}),
      );
    });

    test('playItem computes target index in filtered queue when earlier items are skipped', () async {
      final trackDao = _InMemoryTrackDao();
      final playlistRepo = _FakePlaylistRepository(trackDao);
      playlistRepo.details['42'] = PlaylistDetail(
        playlist: const Playlist(
          id: '42',
          userId: '0',
          name: 'Mixed Playlist',
          type: PlaylistType.user,
          itemCount: 4,
        ),
        items: const [
          PlaylistItem(
            id: '1',
            playlistId: '42',
            bvid: 'local_missing',
            title: 'Missing Local',
            localPath: '/nonexistent/file.mp3',
            position: 0,
          ),
          PlaylistItem(
            id: '2',
            playlistId: '42',
            bvid: '',
            title: 'Empty Bvid',
            position: 1,
          ),
          PlaylistItem(
            id: '3',
            playlistId: '42',
            bvid: 'BV1ONLINE1',
            title: 'Online 1',
            position: 2,
          ),
          PlaylistItem(
            id: '4',
            playlistId: '42',
            bvid: 'BV1ONLINE2',
            title: 'Online 2',
            position: 3,
          ),
        ],
      );

      final fakeQueue = _RecordingQueueViewModel();
      final fakePlayback = _RecordingPlaybackViewModel();

      final container = ProviderContainer(
        overrides: [
          trackDaoProvider.overrideWithValue(trackDao),
          playlistRepositoryProvider.overrideWithValue(playlistRepo),
          localMusicRepositoryProvider.overrideWithValue(
            _FakeLocalMusicRepository(),
          ),
          queueViewModelProvider.overrideWith(() => fakeQueue),
          playbackViewModelProvider.overrideWith(() => fakePlayback),
        ],
      );
      addTearDown(container.dispose);

      await container.read(localMusicViewModelProvider.future);
      await container.read(playlistDetailViewModelProvider('42').future);

      final ok = await container
          .read(playlistDetailViewModelProvider('42').notifier)
          .playItem('BV1ONLINE2');

      expect(ok, isTrue);
      expect(fakeQueue.lastQueue?.map((t) => t.id).toList(), [
        'BV1ONLINE1',
        'BV1ONLINE2',
      ]);
      expect(fakeQueue.lastInitialIndex, 1);
      expect(fakePlayback.lastPlayed?.id, 'BV1ONLINE2');
      expect(fakePlayback.lastPlayedIndex, 1);
    });

    test('batchRemoveItems keeps failed items in state on partial failure', () async {
      final trackDao = _InMemoryTrackDao();
      final playlistRepo = _FakePlaylistRepository(trackDao);
      playlistRepo.details['7'] = const PlaylistDetail(
        playlist: Playlist(
          id: '7',
          userId: '0',
          name: 'Test List',
          type: PlaylistType.user,
          itemCount: 3,
        ),
        items: [
          PlaylistItem(id: '1', playlistId: '7', bvid: 'BV1', title: 'S1', position: 0),
          PlaylistItem(id: '2', playlistId: '7', bvid: 'BV2', title: 'S2', position: 1),
          PlaylistItem(id: '3', playlistId: '7', bvid: 'BV3', title: 'S3', position: 2),
        ],
      );
      playlistRepo.failingRemovals.add('BV2');

      final container = ProviderContainer(
        overrides: [
          trackDaoProvider.overrideWithValue(trackDao),
          playlistRepositoryProvider.overrideWithValue(playlistRepo),
        ],
      );
      addTearDown(container.dispose);

      await container.read(playlistDetailViewModelProvider('7').future);
      final notifier = container.read(
        playlistDetailViewModelProvider('7').notifier,
      );
      notifier.enterBatchMode();

      final result = await notifier.batchRemoveItems(['BV1', 'BV2']);
      expect(result.success, 1);
      expect(result.failed, 1);
      expect(result.failedItems, ['BV2']);

      final loaded =
          container.read(playlistDetailViewModelProvider('7')).requireValue
              as PlaylistDetailStateLoaded;
      expect(loaded.items.map((i) => i.bvid).toList(), ['BV2', 'BV3']);
      expect(loaded.playlist.itemCount, 2);
      expect(notifier.batchState.totalItems, 2);
    });
  });

  group('HistoryViewModel', () {
    test('cancels watchHistory subscription on dispose', () async {
      final repo = _FakeHistoryRepository();
      repo.pages[1] = [
        _historyItem('1', 'BV1', DateTime(2026, 1, 1, 10, 0)),
      ];

      final container = ProviderContainer(
        overrides: [
          playHistoryRepositoryProvider.overrideWithValue(repo),
        ],
      );

      await container.read(historyViewModelProvider.future);
      expect(repo.activeListeners, 1);

      container.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(repo.activeListeners, 0);
      repo.dispose();
    });

    test('handles concurrent removeHistoryById and selective undoRemove safely', () async {
      final repo = _FakeHistoryRepository();
      final item1 = _historyItem('1', 'BV1', DateTime(2026, 1, 1, 12, 0));
      final item2 = _historyItem('2', 'BV2', DateTime(2026, 1, 1, 11, 0));
      final item3 = _historyItem('3', 'BV3', DateTime(2026, 1, 1, 10, 0));
      repo.pages[1] = [item1, item2, item3];

      final container = ProviderContainer(
        overrides: [
          playHistoryRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(() {
        container.dispose();
        repo.dispose();
      });

      await container.read(historyViewModelProvider.future);
      final vm = container.read(historyViewModelProvider.notifier);

      await vm.removeHistoryById('1');
      await vm.removeHistoryById('2');

      var loaded =
          container.read(historyViewModelProvider).requireValue
              as HistoryStateLoaded;
      expect(loaded.history.map((h) => h.id).toList(), ['3']);

      // Undo only item 1; item 2 remains pending-deleted
      vm.undoRemove('1');
      loaded =
          container.read(historyViewModelProvider).requireValue
              as HistoryStateLoaded;
      expect(loaded.history.map((h) => h.id).toList(), ['1', '3']);

      // Stream emission while item 2 is pending delete should not resurrect item 2
      repo.emitHistory([item1, item2, item3]);
      await Future<void>.delayed(Duration.zero);
      loaded =
          container.read(historyViewModelProvider).requireValue
              as HistoryStateLoaded;
      expect(loaded.history.map((h) => h.id).toList(), ['1', '3']);

      // Undo item 2 as well so no timers remain pending
      vm.undoRemove('2');
      loaded =
          container.read(historyViewModelProvider).requireValue
              as HistoryStateLoaded;
      expect(loaded.history.map((h) => h.id).toList(), ['1', '2', '3']);
    });

    test('removeHistoryItem persists deletion and loadHistory resets pagination', () async {
      final repo = _FakeHistoryRepository();
      repo.pages[1] = List.generate(
        50,
        (i) => _historyItem(
          '${i + 1}',
          'BV${i + 1}',
          DateTime(2026, 1, 1).add(Duration(minutes: 50 - i)),
        ),
      );
      repo.pages[2] = [
        _historyItem('51', 'BV51', DateTime(2025, 12, 31)),
      ];

      final container = ProviderContainer(
        overrides: [
          playHistoryRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(() {
        container.dispose();
        repo.dispose();
      });

      await container.read(historyViewModelProvider.future);
      final vm = container.read(historyViewModelProvider.notifier);

      await vm.removeHistoryItem('BV1');
      expect(repo.deletedBatches, [
        [1],
      ]);

      await vm.loadMoreHistory();
      expect(repo.requestedPages, [1, 2]);
      expect(vm.hasMore, isFalse);

      // Reloading history resets _currentPage back to 1
      await vm.loadHistory();
      expect(vm.hasMore, isTrue);
      await vm.loadMoreHistory();
      expect(repo.requestedPages, [1, 2, 1, 2]);
    });
  });

  group('ExploreViewModel', () {
    test('refresh() after error defaults to loadRecommended instead of loadHotRanking', () async {
      final api = _FakeExploreApi()
        ..failNextRecommend = true
        ..recommendItems = const [
          Recommendation(id: 'BV1REC', title: 'Recommended Song', artist: 'UP'),
        ];

      final container = ProviderContainer(
        overrides: [bilibiliApiServiceProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(exploreViewModelProvider.future);
      final vm = container.read(exploreViewModelProvider.notifier);

      final firstOk = await vm.loadRecommended();
      expect(firstOk, isFalse);
      expect(container.read(exploreViewModelProvider).hasError, isTrue);

      final refreshed = await vm.refresh();
      expect(refreshed, isTrue);
      expect(api.rankCalls, 0);
      expect(api.recommendCalls, 2);

      final loaded =
          container.read(exploreViewModelProvider).requireValue
              as ExploreStateLoaded;
      expect(loaded.type, ExploreType.recommended);
      expect(loaded.items.single.bvid, 'BV1REC');
    });

    test('clearError resets AsyncError and loadNext guards in-flight calls', () async {
      final api = _FakeExploreApi()
        ..recommendItems = List.generate(
          20,
          (i) => Recommendation(id: 'BV$i', title: 'Song $i'),
        );

      final container = ProviderContainer(
        overrides: [bilibiliApiServiceProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(exploreViewModelProvider.future);
      final vm = container.read(exploreViewModelProvider.notifier);

      api.failNextRecommend = true;
      await vm.loadRecommended();
      expect(container.read(exploreViewModelProvider).hasError, isTrue);
      vm.clearError();
      expect(
        container.read(exploreViewModelProvider).requireValue,
        isA<ExploreStateInitial>(),
      );

      await vm.loadRecommended();
      final page2Completer = Completer<List<Recommendation>>();
      api.recommendCompleter = page2Completer;

      final firstNext = vm.loadNext();
      final duplicateNext = await vm.loadNext();
      expect(duplicateNext, isFalse);

      page2Completer.complete(const [
        Recommendation(id: 'BV20', title: 'Song 20'),
      ]);
      expect(await firstNext, isTrue);
      final loaded =
          container.read(exploreViewModelProvider).requireValue
              as ExploreStateLoaded;
      expect(loaded.items.length, 21);
      expect(loaded.currentPage, 2);
    });
  });

  group('SearchViewModel', () {
    test('records, deduplicates, caps at 20 items, and persists search history', () async {
      SharedPreferences.setMockInitialValues({});
      await SharedStorageService.init();

      final api = _FakeExploreApi()
        ..searchItems = const [Audio(id: 'BV1S', title: 'Result')];

      final container = ProviderContainer(
        overrides: [bilibiliApiServiceProvider.overrideWithValue(api)],
      );

      await container.read(searchViewModelProvider.future);
      final vm = container.read(searchViewModelProvider.notifier);

      for (var i = 1; i <= 25; i++) {
        await vm.search('query_$i');
      }
      // Search existing query_10 again to verify deduplication & move-to-front
      await vm.search('query_10');
      vm.clearSearchResults();

      final idle =
          container.read(searchViewModelProvider).requireValue
              as SearchStateIdle;
      expect(idle.searchHistory.length, 20);
      expect(idle.searchHistory.first, 'query_10');
      expect(idle.searchHistory, contains('query_25'));
      expect(idle.searchHistory, isNot(contains('query_1')));
      expect(idle.searchHistory, isNot(contains('query_5')));

      await Future<void>.delayed(Duration.zero);
      container.dispose();

      // Re-create container and verify persisted history restores in build()
      final restoredContainer = ProviderContainer(
        overrides: [bilibiliApiServiceProvider.overrideWithValue(api)],
      );
      addTearDown(restoredContainer.dispose);

      final restoredState =
          await restoredContainer.read(searchViewModelProvider.future)
              as SearchStateIdle;
      expect(restoredState.searchHistory.length, 20);
      expect(restoredState.searchHistory.first, 'query_10');

      restoredContainer
          .read(searchViewModelProvider.notifier)
          .removeFromHistory('query_10');
      final afterRemove =
          restoredContainer.read(searchViewModelProvider).requireValue
              as SearchStateIdle;
      expect(afterRemove.searchHistory.length, 19);
      expect(afterRemove.searchHistory, isNot(contains('query_10')));

      await restoredContainer
          .read(searchViewModelProvider.notifier)
          .clearSearchHistory();
      final afterClear =
          restoredContainer.read(searchViewModelProvider).requireValue
              as SearchStateIdle;
      expect(afterClear.searchHistory, isEmpty);
    });
  });

  group('ScanViewModel', () {
    test('handles disposal mid-scan without throwing when progress or completion fires later', () async {
      final scanner = _FakeMediaScannerService();
      final container = ProviderContainer(
        overrides: [
          mediaScannerServiceProvider.overrideWithValue(scanner),
        ],
      );

      final sub = container.listen(scanViewModelProvider, (_, _) {});
      final scanFuture = container
          .read(scanViewModelProvider.notifier)
          .startScan(minDurationSeconds: 10);

      // Let startScan progress into scanDeviceAudio
      await Future<void>.delayed(Duration.zero);
      expect(scanner.lastCancelToken, isNotNull);
      expect(scanner.lastOnProgress, isNotNull);

      // Dispose container while scan is still in flight
      sub.close();
      container.dispose();

      expect(scanner.lastCancelToken!.isCancelled, isTrue);

      // Late progress callback and completion after disposal must NOT throw
      expect(
        () => scanner.lastOnProgress!(1, 3, 'late_song.mp3'),
        returnsNormally,
      );
      scanner.scanCompleter!.complete(
        const ScanResult(
          addedCount: 1,
          skippedCount: 0,
          filteredCount: 0,
          addedAudios: [],
        ),
      );
      await expectLater(scanFuture, completes);
    });

    test('handles disposal during permission check cleanly', () async {
      final scanner = _FakeMediaScannerService()
        ..permissionCompleter = Completer<bool>();
      final container = ProviderContainer(
        overrides: [
          mediaScannerServiceProvider.overrideWithValue(scanner),
        ],
      );

      final sub = container.listen(scanViewModelProvider, (_, _) {});
      final scanFuture = container
          .read(scanViewModelProvider.notifier)
          .startScan();

      await Future<void>.delayed(Duration.zero);
      sub.close();
      container.dispose();

      scanner.permissionCompleter!.complete(true);
      await expectLater(scanFuture, completes);
    });
  });
}
