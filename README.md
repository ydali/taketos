# TakeTOS

TakeTOS 是面向 Windows 的火山引擎 TOS 桌面文件管理器。左侧按连接组织存储桶和授权路径。每个标签页有独立导航历史，鼠标后退和 Alt+左箭头都作用于当前标签页。底部传输队列跨标签页运行。

- `apps/taketos_desktop` 是 Flutter 应用。
- `packages/tos` 是基于 pub.dev `tos` 2.0.0 的 Dart SDK fork。来源及许可证见 [UPSTREAM.md](packages/tos/UPSTREAM.md)。
- 根 `pubspec.lock` 记录 Flutter 和 SDK 的共享依赖解析。

## 开发和测试

在 Windows 使用 Flutter 3.47.4、Dart 3.13.3 或兼容版本。Windows Release 构建需要 Visual Studio 或 Build Tools 的 **Desktop development with C++** 工作负载，包含 MSVC、CMake 和 Windows SDK。

从仓库根目录运行以下 PowerShell 命令。

```powershell
Push-Location apps/taketos_desktop
flutter pub get
flutter analyze
flutter test
Pop-Location

Push-Location packages/tos
dart test test/request_regression_test.dart
Pop-Location
```

SDK 默认测试仅访问本机模拟服务器。上游自带的示例测试可在设置 `TAKETOS_RUN_UPSTREAM_TESTS=1` 后显式运行。运行前请检查测试使用的目标资源及云端写入操作。

## 内部发布

从仓库根目录执行 `.\tool\release-windows.ps1`，生成 `dist/TakeTOS-windows-x64.zip`。解压整个 ZIP 后运行 `taketos_desktop.exe`。

正式分发前，用两个不同地域的测试桶验证 AK/SK、STS 更新、受限路径和鼠标侧键。传输验收包含一个大于 5 GiB 的文件，上传后下载并比对 SHA-256，再验证断网重试和上传冲突。本地单元测试可验证协议和队列行为。

## 使用

1. 选择「新建连接」，输入地域和 AK/SK。也可以提供 STS Token。勾选记住凭证时，凭证使用当前 Windows 用户的 DPAPI 加密。
2. 从侧栏进入桶。凭证只允许某个桶或前缀时，使用「添加路径」。
3. 复制对象的 `tos://` 地址可在 TakeTOS 地址栏打开。团队成员使用各自的权限。
4. 小文件走普通上传，达到 128 MiB 时自动分片。失败分片在当前进程内可重试。退出后任务队列不会恢复。下载同名文件会保留现有文件并生成新文件名。
