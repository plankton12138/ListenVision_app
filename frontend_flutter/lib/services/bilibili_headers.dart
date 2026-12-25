const Map<String, String> bilibiliHeaders = {
  'Referer': 'https://www.bilibili.com/',
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
};

/// 标准化 B 站资源 URL，统一升级为 HTTPS
///
/// 同时处理协议相对地址（`//...`）和明文 HTTP（`http://...`），
/// 避免 Android 9+ 默认禁止明文流量导致图片或音频无法加载。
String normalizeBilibiliUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('//')) {
    return 'https:$trimmed';
  }
  if (trimmed.length >= 7 &&
      trimmed.substring(0, 7).toLowerCase() == 'http://') {
    return 'https://${trimmed.substring(7)}';
  }
  return trimmed;
}

/// 解析 B 站时长字段为秒数
///
/// 兼容 `int`、`num`、纯数字字符串（`"245"`）、`"MM:SS"` 和 `"HH:MM:SS"`，
/// 对 null 或非法格式安全返回 0，不抛出异常。
int parseBilibiliDuration(dynamic duration) {
  if (duration == null) return 0;

  if (duration is int) {
    return duration < 0 ? 0 : duration;
  }

  if (duration is num) {
    if (!duration.isFinite || duration < 0) return 0;
    return duration.toInt();
  }

  if (duration is String) {
    final trimmed = duration.trim();
    if (trimmed.isEmpty) return 0;

    final directInt = int.tryParse(trimmed);
    if (directInt != null) {
      return directInt < 0 ? 0 : directInt;
    }

    final directDouble = double.tryParse(trimmed);
    if (directDouble != null && directDouble.isFinite) {
      return directDouble < 0 ? 0 : directDouble.toInt();
    }

    final parts = trimmed.split(':');
    if (parts.length == 2) {
      final minutes = int.tryParse(parts[0].trim());
      final seconds = int.tryParse(parts[1].trim());
      if (minutes != null && seconds != null && minutes >= 0 && seconds >= 0) {
        return minutes * 60 + seconds;
      }
    } else if (parts.length == 3) {
      final hours = int.tryParse(parts[0].trim());
      final minutes = int.tryParse(parts[1].trim());
      final seconds = int.tryParse(parts[2].trim());
      if (hours != null &&
          minutes != null &&
          seconds != null &&
          hours >= 0 &&
          minutes >= 0 &&
          seconds >= 0) {
        return hours * 3600 + minutes * 60 + seconds;
      }
    }
  }

  return 0;
}
