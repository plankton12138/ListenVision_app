import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/bilibili_headers.dart';

/// 图片缓存工具类
///
/// 使用 cached_network_image 提供图片缓存功能
/// 减少网络请求，提升加载速度，降低流量消耗
/// 从 utils/image_helper.dart 迁移到 core/utils/
class ImageHelper {
  /// 与网络封面现有调用兼容，统一磁盘缓存及解码尺寸。
  static Widget networkImage(
    String url, {
    double? width,
    double? height,
    BoxFit fit = BoxFit.cover,
    ImageErrorWidgetBuilder? errorBuilder,
  }) => cachedNetworkImage(
    url,
    width: width,
    height: height,
    fit: fit,
    errorBuilder: errorBuilder,
  );

  /// 返回标准化后的图片 URL（纯前端架构：统一升级为 HTTPS）
  static String convertToProxyUrl(String url) {
    return normalizeBilibiliUrl(url);
  }

  /// 缓存的网络图片
  ///
  /// [imageUrl] 图片URL
  /// [width] 图片宽度
  /// [height] 图片高度
  /// [fit] 填充方式
  /// [placeholder] 加载中的占位widget
  /// [errorWidget] 加载失败的错误widget
  static Widget cachedNetworkImage(
    String imageUrl, {
    double? width,
    double? height,
    BoxFit fit = BoxFit.cover,
    Widget? placeholder,
    Widget? errorWidget,
    ImageErrorWidgetBuilder? errorBuilder,
  }) {
    // 标准化为 HTTPS URL，兼容 B 站协议相对路径与明文 HTTP
    final url = convertToProxyUrl(imageUrl);

    return LayoutBuilder(
      builder: (context, constraints) {
        final ratio = MediaQuery.devicePixelRatioOf(context);
        int? pixels(double? explicit, double available) {
          final logical = (explicit != null && explicit.isFinite)
              ? explicit
              : (available.isFinite ? available : null);
          if (logical == null ||
              logical <= 0 ||
              !ratio.isFinite ||
              ratio <= 0) {
            return null;
          }
          return (logical * ratio).ceil().clamp(1, 2048);
        }

        // 仅设置单一维度的内存解码尺寸（宽度受限时只传 memCacheWidth，否则传 memCacheHeight），
        // 避免同时传入两个维度导致 16:9 封面在解码阶段被强制拉伸变形。
        final cacheWidth = pixels(width, constraints.maxWidth);
        final cacheHeight = cacheWidth == null
            ? pixels(height, constraints.maxHeight)
            : null;

        return CachedNetworkImage(
          imageUrl: url,
          httpHeaders: bilibiliHeaders,
          width: width,
          height: height,
          fit: fit,
          placeholder: placeholder != null
              ? (context, url) => placeholder
              : (context, url) => Container(
                  width: width,
                  height: height,
                  color: Colors.grey[300],
                  child: const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
          errorWidget: (context, url, error) =>
              errorBuilder?.call(context, error, StackTrace.empty) ??
              errorWidget ??
              Container(
                width: width,
                height: height,
                color: Colors.grey[300],
                child: const Icon(Icons.broken_image, color: Colors.grey),
              ),
          memCacheWidth: cacheWidth,
          memCacheHeight: cacheHeight,
          maxWidthDiskCache: 2048,
          maxHeightDiskCache: 2048,
        );
      },
    );
  }

  /// 带圆角的缓存网络图片
  static Widget cachedNetworkImageWithRadius(
    String imageUrl, {
    double? width,
    double? height,
    BoxFit fit = BoxFit.cover,
    double borderRadius = 8.0,
    Widget? placeholder,
    Widget? errorWidget,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: cachedNetworkImage(
        imageUrl,
        width: width,
        height: height,
        fit: fit,
        placeholder: placeholder,
        errorWidget: errorWidget,
      ),
    );
  }

  /// 歌单封面图片（带默认图标）
  static Widget playlistCover(
    String? imageUrl, {
    double? width,
    double? height,
  }) {
    if (imageUrl == null || imageUrl.isEmpty) {
      return Container(
        width: width ?? 100,
        height: height ?? 80,
        color: Colors.grey[300],
        child: const Icon(Icons.playlist_play, size: 32, color: Colors.grey),
      );
    }

    return cachedNetworkImageWithRadius(
      imageUrl,
      width: width ?? 100,
      height: height ?? 80,
      borderRadius: 4,
    );
  }

  /// 视频封面图片（带默认图标）
  static Widget videoCover(String? imageUrl, {double? width, double? height}) {
    if (imageUrl == null || imageUrl.isEmpty) {
      return Container(
        width: width ?? 100,
        height: height ?? 70,
        color: Colors.grey[300],
        child: const Icon(Icons.broken_image, size: 32, color: Colors.grey),
      );
    }

    return cachedNetworkImageWithRadius(
      imageUrl,
      width: width ?? 100,
      height: height ?? 70,
      borderRadius: 4,
    );
  }
}
