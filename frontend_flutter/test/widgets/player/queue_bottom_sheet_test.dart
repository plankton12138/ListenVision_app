import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:listenvision/data/repositories/history_repository.dart';
import 'package:listenvision/data/repositories/playlist_repository.dart';
import 'package:listenvision/data/repositories/repository_providers.dart';
import 'package:listenvision/data/repositories/track_repository.dart';
import 'package:listenvision/models/audio.dart';
import 'package:listenvision/models/online_playable.dart';
import 'package:listenvision/models/play_history.dart';
import 'package:listenvision/models/play_queue.dart';
import 'package:listenvision/presentation/viewmodels/player/queue_viewmodel.dart';
import 'package:listenvision/presentation/widgets/player/history_tab_view.dart';
import 'package:listenvision/presentation/widgets/player/queue_bottom_sheet.dart';
import 'package:listenvision/presentation/widgets/player/queue_item_tile.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryPlaylistRepository extends Fake implements PlaylistRepository {
  @override
  Future<Set<String>> getFavoriteTrackIds() async => {};
}

class _InMemoryTrackRepository extends Fake implements TrackRepository {
  @override
  Future<bool> isDownloaded(String bvid) async => false;
}

class _InMemoryHistoryRepository extends Fake implements PlayHistoryRepository {
  final StreamController<List<PlayHistory>> _controller =
      StreamController<List<PlayHistory>>.broadcast();
  final List<PlayHistory> items;

  _InMemoryHistoryRepository([this.items = const []]);

  @override
  Stream<List<PlayHistory>> watchHistory() => _controller.stream;

  @override
  Future<List<PlayHistory>> getPlayHistory({
    int page = 1,
    int pageSize = 50,
  }) async => items;

  @override
  void dispose() {
    _controller.close();
  }
}

/// Widget 测试：QueueBottomSheet
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer createTestContainer({
    List<PlayHistory> historyItems = const [],
  }) {
    SharedPreferences.setMockInitialValues({});
    final historyRepo = _InMemoryHistoryRepository(historyItems);
    return ProviderContainer(
      overrides: [
        playlistRepositoryProvider.overrideWithValue(
          _InMemoryPlaylistRepository(),
        ),
        trackRepositoryProvider.overrideWithValue(_InMemoryTrackRepository()),
        playHistoryRepositoryProvider.overrideWithValue(historyRepo),
      ],
    );
  }

  List<OnlinePlayable> buildTracks(int count) {
    return List.generate(
      count,
      (i) => OnlinePlayable.fromAudio(
        Audio(
          id: 'BV1TEST$i',
          title: '歌曲$i',
          artist: '艺术家$i',
          duration: 180 + i * 10,
        ),
        'http://example.com/$i.mp3',
      ),
    );
  }

  group('QueueBottomSheet Widget Tests', () {
    testWidgets('应显示两个 Tab 并支持点击切换到播放历史', (tester) async {
      final container = createTestContainer();
      addTearDown(container.dispose);

      container.read(queueViewModelProvider.notifier).state = QueueState(
        queue: PlayQueue(tracks: buildTracks(1), currentIndex: 0),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: QueueBottomSheet())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('正在播放(1)'), findsOneWidget);
      expect(find.text('播放历史'), findsOneWidget);
      expect(find.text('歌曲0'), findsOneWidget);

      // 点击切换到播放历史 Tab
      await tester.tap(find.text('播放历史'));
      await tester.pumpAndSettle();

      expect(find.byType(HistoryTabView), findsOneWidget);
      expect(find.text('暂无播放历史'), findsOneWidget);

      // 切换回正在播放 Tab
      await tester.tap(find.text('正在播放(1)'));
      await tester.pumpAndSettle();

      expect(find.text('歌曲0'), findsOneWidget);
    });

    testWidgets('空队列时应显示空状态且计数为 0', (tester) async {
      final container = createTestContainer();
      addTearDown(container.dispose);

      container.read(queueViewModelProvider.notifier).state = const QueueState(
        queue: PlayQueue(tracks: [], currentIndex: -1),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: QueueBottomSheet())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('正在播放(0)'), findsOneWidget);
      expect(find.text('播放列表为空'), findsOneWidget);
    });

    testWidgets('点击拖拽指示器应关闭底部弹窗', (tester) async {
      final container = createTestContainer();
      addTearDown(container.dispose);

      container.read(queueViewModelProvider.notifier).state = QueueState(
        queue: PlayQueue(tracks: buildTracks(1), currentIndex: 0),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => QueueBottomSheet.show(context),
                  child: const Text('显示播放列表'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('显示播放列表'));
      await tester.pumpAndSettle();

      expect(find.byType(QueueBottomSheet), findsOneWidget);
      expect(find.byKey(const ValueKey('queue_drag_handle')), findsOneWidget);

      // 真实点击拖拽指示器关闭弹窗
      await tester.tap(find.byKey(const ValueKey('queue_drag_handle')));
      await tester.pumpAndSettle();

      expect(find.byType(QueueBottomSheet), findsNothing);
    });

    testWidgets('队列增删变化应实时更新 Tab 计数与列表', (tester) async {
      final container = createTestContainer();
      addTearDown(container.dispose);

      final notifier = container.read(queueViewModelProvider.notifier);
      final initialTracks = buildTracks(2);
      notifier.state = QueueState(
        queue: PlayQueue(tracks: initialTracks, currentIndex: 0),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: QueueBottomSheet())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('正在播放(2)'), findsOneWidget);
      expect(find.text('歌曲1'), findsOneWidget);

      // 添加一首歌曲
      notifier.state = QueueState(
        queue: PlayQueue(
          tracks: [
            ...initialTracks,
            OnlinePlayable.fromAudio(
              const Audio(id: 'BV1NEW', title: '歌曲新'),
              'http://example.com/new.mp3',
            ),
          ],
          currentIndex: 0,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('正在播放(3)'), findsOneWidget);
      expect(find.text('歌曲新'), findsOneWidget);

      // 清空队列
      notifier.state = const QueueState(
        queue: PlayQueue(tracks: [], currentIndex: -1),
      );
      await tester.pumpAndSettle();

      expect(find.text('正在播放(0)'), findsOneWidget);
      expect(find.text('播放列表为空'), findsOneWidget);
    });

    testWidgets('多首曲目可滚动且点击定位按钮能滚动到当前播放项', (tester) async {
      final container = createTestContainer();
      addTearDown(container.dispose);

      container.read(queueViewModelProvider.notifier).state = QueueState(
        queue: PlayQueue(tracks: buildTracks(25), currentIndex: 20),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: QueueBottomSheet())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('正在播放(25)'), findsOneWidget);
      expect(find.byType(DraggableScrollableSheet), findsOneWidget);
      expect(find.byType(ListView), findsOneWidget);

      // 验证 ListView 绑定了 ScrollController（否则无法跟随 DraggableScrollableSheet 滚动）
      final listView = tester.widget<ListView>(find.byType(ListView));
      expect(listView.controller, isNotNull);
      final initialOffset = listView.controller!.offset;

      // 点击"定位"按钮，应向下滚动靠近第 20 首
      await tester.tap(find.text('定位'));
      await tester.pumpAndSettle();

      expect(listView.controller!.offset, greaterThan(initialOffset));
    });

    testWidgets('当前播放项应隐藏"下一首播放"菜单入口，非当前项应显示', (tester) async {
      final container = createTestContainer();
      addTearDown(container.dispose);

      container.read(queueViewModelProvider.notifier).state = QueueState(
        queue: PlayQueue(tracks: buildTracks(2), currentIndex: 0),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: QueueBottomSheet())),
        ),
      );
      await tester.pumpAndSettle();

      final tiles = find.byType(QueueItemTile);
      expect(tiles, findsNWidgets(2));

      // 第 0 首（当前播放）：无"下一首播放"快捷按钮，更多菜单内也无"下一首播放"
      final currentTile = tiles.at(0);
      expect(
        find.descendant(
          of: currentTile,
          matching: find.byTooltip('下一首播放'),
        ),
        findsNothing,
      );
      await tester.tap(
        find.descendant(
          of: currentTile,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('下一首播放'), findsNothing);
      expect(find.text('从列表移除'), findsOneWidget);

      // 关闭菜单
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 第 1 首（非当前播放）：显示"下一首播放"快捷按钮与菜单项
      final otherTile = tiles.at(1);
      expect(
        find.descendant(
          of: otherTile,
          matching: find.byTooltip('下一首播放'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: otherTile,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('下一首播放'), findsOneWidget);
      expect(find.text('从列表移除'), findsOneWidget);
    });
  });
}
