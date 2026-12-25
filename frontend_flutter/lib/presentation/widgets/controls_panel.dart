import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:listenvision/presentation/widgets/volume_slider.dart';
import 'package:listenvision/presentation/widgets/speed_button.dart';
import 'package:listenvision/core/utils/app_logger.dart';
import 'package:listenvision/presentation/providers.dart';

/// 播放控制面板组件
///
/// 显示播放进度、时间显示和控制按钮（上一曲、播放/暂停、下一曲）
class ControlsPanel extends ConsumerWidget {
  const ControlsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playerState = ref.watch(playbackControlsProvider);
    final playerViewModel = ref.read(playbackViewModelProvider.notifier);

    // 无播放内容时显示提示
    if (playerState.currentPlayable == null) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(
          child: Text(
            '暂无播放内容',
            style: TextStyle(color: Colors.grey, fontSize: 16),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        // 时间显示与进度条（拖拽期间本地暂存进度，松手时触发 seek）
        const _ControlsProgressSection(),
        // 控制按钮
        _buildControlButtons(context, ref, playerState, playerViewModel),
      ],
    );
  }

  /// 播放上一首
  void _playPrevious(BuildContext context, WidgetRef ref) {
    final playbackNotifier = ref.read(playbackViewModelProvider.notifier);
    playbackNotifier.previous();
  }

  /// 播放下一首
  void _playNext(BuildContext context, WidgetRef ref) {
    final playbackNotifier = ref.read(playbackViewModelProvider.notifier);
    playbackNotifier.next();
  }

  /// 构建控制按钮
  Widget _buildControlButtons(
    BuildContext context,
    WidgetRef ref,
    playerState,
    playerViewModel,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 第一行：播放控制按钮
        Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              icon: const Icon(Icons.skip_previous),
              iconSize: 45,
              onPressed: () {
                AppLogger.logButtonClick('上一首', 'ControlsPanel');
                _playPrevious(context, ref);
              },
            ),
            IconButton(
              icon: Icon(
                playerState.isPlaying ? Icons.pause : Icons.play_arrow,
              ),
              iconSize: 45,
              onPressed: () {
                AppLogger.logButtonClick(
                  playerState.isPlaying ? '暂停' : '播放',
                  'ControlsPanel',
                );
                playerViewModel.togglePlayPause();
              },
            ),
            IconButton(
              icon: const Icon(Icons.skip_next),
              iconSize: 45,
              onPressed: () {
                AppLogger.logButtonClick('下一首', 'ControlsPanel');
                _playNext(context, ref);
              },
            ),
          ],
        ),

        const SizedBox(height: 16),

        // 第二行：Phase 3B 播放控制（音量和倍速）
        Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: const [
            // 音量滑块
            VolumeSlider(),

            SizedBox(width: 24),

            // 倍速按钮
            SpeedButton(),
          ],
        ),
      ],
    );
  }
}

/// 播放时间显示与进度条（拖拽期间本地暂存，松手时触发 seek）
class _ControlsProgressSection extends ConsumerStatefulWidget {
  const _ControlsProgressSection();

  @override
  ConsumerState<_ControlsProgressSection> createState() =>
      _ControlsProgressSectionState();
}

class _ControlsProgressSectionState
    extends ConsumerState<_ControlsProgressSection> {
  double? _dragSeconds;

  @override
  Widget build(BuildContext context) {
    final playerState = ref.watch(playbackViewModelProvider);
    final playerViewModel = ref.read(playbackViewModelProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTimeDisplay(context, playerState),
        _buildProgressBar(context, playerState, playerViewModel),
      ],
    );
  }

  /// 构建时间显示
  Widget _buildTimeDisplay(BuildContext context, PlaybackState playerState) {
    final duration = playerState.duration ?? Duration.zero;
    final position = _dragSeconds != null
        ? Duration(seconds: _dragSeconds!.round())
        : playerState.position;
    final hasValidDuration = duration > Duration.zero;
    final hasValidPosition = position >= Duration.zero;
    final hasPlaybackProgress =
        hasValidPosition &&
        (position > Duration.zero ||
            playerState.isPlaying ||
            _dragSeconds != null);

    // 优先显示错误状态
    if (playerState.errorMessage != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 16),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              playerState.errorMessage!.isNotEmpty
                  ? playerState.errorMessage!
                  : '播放失败',
              style: const TextStyle(color: Colors.red),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    }

    if (hasValidDuration && hasPlaybackProgress) {
      return Text(
        '${position.toString().split('.')[0]} / '
        '${duration.toString().split('.')[0]}',
      );
    }

    if (!hasValidDuration && hasPlaybackProgress) {
      return Text('${position.toString().split('.')[0]} / --:--');
    }

    if (playerState.isLoading) {
      return const Text('加载中...', style: TextStyle(color: Colors.blue));
    }

    if (playerState.isCompleted && !hasValidDuration) {
      return const Text('播放完成', style: TextStyle(color: Colors.green));
    }

    if (playerState.currentPlayable == null) {
      return const Text('就绪', style: TextStyle(color: Colors.grey));
    }

    return Text(
      '${position.toString().split('.')[0]} / '
      '${duration.toString().split('.')[0]}',
    );
  }

  /// 构建进度条
  Widget _buildProgressBar(
    BuildContext context,
    PlaybackState playerState,
    dynamic playerViewModel,
  ) {
    final duration = playerState.duration ?? Duration.zero;
    final durationSec = duration.inSeconds;
    final positionSec = playerState.position.inSeconds;
    final hasValidDuration = durationSec > 0;

    // 钳位到 [0, durationSec]，避免超出时长时跳回 0.0
    final maxSec = durationSec.toDouble();
    final effectiveSec = _dragSeconds ?? positionSec.toDouble();
    final safeValue = hasValidDuration ? effectiveSec.clamp(0.0, maxSec) : 0.0;

    if (playerState.errorMessage != null) {
      return SizedBox(
        height: 48,
        child: Center(
          child: TextButton.icon(
            onPressed: () {
              AppLogger.logButtonClick('重试', 'ControlsPanel');
              if (playerState.currentPlayable != null) {
                playerViewModel.play(playerState.currentPlayable!);
              }
            },
            icon: const Icon(Icons.refresh, color: Colors.blue),
            label: const Text('点击重试', style: TextStyle(color: Colors.blue)),
          ),
        ),
      );
    }

    if (hasValidDuration) {
      return Slider(
        value: safeValue,
        min: 0,
        max: maxSec,
        activeColor: Colors.green,
        inactiveColor: Colors.grey,
        onChanged: (value) {
          setState(() {
            _dragSeconds = value.clamp(0.0, maxSec);
          });
        },
        onChangeEnd: (value) {
          final clampedSec = value.clamp(0.0, maxSec).round();
          AppLogger.logButtonClick(
            '进度条',
            'ControlsPanel',
            parameters: {'position': clampedSec},
          );
          setState(() {
            _dragSeconds = null;
          });
          playerViewModel.seek(Duration(seconds: clampedSec));
        },
      );
    }

    if (playerState.isLoading) {
      return const SizedBox(
        height: 24,
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    return const Slider(
      value: 0,
      min: 0,
      max: 1.0,
      activeColor: Colors.green,
      inactiveColor: Colors.grey,
      onChanged: null,
    );
  }
}
