# ListenVision Flutter Client

> ListenVision 的 Flutter 客户端，采用 **纯本地无后端架构 + Riverpod 3 (Notifier / AsyncNotifier) + media_kit + SQLite**。

## 项目定位

客户端完全在本地运行，无需注册登录，也不依赖自建后端服务器，核心能力包括：

- B 站公开音频内容搜索、推荐浏览与在线流媒体播放（基于 `media_kit` + 自定义请求头）
- 断点续传下载管理（最多 3 并发任务）、下载完整性校验与离线优先播放
- 桌面端调用系统 `ffmpeg` 进行 M4A → MP3 格式转换；移动端直接保存 M4A 原始音频
- 本地音频文件导入与设备音频扫描（支持 MP3 / M4A / FLAC / WAV / OGG）
- 本地 SQLite 持久化歌单、「我喜欢」收藏、播放历史与播放队列
- Android 前台服务后台播放、锁屏与通知栏媒体控制
- 统一日志（`AppLogger`）、统一错误提示与网络状态监测

## 当前目录结构

```
frontend_flutter/
├── lib/
│   ├── core/
│   │   ├── constants/        # 应用、播放与存储常量
│   │   ├── errors/           # 异常体系定义
│   │   ├── models/           # 核心基础模型（网络状态等）
│   │   ├── network/          # DioClient、网络状态 Provider
│   │   ├── state/            # 通用状态辅助工具
│   │   ├── storage/          # SharedPreferences 本地存储封装
│   │   └── utils/            # AppLogger、权限、图片缓存、音频元数据等工具
│   ├── data/
│   │   ├── database/         # SQLite 数据库、迁移与各表 DAO
│   │   └── repositories/     # Repository 实现与 repository_providers.dart
│   ├── models/               # Freezed 不可变模型与播放实体
│   ├── presentation/
│   │   ├── providers.dart    # ViewModel 与 Provider 统一导出入口
│   │   ├── routes/           # go_router 路由配置
│   │   ├── theme/            # 浅色 / 深色主题定义
│   │   ├── utils/            # UI 错误提示辅助
│   │   ├── viewmodels/       # Riverpod 3 ViewModel（Notifier / AsyncNotifier）
│   │   ├── views/            # 页面视图（player / discovery / library / system）
│   │   └── widgets/          # 复用 UI 组件
│   ├── services/             # media_kit 播放器、B站 API、断点下载、系统 FFmpeg、媒体扫描、后台音频服务
│   ├── app.dart
│   └── main.dart
├── android/                  # Android 原生配置与 PlaybackService 前台服务
├── ios/                      # iOS 原生配置
├── windows/                  # Windows 桌面端工程
├── linux/                    # Linux 桌面端工程
├── macos/                    # macOS 桌面端工程
├── web/                      # Web 入口
├── test/                     # 单元测试与 Widget 测试
└── pubspec.yaml
```

## 关键约定

- **包名**：`listenvision`
- **状态管理**：Riverpod 3（`flutter_riverpod: ^3.1.0` + `riverpod_annotation: ^4.0.0`），ViewModel 统一基于 `@riverpod` / `@Riverpod(keepAlive: true)` 生成的 `Notifier` / `AsyncNotifier`
- **Provider 组织**：DAO 与 Repository Provider 统一定义在 `lib/data/repositories/repository_providers.dart`；`lib/presentation/providers.dart` 仅做导出，不放实现
- **音频播放**：`AudioPlayerService` 封装 `media_kit`（`libmpv`），ViewModel 仅依赖抽象状态流
- **网络访问**：`BilibiliApiService` 通过 `DioClient` 直连 B 站公开 REST API（含 WBI 签名与 HTTPS 规范化）
- **数据持久化**：纯本地 SQLite（`AppDatabase` / `LocalMusicDatabase`）与 `SharedPreferences`，无远端账号或云端同步

## 常用命令

```bash
cd frontend_flutter
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter run
flutter analyze
flutter test
flutter test --coverage
```

## 平台差异

- **Android**：支持完整在线播放、后台通知控制、M4A 下载与本地音频扫描；若需正式发布签名，可在 `android/key.properties` 中配置 keystore（未配置时自动回退为 debug 签名）。
- **Windows / Linux / macOS**：支持完整播放、本地扫描与下载；系统已安装 `ffmpeg` 且在 `PATH` 中可调用时，支持转为 MP3。
- **Web**：浏览器无法访问本地文件系统，下载、后台播放、目录扫描与本地持久化能力受限。

## 相关文档

- [主 README](../README.md)
- [CLAUDE.md](../CLAUDE.md)
- [Riverpod 3 使用指南](../docs/guides/RIVERPOD_GUIDE.md)
- [项目 PRD](../docs/PRD.md)
