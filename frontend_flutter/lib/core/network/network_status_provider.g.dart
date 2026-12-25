// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'network_status_provider.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 网络状态 Provider
///
/// 实时监测网络连接状态，使用 connectivity_plus 插件
/// 支持监听网络类型变化（WiFi/移动数据/无网络等）

@ProviderFor(NetworkStatusNotifier)
final networkStatusProvider = NetworkStatusNotifierProvider._();

/// 网络状态 Provider
///
/// 实时监测网络连接状态，使用 connectivity_plus 插件
/// 支持监听网络类型变化（WiFi/移动数据/无网络等）
final class NetworkStatusNotifierProvider
    extends $AsyncNotifierProvider<NetworkStatusNotifier, NetworkStatus> {
  /// 网络状态 Provider
  ///
  /// 实时监测网络连接状态，使用 connectivity_plus 插件
  /// 支持监听网络类型变化（WiFi/移动数据/无网络等）
  NetworkStatusNotifierProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'networkStatusProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$networkStatusNotifierHash();

  @$internal
  @override
  NetworkStatusNotifier create() => NetworkStatusNotifier();
}

String _$networkStatusNotifierHash() =>
    r'bf48b09c70368d9070c43eb384ae1fe982aeaaf6';

/// 网络状态 Provider
///
/// 实时监测网络连接状态，使用 connectivity_plus 插件
/// 支持监听网络类型变化（WiFi/移动数据/无网络等）

abstract class _$NetworkStatusNotifier extends $AsyncNotifier<NetworkStatus> {
  FutureOr<NetworkStatus> build();
  @$mustCallSuper
  @override
  void runBuild() {
    final ref = this.ref as $Ref<AsyncValue<NetworkStatus>, NetworkStatus>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<NetworkStatus>, NetworkStatus>,
              AsyncValue<NetworkStatus>,
              Object?,
              Object?
            >;
    element.handleCreate(ref, build);
  }
}

/// 网络连接状态 Provider
///
/// 只返回是否已连接，方便简单场景使用

@ProviderFor(isNetworkConnected)
final isNetworkConnectedProvider = IsNetworkConnectedProvider._();

/// 网络连接状态 Provider
///
/// 只返回是否已连接，方便简单场景使用

final class IsNetworkConnectedProvider
    extends $FunctionalProvider<bool, bool, bool>
    with $Provider<bool> {
  /// 网络连接状态 Provider
  ///
  /// 只返回是否已连接，方便简单场景使用
  IsNetworkConnectedProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'isNetworkConnectedProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$isNetworkConnectedHash();

  @$internal
  @override
  $ProviderElement<bool> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  bool create(Ref ref) {
    return isNetworkConnected(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$isNetworkConnectedHash() =>
    r'8b9c38bab6943920cd9f5bbee37ae1bb25df9537';

/// 网络连接类型 Provider
///
/// 返回具体的连接类型，可能为 null（加载中或错误）

@ProviderFor(networkConnectionType)
final networkConnectionTypeProvider = NetworkConnectionTypeProvider._();

/// 网络连接类型 Provider
///
/// 返回具体的连接类型，可能为 null（加载中或错误）

final class NetworkConnectionTypeProvider
    extends
        $FunctionalProvider<
          NetworkConnectionType?,
          NetworkConnectionType?,
          NetworkConnectionType?
        >
    with $Provider<NetworkConnectionType?> {
  /// 网络连接类型 Provider
  ///
  /// 返回具体的连接类型，可能为 null（加载中或错误）
  NetworkConnectionTypeProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'networkConnectionTypeProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$networkConnectionTypeHash();

  @$internal
  @override
  $ProviderElement<NetworkConnectionType?> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  NetworkConnectionType? create(Ref ref) {
    return networkConnectionType(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(NetworkConnectionType? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<NetworkConnectionType?>(value),
    );
  }
}

String _$networkConnectionTypeHash() =>
    r'3869fd638f1943c684f5d0ade651a18675adb3db';

/// 网络状态描述 Provider
///
/// 返回用户友好的连接描述文本

@ProviderFor(networkConnectionDescription)
final networkConnectionDescriptionProvider =
    NetworkConnectionDescriptionProvider._();

/// 网络状态描述 Provider
///
/// 返回用户友好的连接描述文本

final class NetworkConnectionDescriptionProvider
    extends $FunctionalProvider<String, String, String>
    with $Provider<String> {
  /// 网络状态描述 Provider
  ///
  /// 返回用户友好的连接描述文本
  NetworkConnectionDescriptionProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'networkConnectionDescriptionProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$networkConnectionDescriptionHash();

  @$internal
  @override
  $ProviderElement<String> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  String create(Ref ref) {
    return networkConnectionDescription(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(String value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<String>(value),
    );
  }
}

String _$networkConnectionDescriptionHash() =>
    r'5431ae6ad3db6c1cbe68c51343858c7fd75eaed8';
