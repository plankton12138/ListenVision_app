// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'playlist_viewmodel.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 歌单列表 Notifier
///
/// 管理用户歌单列表，使用 Riverpod 内置 `AsyncValue<List<Playlist>>`

@ProviderFor(PlaylistListNotifier)
final playlistListProvider = PlaylistListNotifierProvider._();

/// 歌单列表 Notifier
///
/// 管理用户歌单列表，使用 Riverpod 内置 `AsyncValue<List<Playlist>>`
final class PlaylistListNotifierProvider
    extends $AsyncNotifierProvider<PlaylistListNotifier, List<Playlist>> {
  /// 歌单列表 Notifier
  ///
  /// 管理用户歌单列表，使用 Riverpod 内置 `AsyncValue<List<Playlist>>`
  PlaylistListNotifierProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'playlistListProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$playlistListNotifierHash();

  @$internal
  @override
  PlaylistListNotifier create() => PlaylistListNotifier();
}

String _$playlistListNotifierHash() =>
    r'd159aa3c458d7e0fe461d0906a569554e4d8a721';

/// 歌单列表 Notifier
///
/// 管理用户歌单列表，使用 Riverpod 内置 `AsyncValue<List<Playlist>>`

abstract class _$PlaylistListNotifier extends $AsyncNotifier<List<Playlist>> {
  FutureOr<List<Playlist>> build();
  @$mustCallSuper
  @override
  void runBuild() {
    final ref = this.ref as $Ref<AsyncValue<List<Playlist>>, List<Playlist>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<List<Playlist>>, List<Playlist>>,
              AsyncValue<List<Playlist>>,
              Object?,
              Object?
            >;
    element.handleCreate(ref, build);
  }
}
