import 'dart:io';

// ========== Core Imports ==========
import 'package:listenvision/core/storage/shared_storage_service.dart';
import 'package:listenvision/core/utils/app_logger.dart';

// ========== Framework Imports ==========
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:media_kit/media_kit.dart';
import 'app.dart';

/// 应用入口
///
/// 初始化顺序：
/// 1. WidgetsFlutterBinding & MediaKit（音频播放库底层引擎）
/// 2. 日志系统（最先初始化，确保全局错误处理器可用）
/// 3. 全局异常捕获（FlutterError & PlatformDispatcher）
/// 4. 桌面数据库工厂（sqfliteFfiInit + databaseFactoryFfi）
/// 5. 共享存储服务初始化
/// 6. runApp (ProviderScope 包裹)
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // ========== 1. 日志系统（最先初始化）==========
  await AppLogger.instance.initialize();

  // ========== 2. 全局异常捕获 ==========
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    AppLogger.error(
      'FlutterError',
      details.exceptionAsString(),
      error: details.exception,
      stackTrace: details.stack,
    );
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    AppLogger.error('Main', '未捕获的错误', error: error, stackTrace: stack);
    return true;
  };

  // ========== 3. 桌面平台数据库工厂 ==========
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  // ========== 4. 初始化共享存储服务 ==========
  await SharedStorageService.init();

  // ========== 5. 启动应用 ==========
  runApp(const ProviderScope(child: App()));
}
