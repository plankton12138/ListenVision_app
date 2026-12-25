import 'dart:convert';

import 'package:crypto/crypto.dart';

final RegExp _windowsDrivePattern = RegExp(r'^[a-zA-Z]:');
final RegExp _multiPSuffixPattern = RegExp(r'_p?(\d+)$');

bool _isWindowsPath(String filePath) {
  return filePath.contains('\\') || _windowsDrivePattern.hasMatch(filePath);
}

/// 本地音频统一业务 ID
///
/// 规则：local_{sha256(normalizedPath).substring(0, 16)}
/// - Windows 路径（含反斜杠或盘符）：统一分隔符为 "\\" 并转小写（大小写不敏感）
/// - Unix/Android 路径：保留原始大小写
String localIdFromPath(String filePath) {
  final normalized = _isWindowsPath(filePath)
      ? filePath.replaceAll('/', '\\').toLowerCase()
      : filePath;
  final digest = sha256.convert(utf8.encode(normalized)).toString();
  return 'local_${digest.substring(0, 16)}';
}

/// 生成规范的 B 站音轨 source_id（多 P 含 `_p<cid>` 后缀，单 P 为原始 bvid）
String bilibiliTrackSourceId(String bvid, {int? cid}) =>
    (cid != null && cid > 0) ? '${bvid}_p$cid' : bvid;

/// 从 source_id 提取原始 BVID（去掉尾部 `_p<digits>` 或 `_<digits>` 后缀）
String extractBvid(String sourceId) {
  if (sourceId.startsWith('local_')) return sourceId;
  return sourceId.replaceFirst(_multiPSuffixPattern, '');
}

/// 从 source_id 提取分 P 的 cid（支持尾部 `_p<digits>` 或 `_<digits>`），不存在则返回 null
int? extractCid(String sourceId) {
  if (sourceId.startsWith('local_')) return null;
  final match = _multiPSuffixPattern.firstMatch(sourceId);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}
