// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'local_music_viewmodel.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 本地音乐 ViewModel
///
/// 负责本地音乐歌单的管理和导入

@ProviderFor(LocalMusicViewModel)
final localMusicViewModelProvider = LocalMusicViewModelProvider._();

/// 本地音乐 ViewModel
///
/// 负责本地音乐歌单的管理和导入
final class LocalMusicViewModelProvider
    extends $AsyncNotifierProvider<LocalMusicViewModel, LocalMusicState> {
  /// 本地音乐 ViewModel
  ///
  /// 负责本地音乐歌单的管理和导入
  LocalMusicViewModelProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'localMusicViewModelProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$localMusicViewModelHash();

  @$internal
  @override
  LocalMusicViewModel create() => LocalMusicViewModel();
}

String _$localMusicViewModelHash() =>
    r'dc56a249eac0b4947ee3561e790ada663807e19a';

/// 本地音乐 ViewModel
///
/// 负责本地音乐歌单的管理和导入

abstract class _$LocalMusicViewModel extends $AsyncNotifier<LocalMusicState> {
  FutureOr<LocalMusicState> build();
  @$mustCallSuper
  @override
  void runBuild() {
    final ref = this.ref as $Ref<AsyncValue<LocalMusicState>, LocalMusicState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<LocalMusicState>, LocalMusicState>,
              AsyncValue<LocalMusicState>,
              Object?,
              Object?
            >;
    element.handleCreate(ref, build);
  }
}
