// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'history_viewmodel.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_PlayHistoryStats _$PlayHistoryStatsFromJson(Map<String, dynamic> json) =>
    _PlayHistoryStats(
      totalPlays: (json['totalPlays'] as num?)?.toInt() ?? 0,
      uniqueTracks: (json['uniqueTracks'] as num?)?.toInt() ?? 0,
      totalDuration: (json['totalDuration'] as num?)?.toInt() ?? 0,
      lastPlayed: json['lastPlayed'] == null
          ? null
          : PlayHistory.fromJson(json['lastPlayed'] as Map<String, dynamic>),
    );

Map<String, dynamic> _$PlayHistoryStatsToJson(_PlayHistoryStats instance) =>
    <String, dynamic>{
      'totalPlays': instance.totalPlays,
      'uniqueTracks': instance.uniqueTracks,
      'totalDuration': instance.totalDuration,
      'lastPlayed': instance.lastPlayed,
    };

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 播放历史 ViewModel
///
/// 负责播放历史记录的状态管理，直接从 SQLite 加载并监听 Stream 增量更新。

@ProviderFor(HistoryViewModel)
final historyViewModelProvider = HistoryViewModelProvider._();

/// 播放历史 ViewModel
///
/// 负责播放历史记录的状态管理，直接从 SQLite 加载并监听 Stream 增量更新。
final class HistoryViewModelProvider
    extends $AsyncNotifierProvider<HistoryViewModel, HistoryState> {
  /// 播放历史 ViewModel
  ///
  /// 负责播放历史记录的状态管理，直接从 SQLite 加载并监听 Stream 增量更新。
  HistoryViewModelProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'historyViewModelProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$historyViewModelHash();

  @$internal
  @override
  HistoryViewModel create() => HistoryViewModel();
}

String _$historyViewModelHash() => r'1968ba3d89c766da211d081313b272d4f065bca9';

/// 播放历史 ViewModel
///
/// 负责播放历史记录的状态管理，直接从 SQLite 加载并监听 Stream 增量更新。

abstract class _$HistoryViewModel extends $AsyncNotifier<HistoryState> {
  FutureOr<HistoryState> build();
  @$mustCallSuper
  @override
  void runBuild() {
    final ref = this.ref as $Ref<AsyncValue<HistoryState>, HistoryState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<HistoryState>, HistoryState>,
              AsyncValue<HistoryState>,
              Object?,
              Object?
            >;
    element.handleCreate(ref, build);
  }
}

/// 历史状态 Provider - 用于 UI 层监听状态

@ProviderFor(historyState)
final historyStateProvider = HistoryStateProvider._();

/// 历史状态 Provider - 用于 UI 层监听状态

final class HistoryStateProvider
    extends $FunctionalProvider<HistoryState, HistoryState, HistoryState>
    with $Provider<HistoryState> {
  /// 历史状态 Provider - 用于 UI 层监听状态
  HistoryStateProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'historyStateProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$historyStateHash();

  @$internal
  @override
  $ProviderElement<HistoryState> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  HistoryState create(Ref ref) {
    return historyState(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(HistoryState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<HistoryState>(value),
    );
  }
}

String _$historyStateHash() => r'3c2e928bef3fd5a504a5242c821a29702d84e2fa';
