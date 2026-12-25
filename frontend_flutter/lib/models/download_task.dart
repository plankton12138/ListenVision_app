/// 下载状态枚举
enum DownloadStatus {
  pending,
  downloading,
  paused,
  stalled,
  completed,
  failed,
}

/// 下载状态扩展方法
extension DownloadStatusExtension on DownloadStatus {
  String get value {
    switch (this) {
      case DownloadStatus.pending:
        return 'pending';
      case DownloadStatus.downloading:
        return 'downloading';
      case DownloadStatus.paused:
        return 'paused';
      case DownloadStatus.stalled:
        return 'stalled';
      case DownloadStatus.completed:
        return 'completed';
      case DownloadStatus.failed:
        return 'failed';
    }
  }

  static DownloadStatus fromString(String? value) {
    switch (value) {
      case 'pending':
        return DownloadStatus.pending;
      case 'downloading':
        return DownloadStatus.downloading;
      case 'paused':
        return DownloadStatus.paused;
      case 'stalled':
        return DownloadStatus.stalled;
      case 'completed':
        return DownloadStatus.completed;
      case 'failed':
        return DownloadStatus.failed;
      default:
        return DownloadStatus.pending;
    }
  }
}

const Object _unset = Object();

/// 下载任务实体
class DownloadTask {
  final int? id;
  final int? trackId;
  final String url;
  final String savePath;
  final int downloadedBytes;
  final int totalBytes;
  final DownloadStatus status;
  final String? originalUrl;
  final String? title;
  final String? artist;
  final String? albumTitle;
  final String? coverUrl;
  final String? bvid;
  final int? cid; // B站分P ID（单P为null）
  final String? errorMessage;
  final String? tempFilePath; // 临时文件路径（断点续传使用）
  final String? etag; // ETag 用于验证文件是否更改
  final String? lastModified; // Last-Modified 头
  // SSE 相关字段已移除：
  // - requestId (服务器分配的请求ID - 不再需要)
  // - resumeToken (断点续传令牌 - 不再需要)
  // - lastHeartbeatAt (最后心跳时间 - 不再需要)
  final DateTime? lastProgressAt;
  final int retryCount;
  final String? lastError;
  final bool userPaused;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? completedAt;

  const DownloadTask({
    this.id,
    this.trackId,
    required this.url,
    required this.savePath,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.status = DownloadStatus.pending,
    this.originalUrl,
    this.title,
    this.artist,
    this.albumTitle,
    this.coverUrl,
    this.bvid,
    this.cid,
    this.errorMessage,
    this.tempFilePath,
    this.etag,
    this.lastModified,
    this.lastProgressAt,
    this.retryCount = 0,
    this.lastError,
    this.userPaused = false,
    this.createdAt,
    this.updatedAt,
    this.completedAt,
  });

  /// 进度百分比
  double get progressPercentage {
    if (totalBytes <= 0) return 0.0;
    return (downloadedBytes / totalBytes * 100).clamp(0.0, 100.0);
  }

  /// 是否正在进行中
  bool get isActive =>
      status == DownloadStatus.pending || status == DownloadStatus.downloading;

  /// 是否已完成
  bool get isCompleted => status == DownloadStatus.completed;

  /// 是否已失败
  bool get isFailed => status == DownloadStatus.failed;

  /// 是否已卡死
  bool get isStalled => status == DownloadStatus.stalled;

  /// 从 Map 创建
  factory DownloadTask.fromMap(Map<String, dynamic> map) {
    return DownloadTask(
      id: map['id'] as int?,
      trackId: map['track_id'] as int?,
      url: map['url'] as String? ?? '',
      savePath: map['save_path'] as String? ?? '',
      downloadedBytes: map['downloaded_bytes'] as int? ?? 0,
      totalBytes: map['total_bytes'] as int? ?? 0,
      status: DownloadStatusExtension.fromString(map['status'] as String?),
      originalUrl: map['original_url'] as String?,
      title: map['title'] as String?,
      artist: map['artist'] as String?,
      albumTitle: map['album_title'] as String?,
      coverUrl: map['cover_url'] as String?,
      bvid: map['bvid'] as String?,
      cid: map['cid'] as int?,
      errorMessage: map['error_message'] as String?,
      tempFilePath: map['temp_file_path'] as String?,
      etag: map['etag'] as String?,
      lastModified: map['last_modified'] as String?,
      // 兼容旧数据库中的字段（如果存在则忽略）
      // requestId: map['request_id'] as String?,
      // resumeToken: map['resume_token'] as String?,
      // lastHeartbeatAt: ...,
      lastProgressAt: map['last_progress_at'] != null
          ? DateTime.tryParse(map['last_progress_at'] as String)
          : null,
      retryCount: map['retry_count'] as int? ?? 0,
      lastError: map['last_error'] as String?,
      userPaused: (map['user_paused'] as int? ?? 0) == 1,
      createdAt: map['created_at'] != null
          ? DateTime.tryParse(map['created_at'] as String)
          : null,
      updatedAt: map['updated_at'] != null
          ? DateTime.tryParse(map['updated_at'] as String)
          : null,
      completedAt: map['completed_at'] != null
          ? DateTime.tryParse(map['completed_at'] as String)
          : null,
    );
  }

  /// 转换为 Map
  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      if (trackId != null) 'track_id': trackId,
      'url': url,
      'save_path': savePath,
      'downloaded_bytes': downloadedBytes,
      'total_bytes': totalBytes,
      'status': status.value,
      if (originalUrl != null) 'original_url': originalUrl,
      if (title != null) 'title': title,
      if (artist != null) 'artist': artist,
      if (albumTitle != null) 'album_title': albumTitle,
      if (coverUrl != null) 'cover_url': coverUrl,
      if (bvid != null) 'bvid': bvid,
      if (cid != null) 'cid': cid,
      if (errorMessage != null) 'error_message': errorMessage,
      if (tempFilePath != null) 'temp_file_path': tempFilePath,
      if (etag != null) 'etag': etag,
      if (lastModified != null) 'last_modified': lastModified,
      if (lastProgressAt != null)
        'last_progress_at': lastProgressAt!.toIso8601String(),
      'retry_count': retryCount,
      if (lastError != null) 'last_error': lastError,
      'user_paused': userPaused ? 1 : 0,
      if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
      if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
      if (completedAt != null) 'completed_at': completedAt!.toIso8601String(),
    };
  }

  /// 创建副本，允许修改或显式清空（传入 null）任意可空字段
  DownloadTask copyWith({
    Object? id = _unset,
    Object? trackId = _unset,
    String? url,
    String? savePath,
    int? downloadedBytes,
    int? totalBytes,
    DownloadStatus? status,
    Object? originalUrl = _unset,
    Object? title = _unset,
    Object? artist = _unset,
    Object? albumTitle = _unset,
    Object? coverUrl = _unset,
    Object? bvid = _unset,
    Object? cid = _unset,
    Object? errorMessage = _unset,
    Object? tempFilePath = _unset,
    Object? etag = _unset,
    Object? lastModified = _unset,
    Object? lastProgressAt = _unset,
    int? retryCount,
    Object? lastError = _unset,
    bool? userPaused,
    Object? createdAt = _unset,
    Object? updatedAt = _unset,
    Object? completedAt = _unset,
  }) {
    return DownloadTask(
      id: identical(id, _unset) ? this.id : id as int?,
      trackId: identical(trackId, _unset) ? this.trackId : trackId as int?,
      url: url ?? this.url,
      savePath: savePath ?? this.savePath,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      status: status ?? this.status,
      originalUrl: identical(originalUrl, _unset)
          ? this.originalUrl
          : originalUrl as String?,
      title: identical(title, _unset) ? this.title : title as String?,
      artist: identical(artist, _unset) ? this.artist : artist as String?,
      albumTitle: identical(albumTitle, _unset)
          ? this.albumTitle
          : albumTitle as String?,
      coverUrl: identical(coverUrl, _unset)
          ? this.coverUrl
          : coverUrl as String?,
      bvid: identical(bvid, _unset) ? this.bvid : bvid as String?,
      cid: identical(cid, _unset) ? this.cid : cid as int?,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      tempFilePath: identical(tempFilePath, _unset)
          ? this.tempFilePath
          : tempFilePath as String?,
      etag: identical(etag, _unset) ? this.etag : etag as String?,
      lastModified: identical(lastModified, _unset)
          ? this.lastModified
          : lastModified as String?,
      lastProgressAt: identical(lastProgressAt, _unset)
          ? this.lastProgressAt
          : lastProgressAt as DateTime?,
      retryCount: retryCount ?? this.retryCount,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
      userPaused: userPaused ?? this.userPaused,
      createdAt: identical(createdAt, _unset)
          ? this.createdAt
          : createdAt as DateTime?,
      updatedAt: identical(updatedAt, _unset)
          ? this.updatedAt
          : updatedAt as DateTime?,
      completedAt: identical(completedAt, _unset)
          ? this.completedAt
          : completedAt as DateTime?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DownloadTask &&
        other.id == id &&
        other.trackId == trackId &&
        other.url == url &&
        other.savePath == savePath &&
        other.downloadedBytes == downloadedBytes &&
        other.totalBytes == totalBytes &&
        other.status == status &&
        other.originalUrl == originalUrl &&
        other.title == title &&
        other.artist == artist &&
        other.albumTitle == albumTitle &&
        other.coverUrl == coverUrl &&
        other.bvid == bvid &&
        other.cid == cid &&
        other.errorMessage == errorMessage &&
        other.tempFilePath == tempFilePath &&
        other.etag == etag &&
        other.lastModified == lastModified &&
        other.lastProgressAt == lastProgressAt &&
        other.retryCount == retryCount &&
        other.lastError == lastError &&
        other.userPaused == userPaused &&
        other.createdAt == createdAt &&
        other.updatedAt == updatedAt &&
        other.completedAt == completedAt;
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    trackId,
    url,
    savePath,
    downloadedBytes,
    totalBytes,
    status,
    originalUrl,
    title,
    artist,
    albumTitle,
    coverUrl,
    bvid,
    cid,
    errorMessage,
    tempFilePath,
    etag,
    lastModified,
    lastProgressAt,
    retryCount,
    lastError,
    userPaused,
    createdAt,
    updatedAt,
    completedAt,
  ]);
}
