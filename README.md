# TakeTOS

TakeTOS 是面向 Windows 的火山引擎对象存储（TOS）客户端。它可以同时保留多个 AK 会话，在每个连接下浏览多个授权的桶或目录。标签页各自维护导航历史，鼠标侧键和 Alt + 左右方向键只作用于当前标签页。

## 功能

- **连接与浏览**支持 AK/SK、STS Token、自定义 Endpoint 和受限目录。支持多标签页、收藏路径、按名称前缀查找、多选和列排序。
- **文件操作**支持上传和下载文件或目录、新建目录、复制 TOS 地址、服务端复制，以及同桶文件移动和重命名。上传遇到同名对象时会提示处理冲突。
- **传输队列与历史**可展开目录任务查看单个文件，整体暂停、取消或重试。传输历史会保存在本地，可主动清理。带有效断点的上传或下载可在重启后从历史继续。
- **后台与定时上传**关闭窗口后应用留在系统托盘，可继续传输。同一 Windows 用户只运行一个实例。每日上传策略在应用运行时检查，包括驻留托盘期间，只上传远端缺少的文件。

## 运行和升级

解压整个 Windows x64 ZIP，运行 `taketos_desktop.exe`。升级前可在托盘菜单选择「退出 TakeTOS」，再解压新版并启动。登录信息、收藏、设置和传输历史保存在当前 Windows 用户目录，换一个目录运行新版也可以继续使用。

| 文件 | Windows 路径 |
| --- | --- |
| 连接、收藏和工作区设置 | `%APPDATA%\com.taketos\TakeTOS\workspace.json` |
| 传输历史、断点和定时上传 | `%LOCALAPPDATA%\com.taketos\TakeTOS\transfers.sqlite3` |

勾选「记住密钥」后，凭证使用当前 Windows 用户的 DPAPI 加密保存。获得列桶权限的连接可以显示对应的桶列表。只获得单桶或目录权限时，在 AK 登录表单填写桶所在地域，以及 `tos://桶名/目录/` 格式的访问路径。

## 从源码构建

本仓库是 Dart workspace。`apps/taketos_desktop/` 是 Flutter 桌面端，`packages/tos/` 是基于 `tos` 2.0.0 的 Dart SDK fork。根目录的 `pubspec.lock` 记录共享依赖版本。

使用 Flutter 3.50.2、Dart 3.14.2 或兼容版本。Windows 构建需要 Visual Studio 或 Build Tools 的 **Desktop development with C++** 工作负载，包含 MSVC、CMake 和 Windows SDK。可用 `flutter doctor -v` 检查 Windows 工具链。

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

.\tool\release-windows.ps1
```

发布脚本生成 `dist/TakeTOS-windows-x64.zip`。它默认使用 PATH 中的 Flutter，也支持传入 SDK 根目录。

```powershell
.\tool\release-windows.ps1 -FlutterSdk 'C:\SDK\flutter'
```

协议回归测试使用本机模拟服务器。上游自带的云端测试需要显式设置 `TAKETOS_RUN_UPSTREAM_TESTS=1`，会请求真实 TOS。运行前需检查配置的目标资源及写入操作。

## 自动发布 Windows x64

先更新 `apps/taketos_desktop/pubspec.yaml` 的版本并提交，再把对应的 `v*` 标签推到 GitHub。标签的版本需与桌面应用一致。例如应用版本为 `0.1.3` 时，推送 `v0.1.3`。

```powershell
git tag -a v0.1.3 -m 'TakeTOS v0.1.3'
git push origin v0.1.3
```

[Windows release 工作流](.github/workflows/windows-release.yml) 会从该标签构建，下载小米官网的 MiSans TTF 和许可，验证 ZIP 后发布到 GitHub Releases。可从 Actions 手动运行同一工作流检查构建，生成的 ZIP 在该次运行的 Artifacts 中。

## 第三方组件

- Dart SDK fork 的来源与许可证见 [上游说明](packages/tos/UPSTREAM.md) 和 [Apache 2.0 许可证](packages/tos/LICENSE)。
- 源码构建可以使用 Windows 中已安装的 MiSans，也会回退到系统字体。TTF 原件保存在本地，发布构建可以将它们嵌入应用。 [MiSans 下载和许可](https://hyperos.mi.com/font/download)

### 打包内置 MiSans 的 Windows 版

从小米官网下载原版 MiSans。将 `MiSans-Regular.ttf`、`MiSans-Semibold.ttf` 和官方协议 PDF 放进同一个本地目录，将 PDF 命名为 `MiSans-License.pdf`。打包脚本从当前 Git 提交导出一份临时源码，将字体和协议放入 Flutter assets。ZIP 会包含字体、协议 PDF 和根目录的 `THIRD_PARTY_NOTICES.txt`。 [小米官方许可 PDF](https://hyperos.mi.com/font-download/MiSans%E5%AD%97%E4%BD%93%E7%9F%A5%E8%AF%86%E4%BA%A7%E6%9D%83%E8%AE%B8%E5%8F%AF%E5%8D%8F%E8%AE%AE.pdf)

```powershell
.\tool\release-windows.ps1 -FlutterSdk 'C:\SDK\flutter' -MiSansDirectory 'C:\LocalAssets\MiSans'
```
