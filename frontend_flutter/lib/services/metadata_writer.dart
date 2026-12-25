import 'dart:io';
import 'dart:typed_data';
import 'package:metadata_god/metadata_god.dart';
import '../core/utils/app_logger.dart';

/// 音频元数据
class AudioMetadata {
  final String title;
  final String artist;
  final String? album;
  final File? coverFile;

  AudioMetadata({
    required this.title,
    required this.artist,
    this.album,
    this.coverFile,
  });
}

/// 元数据写入结果
class MetadataWriteResult {
  final bool success;
  final String? error;

  MetadataWriteResult({
    required this.success,
    this.error,
  });
}

/// 使用 metadata_god 写入音频元数据
///
/// 功能：
/// 1. 写入标题、艺术家、专辑等文本元数据
/// 2. 嵌入封面图片
/// 3. 支持 M4A/MP3 格式
class MetadataWriter {
  static bool _initialized = false;

  /// 根据图片魔数检测 MIME 类型
  static String detectImageMimeType(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return 'image/gif';
    }
    return 'image/jpeg';
  }

  /// 初始化 metadata_god
  static Future<void> ensureInitialized() async {
    if (!_initialized) {
      MetadataGod.initialize(); // 返回 void，不需要 await
      _initialized = true;
      AppLogger.info('MetadataWriter', 'metadata_god 初始化完成');
    }
  }

  /// 写入元数据到音频文件
  ///
  /// [filePath] 音频文件路径
  /// [metadata] 元数据
  static Future<MetadataWriteResult> writeMetadata({
    required String filePath,
    required AudioMetadata metadata,
  }) async {
    try {
      await ensureInitialized();

      AppLogger.info('MetadataWriter', '开始写入元数据: $filePath');

      // 构建封面对象
      Picture? picture;
      if (metadata.coverFile != null) {
        if (await metadata.coverFile!.exists()) {
          final imageData = await metadata.coverFile!.readAsBytes();
          if (imageData.isNotEmpty) {
            final mimeType = detectImageMimeType(imageData);
            picture = Picture(
              data: imageData,
              mimeType: mimeType,
            );
            AppLogger.info(
              'MetadataWriter',
              '封面图片大小: ${imageData.length} bytes, MIME: $mimeType',
            );
          }
        }
      }

      // 写入元数据（使用 metadata_god 1.0+ API）
      await MetadataGod.writeMetadata(
        file: filePath,
        metadata: Metadata(
          title: metadata.title,
          artist: metadata.artist,
          album: metadata.album,
          picture: picture,
        ),
      );

      AppLogger.info('MetadataWriter', '元数据写入成功');

      return MetadataWriteResult(success: true);
    } catch (e) {
      AppLogger.error('MetadataWriter', '元数据写入失败: $e');
      return MetadataWriteResult(
        success: false,
        error: e.toString(),
      );
    }
  }

  /// 读取音频文件元数据
  static Future<Metadata?> readMetadata(String filePath) async {
    try {
      await ensureInitialized();
      return await MetadataGod.readMetadata(file: filePath);
    } catch (e) {
      AppLogger.error('MetadataWriter', '读取元数据失败: $e');
      return null;
    }
  }
}
