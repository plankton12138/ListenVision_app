import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:listenvision/presentation/providers.dart';

/// 音量滑块组件
///
/// 允许用户调节播放音量（0.0 - 1.0，即 0% - 100%）
class VolumeSlider extends ConsumerStatefulWidget {
  const VolumeSlider({super.key});

  @override
  ConsumerState<VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends ConsumerState<VolumeSlider> {
  double? _dragVolume;

  @override
  Widget build(BuildContext context) {
    final volume = ref.watch(playbackViewModelProvider.select((s) => s.volume));
    final displayVolume = (_dragVolume ?? volume).clamp(0.0, 1.0);
    final volumePercent = (displayVolume * 100).round();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 音量减小图标
        const Icon(Icons.remove, size: 20),
        const SizedBox(width: 8),

        // 音量滑块
        SizedBox(
          width: 120,
          child: Slider(
            value: displayVolume,
            min: 0.0,
            max: 1.0,
            divisions: 20,
            label: '$volumePercent%',
            activeColor: Theme.of(context).colorScheme.primary,
            onChanged: (value) {
              setState(() {
                _dragVolume = value.clamp(0.0, 1.0);
              });
            },
            onChangeEnd: (value) {
              final clamped = value.clamp(0.0, 1.0);
              setState(() {
                _dragVolume = null;
              });
              ref.read(playbackViewModelProvider.notifier).setVolume(clamped);
            },
          ),
        ),

        const SizedBox(width: 8),

        // 音量增大图标
        const Icon(Icons.add, size: 20),
        const SizedBox(width: 4),

        // 音量百分比文本
        Text(
          '$volumePercent%',
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
      ],
    );
  }
}
