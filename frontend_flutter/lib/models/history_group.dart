import 'play_history.dart';

/// 播放历史分组
///
/// 用于将播放历史按时间分组显示
class HistoryGroup {
  /// 分组标签（如"刚刚"、"今天"、"昨天"等）
  final String label;

  /// 该分组的播放历史列表
  final List<PlayHistory> items;

  const HistoryGroup({
    required this.label,
    required this.items,
  });

  /// 按时间分组
  ///
  /// 将播放历史按时间分为：
  /// - 刚刚（1小时内）
  /// - 今天
  /// - 昨天
  /// - 更早（按真实日期倒序显示）
  static List<HistoryGroup> groupByTime(
    List<PlayHistory> history, {
    DateTime? now,
  }) {
    final reference = now ?? DateTime.now();
    final todayUtc = DateTime.utc(
      reference.year,
      reference.month,
      reference.day,
    );
    final groups = <String, List<PlayHistory>>{};
    final groupDates = <String, DateTime>{};

    for (final item in history) {
      final playedAt = item.playedAt;
      final playedDayUtc = DateTime.utc(
        playedAt.year,
        playedAt.month,
        playedAt.day,
      );
      final diff = reference.difference(playedAt);
      final dayDiff = todayUtc.difference(playedDayUtc).inDays;

      String key;
      if (diff.isNegative) {
        // 防御未来时间戳（例如系统时钟回拨），避免误入 "刚刚" 或 "昨天"
        key = dayDiff == 0
            ? '刚刚'
            : '${playedAt.year}年${playedAt.month}月${playedAt.day}日';
      } else if (diff.inMinutes < 60) {
        key = '刚刚';
      } else if (dayDiff == 0) {
        key = '今天';
      } else if (dayDiff == 1) {
        key = '昨天';
      } else {
        key = '${playedAt.year}年${playedAt.month}月${playedAt.day}日';
      }

      groups.putIfAbsent(key, () => []).add(item);
      final existingDate = groupDates[key];
      if (existingDate == null || playedDayUtc.isAfter(existingDate)) {
        groupDates[key] = playedDayUtc;
      }
    }

    // 定义相对时间标签排序顺序
    const order = ['刚刚', '今天', '昨天'];

    final sortedEntries = groups.entries.toList()
      ..sort((a, b) {
        final aIndex = order.indexOf(a.key);
        final bIndex = order.indexOf(b.key);
        if (aIndex >= 0 && bIndex >= 0) return aIndex.compareTo(bIndex);
        if (aIndex >= 0) return -1;
        if (bIndex >= 0) return 1;
        final aDate = groupDates[a.key]!;
        final bDate = groupDates[b.key]!;
        return bDate.compareTo(aDate);
      });

    return sortedEntries
        .map((e) => HistoryGroup(label: e.key, items: e.value))
        .toList();
  }

  /// 分组中的歌曲数量
  int get count => items.length;
}
