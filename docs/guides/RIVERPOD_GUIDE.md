# Riverpod 3 使用指南

> 本文档面向 ListenVision 项目，基于 **Riverpod 3**（`flutter_riverpod: ^3.1.0` + `riverpod_annotation: ^4.0.0`）的 `Notifier` / `AsyncNotifier` 与代码生成模式整理。

## 目录

1. [快速参考](#快速参考)
2. [代码生成模式](#代码生成模式)
3. [Provider 类型](#provider-类型)
4. [Notifier 与 AsyncNotifier 模式](#notifier-与-asyncnotifier-模式)
5. [最佳实践](#最佳实践)
6. [常见问题](#常见问题)

---

## 快速参考

### 基本概念

| 概念 | 说明 |
|------|------|
| `Provider` | 只读依赖或派生状态的访问点（如 DAO、Repository、Service） |
| `Notifier` / `AsyncNotifier` | Riverpod 3 推荐的可变同步/异步状态控制器（替代旧版 `StateNotifier`） |
| `Ref` | Provider 内部使用的引用对象，用于 `watch` / `read` 其他 Provider 以及管理生命周期（`onDispose`、`mounted`） |
| `WidgetRef` | Widget 中使用的引用对象，通过 `ref.watch` / `ref.read` / `ref.listen` 访问 Provider |
| `ConsumerWidget` | 使用 `WidgetRef` 的无状态 Widget |
| `ConsumerStatefulWidget` | 使用 `WidgetRef` 的有状态 Widget |

### 读取与监听状态

```dart
// 监听状态变化，状态变化时重建 Widget
final state = ref.watch(playbackViewModelProvider);

// 精细监听某个字段，减少不必要的 Widget 重建（推荐）
final isPlaying = ref.watch(
  playbackViewModelProvider.select((s) => s.isPlaying),
);

// 读取一次，不建立订阅（适用于事件回调、initState 等）
final trackDao = ref.read(trackDaoProvider);

// 获取 Notifier 实例以调用业务方法
final notifier = ref.read(playbackViewModelProvider.notifier);
await notifier.pause();
```

---

## 代码生成模式

项目使用 `riverpod_generator` 配合 `@riverpod` / `@Riverpod(keepAlive: true)` 注解生成 Provider 代码。

### 项目依赖版本

```yaml
dependencies:
  flutter_riverpod: ^3.1.0
  riverpod_annotation: ^4.0.0

dev_dependencies:
  build_runner: ^2.4.13
  riverpod_generator: ^4.0.0
  riverpod_lint: ^3.1.0
```

### 定义 Provider

```dart
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'my_feature.g.dart';

// 1. 简单函数式 Provider（注意参数类型统一使用 Ref，而非已废弃的 *Ref）
@riverpod
String appTitle(Ref ref) => 'ListenVision';
// 使用: ref.watch(appTitleProvider)

// 2. 带参数的异步 Provider（自动生成 family）
@riverpod
Future<List<Audio>> searchAudios(
  Ref ref, {
  required String keyword,
  int page = 1,
}) async {
  final api = ref.watch(bilibiliApiServiceProvider);
  return api.search(keyword: keyword, page: page);
}
// 使用: ref.watch(searchAudiosProvider(keyword: 'music', page: 1))

// 3. 同步 Notifier（全局常驻状态加 keepAlive: true）
@Riverpod(keepAlive: true)
class ThemeViewModel extends _$ThemeViewModel {
  @override
  AppThemeMode build() {
    final storage = ref.watch(sharedStorageServiceProvider);
    return AppThemeMode.fromName(storage.getString('app_theme_mode'));
  }

  Future<void> setTheme(AppThemeMode mode) async {
    state = mode;
    await ref.read(sharedStorageServiceProvider).setString(
          'app_theme_mode',
          mode.name,
        );
  }
}
// 使用: ref.watch(themeViewModelProvider) / ref.read(themeViewModelProvider.notifier).setTheme(...)
```

### 运行代码生成

```bash
cd frontend_flutter

# 一次性生成（推荐）
dart run build_runner build --delete-conflicting-outputs

# 监听模式（开发时实时重新生成）
dart run build_runner watch --delete-conflicting-outputs
```

---

## Provider 类型

### `@riverpod` 注解自动推断类型

| 声明方式 | 生成的 Provider 类型 | 适用场景 |
|----------|----------------------|----------|
| `@riverpod T fn(Ref ref)` | `Provider<T>` | 不可变值、Service、派生计算 |
| `@riverpod Future<T> fn(Ref ref)` | `FutureProvider<T>` | 一次性异步查询 |
| `@riverpod Stream<T> fn(Ref ref)` | `StreamProvider<T>` | 实时数据流（如下载进度流） |
| `@riverpod class X extends _$X` (`T build()`) | `NotifierProvider<X, T>` | 同步可变状态与业务 ViewModel |
| `@riverpod class X extends _$X` (`Future<T> build()`) | `AsyncNotifierProvider<X, T>` | 需异步初始化/加载的 ViewModel |

> 默认情况下 `@riverpod` 启用 autoDispose；对于播放器、队列、主题、网络状态等全局状态，使用 `@Riverpod(keepAlive: true)`。

---

## Notifier 与 AsyncNotifier 模式

### 1. 同步 Notifier + Freezed State

```dart
// 1. 使用 Freezed 定义不可变 State
@freezed
abstract class ExampleState with _$ExampleState {
  const factory ExampleState({
    @Default(false) bool isLoading,
    @Default([]) List<Audio> items,
    String? errorMessage,
  }) = _ExampleState;
}

// 2. 使用 @riverpod class（Riverpod 3 Notifier）管理状态
@riverpod
class ExampleViewModel extends _$ExampleViewModel {
  @override
  ExampleState build() {
    ref.onDispose(() {
      // 取消订阅、定时器或 CancelToken
    });
    return const ExampleState();
  }

  Future<void> load(String keyword) async {
    state = state.copyWith(isLoading: true, errorMessage: null);
    try {
      final api = ref.read(bilibiliApiServiceProvider);
      final items = await api.search(keyword: keyword);
      if (!ref.mounted) return;
      state = state.copyWith(items: items, isLoading: false);
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(errorMessage: e.toString(), isLoading: false);
    }
  }
}
```

### 2. 异步 AsyncNotifier（如收藏、歌单列表）

```dart
@Riverpod(keepAlive: true)
class FavoriteTracks extends _$FavoriteTracks {
  @override
  Future<Set<String>> build() async {
    final trackDao = ref.watch(trackDaoProvider);
    final tracks = await trackDao.getFavoriteTracks();
    return tracks.map((t) => t.sourceId).toSet();
  }

  Future<bool> toggle(String sourceId) async {
    final repo = ref.read(trackRepositoryProvider);
    final isFavorite = await repo.toggleFavorite(sourceId);
    if (!ref.mounted) return isFavorite;

    final current = Set<String>.from(state.value ?? const <String>{});
    if (isFavorite) {
      current.add(sourceId);
    } else {
      current.remove(sourceId);
    }
    state = AsyncData(current);
    return isFavorite;
  }
}
```

---

## 最佳实践

### 1. 统一的 Provider 定义与导出位置

- **DAO & Repository Provider**：统一定义在 `frontend_flutter/lib/data/repositories/repository_providers.dart`（如 `appDatabaseProvider`、`trackDaoProvider`、`trackRepositoryProvider`、`playlistRepositoryProvider`、`playHistoryRepositoryProvider`、`downloadRepositoryProvider`、`localMusicRepositoryProvider`、`sharedStorageServiceProvider`），禁止在各 ViewModel 中重复声明同名 Provider。
- **UI 层导出入口**：`frontend_flutter/lib/presentation/providers.dart` 仅做 `export`，不编写 Provider 实现。

### 2. 依赖注入

```dart
// ✅ 正确：在 build() 中通过 ref.watch 注入依赖，便于单元测试 override
@riverpod
class PlaylistList extends _$PlaylistList {
  @override
  Future<List<Playlist>> build() async {
    final repository = ref.watch(playlistRepositoryProvider);
    return repository.getAllPlaylists();
  }
}

// ❌ 错误：直接 new 具体实现或硬编码单例，导致无法 Mock 测试
final repository = PlaylistRepository();
```

### 3. 生命周期与 `ref.mounted` 防护

```dart
@riverpod
class HistoryViewModel extends _$HistoryViewModel {
  StreamSubscription<void>? _sub;

  @override
  HistoryState build() {
    final repo = ref.watch(playHistoryRepositoryProvider);
    _sub = repo.watchHistory().listen((_) => refresh());

    ref.onDispose(() {
      _sub?.cancel();
      _sub = null;
    });

    return const HistoryState();
  }

  Future<void> refresh() async {
    final items = await ref.read(playHistoryRepositoryProvider).getHistory();
    // 任何 await 之后写 state 前必须检查 ref.mounted
    if (!ref.mounted) return;
    state = state.copyWith(items: items);
  }
}
```

### 4. `ref.watch`、`ref.read` 与 `ref.listen` 分工

- `ref.watch(...)`：**仅**在 `build()` 中使用，用于声明响应式依赖；优先配合 `.select(...)` 降低重建范围。
- `ref.read(...)`：在按钮回调、Notifier 业务方法、`initState` 等一次性读取场景使用，**禁止**在异步业务方法内调用 `ref.watch`。
- `ref.listen(...)`：用于副作用（弹 SnackBar、同步系统通知、记录日志），不触发 Widget 重建。

---

## 常见问题

### Q: 如何处理 `AsyncValue`？

```dart
class PlaylistListView extends ConsumerWidget {
  const PlaylistListView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncPlaylists = ref.watch(playlistListProvider);

    return asyncPlaylists.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, stack) => Center(child: Text('加载失败: $err')),
      data: (playlists) => ListView.builder(
        itemCount: playlists.length,
        itemBuilder: (context, index) => Text(playlists[index].name),
      ),
    );
  }
}
```

### Q: 为什么不再使用 `StateNotifier` 和 `*Ref` 类型？

Riverpod 3 已全面以 `Notifier` / `AsyncNotifier` 取代 `StateNotifier`，并且函数式 `@riverpod` 统一接收 `Ref` 参数，不再生成或使用 `MyProviderRef` 类型：

```dart
// ❌ 已废弃写法（Riverpod 2）
// class MyViewModel extends StateNotifier<MyState> { ... }
// @riverpod
// AudioPlayerService audioPlayerService(AudioPlayerServiceRef ref) => ...;

// ✅ 推荐写法（Riverpod 3）
@riverpod
AudioPlayerService audioPlayerService(Ref ref) {
  final service = AudioPlayerService();
  ref.onDispose(service.dispose);
  return service;
}
```

### Q: 修改注解后报错找不到 `.g.dart` 或字段不匹配？

在 `frontend_flutter/` 目录下重新运行代码生成即可：

```bash
dart run build_runner build --delete-conflicting-outputs
```

---

## 参考资料

- Riverpod 官方文档：https://riverpod.dev

---

## 项目示例

查看项目中已实现的典型 ViewModel：

| 文件 | 说明 |
|------|------|
| [playback_viewmodel.dart](../../frontend_flutter/lib/presentation/viewmodels/player/playback_viewmodel.dart) | 播放器核心状态与控制（`@Riverpod(keepAlive: true)` `Notifier`） |
| [queue_viewmodel.dart](../../frontend_flutter/lib/presentation/viewmodels/player/queue_viewmodel.dart) | 播放队列与播放模式管理 |
| [metadata_viewmodel.dart](../../frontend_flutter/lib/presentation/viewmodels/player/metadata_viewmodel.dart) | 曲目元数据与封面缓存加载 |
| [favorite_tracks_notifier.dart](../../frontend_flutter/lib/presentation/viewmodels/library/favorite_tracks_notifier.dart) | 「我喜欢」收藏状态管理（`AsyncNotifier`） |
| [playlist_viewmodel.dart](../../frontend_flutter/lib/presentation/viewmodels/library/playlist_viewmodel.dart) | 本地歌单列表管理 |
| [theme_viewmodel.dart](../../frontend_flutter/lib/presentation/viewmodels/system/theme_viewmodel.dart) | 浅色 / 深色主题持久化与切换 |
