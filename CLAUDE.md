# CLAUDE.md

**请使用中文回复用户。**

---

## 开发环境

| 项目 | 说明 |
|------|------|
| Flutter / Dart | Flutter 3.41+ / Dart 3.11+（CI 使用 Flutter 3.41.9） |
| 目标平台 | Android（minSdk 24）、Windows / Linux / macOS、Web（功能受限） |
| 桌面端可选依赖 | 系统 `ffmpeg`（命令行可调用，用于桌面端 M4A → MP3 格式转换） |

---

## 项目结构

```
ListenVision_app/
├── docs/                          # 项目文档与开发规范
│   ├── PRD.md                     # 产品需求文档
│   └── guides/                    # 开发指南（Riverpod、日志、注释、测试）
└── frontend_flutter/              # Flutter 客户端（纯前端本地架构）
    └── lib/
        ├── core/                  # 基础设施（常量、错误、网络、存储、工具）
        ├── models/                # 数据模型（Freezed / 实体）
        ├── data/                  # 数据层（SQLite DAO、Repository、repository_providers）
        ├── services/              # 有状态服务（media_kit 播放、B站 API、下载、系统 FFmpeg、扫描）
        └── presentation/          # UI 层（go_router 路由、ViewModel、View、Widget）
```

> **纯本地无后端架构**：无需注册/登录，无自建后端服务器。App 直接调用 B 站公开 REST API，所有歌单、收藏、历史与下载状态均存储在本地 SQLite。

---

## 工作规范

### 工具选择
- 📖 读取文件 → `Read` 工具
- 🔍 搜索内容 → `Grep` 工具
- 📁 查找文件 → `Glob` 工具

### 回答风格
- 优先展示设计思路，而非大段贴代码
- 指向核心代码位置 (`file_path:line_number`)
- 先讲“为什么”，再讲“如何实现”

### 计划制定规范

| 规范 | 说明 |
|------|------|
| 文件路径必须具体 | 所有修改/新建的文件必须标注完整路径 |
| 新建目录需提醒 | 涉及新建目录时必须明确提醒用户确认 |
| 优先扩展现有文件 | 功能扩展优先在现有文件中添加，而非新建 |
| providers.dart 不存实现 | `presentation/providers.dart` 仅用于导出，DAO/Repository Provider 统一定义在 `data/repositories/repository_providers.dart` |

**原则**：不要随意新建目录，优先扩展现有文件。

---

## 日志位置

| 平台 | 位置 |
|------|------|
| Windows | `C:\Users\<用户>\Documents\logs\` |
| Android / Linux / macOS | 应用文档目录（`getApplicationDocumentsDirectory()`）下的 `logs/` |
| Web | 仅控制台输出 |

---

## 常用命令

```bash
cd frontend_flutter
flutter pub get                                           # 安装依赖
dart run build_runner build --delete-conflicting-outputs  # 生成 Freezed / JSON / Riverpod 代码
flutter run                                               # 运行
flutter analyze                                           # 静态分析
flutter test                                              # 单元测试 / Widget 测试
```

---

## 架构设计

### 分层架构 (MVVM + Riverpod 3)

```
┌──────────────────────────────────────────────────────────┐
│  Views / Widgets                                         │  ← 纯 UI 渲染（ConsumerWidget / ConsumerStatefulWidget）
├──────────────────────────────────────────────────────────┤
│  ViewModels (Riverpod 3 Notifier / AsyncNotifier)        │  ← 状态管理、业务逻辑（@riverpod 代码生成）
├──────────────────────────────────────────────────────────┤
│  Services                                                │  ← 有状态服务（media_kit 播放、B站 API、下载、系统 FFmpeg）
├──────────────────────────────────────────────────────────┤
│  Data (Repository, SQLite DAO, DioClient)                │  ← 本地持久化与数据访问
├──────────────────────────────────────────────────────────┤
│  Models (Freezed / Entity)                               │  ← 不可变数据模型
└──────────────────────────────────────────────────────────┘
```

### 核心原则

1. **分层解耦**：ViewModel 不直接依赖底层第三方播放库，通过 `AudioPlayerService` 等 Service 层封装
2. **单向数据流**：UI → ViewModel (`Notifier` / `AsyncNotifier`) → Service / Repository → 底层库 / SQLite
3. **本地优先、无账号**：无云端同步与登录依赖，所有用户数据存储在本地 SQLite 与 `SharedPreferences`
4. **生命周期安全**：异步操作 `await` 后更新状态前必须检查 `ref.mounted` / `mounted`，并在 `ref.onDispose` 中释放订阅与资源

### Service 层封装规范

Service 层负责封装第三方库细节（例如 `media_kit`），ViewModel 只依赖抽象接口与抽象状态：

```dart
// ✅ 正确：Service 定义抽象状态枚举，封装 media_kit Player 细节
enum AudioPlaybackState { idle, loading, playing, paused, completed, error }

// Service 暴露转换后的流
Stream<AudioPlaybackState> get playbackStateStream => _stateController.stream;

// ViewModel 只消费抽象状态
void _onPlayerStateChanged(AudioPlaybackState state) { ... }

// ❌ 错误：ViewModel 直接依赖底层 media_kit 实现
import 'package:media_kit/media_kit.dart';
final player = Player();
```

---

## 代码规范

### 日志记录
- 使用 `AppLogger` 单例（`DEBUG` / `INFO` / `WARN` / `ERROR` 四级）

### 开发原则
1. 关键用户操作与核心业务流程记录清晰日志（开始/结束/异常）
2. 禁止提交临时调试打印代码与遗留 TODO 占位逻辑
3. 敏感信息（URL 签名参数、Token 等）必须脱敏处理
4. 移动端与桌面端下载差异：`FfmpegService` 仅在桌面端调用系统 `ffmpeg` 做格式转换，移动端直接保存 M4A 原始音频

---

## 相关文档

- 📄 [Riverpod 3 使用指南](docs/guides/RIVERPOD_GUIDE.md)
- 📄 [日志记录规范](docs/guides/LOGGING_STANDARDS.md)
- 📄 [代码注释规范](docs/guides/CODE_COMMENT_STANDARDS.md)
- 📄 [项目 PRD](docs/PRD.md)

---

## 架构决策记录

- **[2026-05-20]** 音频引擎迁移至 `media_kit`（`libmpv`）：支持自定义 HTTP 请求头绕过 B 站 CDN 403，并改善 Windows 桌面端线程安全性。
- **[2026-05-18]** 确立纯前端本地无登录架构：移除后端服务器与账号登录，由 `BilibiliApiService` 直连 B 站公开 REST API，桌面端 `FfmpegService` 调用系统 `ffmpeg` 执行格式转换（不使用 `ffmpeg_kit_flutter`），所有业务数据存储于本地 SQLite。
- **[2026-03-22]** 播放器分层封装：定义 `AudioPlaybackState` 抽象枚举，由 `AudioPlayerService` 隔离底层播放库细节，ViewModel 仅依赖抽象状态。
- **[2026-02-16]** 文件完整性检测：启动扫描 + 30 分钟轮询 + 播放前验证的三层机制（`DownloadIntegrityService`）。