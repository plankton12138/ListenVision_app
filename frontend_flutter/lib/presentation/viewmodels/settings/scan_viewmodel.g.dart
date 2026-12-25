// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'scan_viewmodel.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(ScanViewModel)
final scanViewModelProvider = ScanViewModelProvider._();

final class ScanViewModelProvider
    extends $NotifierProvider<ScanViewModel, ScanState> {
  ScanViewModelProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'scanViewModelProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$scanViewModelHash();

  @$internal
  @override
  ScanViewModel create() => ScanViewModel();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ScanState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ScanState>(value),
    );
  }
}

String _$scanViewModelHash() => r'6f1ce12d3d04f87759061abdfba97c3c3d1ef2a3';

abstract class _$ScanViewModel extends $Notifier<ScanState> {
  ScanState build();
  @$mustCallSuper
  @override
  void runBuild() {
    final ref = this.ref as $Ref<ScanState, ScanState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ScanState, ScanState>,
              ScanState,
              Object?,
              Object?
            >;
    element.handleCreate(ref, build);
  }
}
