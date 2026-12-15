# Flutter 客户端

CI 固定使用 Flutter 3.50.1 和 flutter_rust_bridge 2.13.0。桌面窗口调用独立 daemon，移动端通过 FRB 调用进程内的核心。鸿蒙客户端使用[独立的 ArkUI 项目](../ohos/README.md)。

## 本地开发

在仓库根目录运行。Nix 环境可先进入 `nix develop .#ui`。

```sh
cargo build --locked -p cliport -p cliport-ffi
export CLIPORT_BIN="$PWD/target/debug/cliport"
export CLIPORT_FFI="$PWD/target/debug/libcliport_ffi.so"
cd apps/flutter
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter run -d linux
```

上例面向 Linux。macOS 和 Windows 需使用本机可执行文件和动态库的后缀，选择对应的 Flutter 设备。设置两个路径后，桥接测试会使用临时数据目录启动真实的 Rust 核心与无桌面守护进程，关闭 mDNS 并互传文本。缺少任一路径时会跳过这项测试。

桌面发布包内含同目录的 `cliport-daemon`。窗口优先连接已有实例，找不到时再启动守护进程。托盘不可用时仍可用 CLI 控制同步。若要使用独立测试配置，请在启动窗口前把 `CLIPORT_DATA_DIR` 指向一个空的新目录。

## 桌面后台运行

点 × 默认隐藏到托盘，暂停界面查询，独立进程继续同步。再次启动会唤回原窗口。仅当用户在设置中明确保存登录启动选项时，才更新当前用户的启动项。Linux 使用 XDG autostart，Windows 使用 HKCU Run，macOS 使用用户 LaunchAgent。移动应用位置后需重新登记。关闭「点 × 隐藏到托盘」后，点 × 会停止服务并退出。

`tests/bundle.py` 在临时用户目录和独立 Xvfb、D-Bus 会话内运行真实窗口与托盘。它发送 WM_DELETE_WINDOW、点击菜单、在窗口隐藏时收取远端文本，验证后台启动和明确退出。`tests/supervision.py` 只结束测试创建的子进程，检查重启后恢复配对和暂停状态。

## macOS 通用包

在 Apple Silicon 主机上准备 Xcode、Flutter、Rust 的原生和 `x86_64-apple-darwin` 目标以及 `protoc`，从仓库根目录执行以下命令。

```sh
cargo build --release --locked -p cliport
MACOSX_DEPLOYMENT_TARGET=12.0 cargo build --release --locked -p cliport --target x86_64-apple-darwin
(cd apps/flutter && flutter pub get --enforce-lockfile && flutter build macos --release --no-pub)
CLIPORT_MACOS_INTEL_DAEMON=target/x86_64-apple-darwin/release/cliport python3 scripts/package-desktop.py
```

打包脚本用 `lipo` 合并两种架构的守护进程，检查主程序与守护进程的架构，临时签名并验证应用。产物是 `dist/cliport-macos-universal.zip`。预览包未公证。

## Android

构建脚本需要 Android SDK、NDK、JDK 21、cargo-ndk 和 Rust 目标 `aarch64-linux-android`。从仓库根目录运行 `scripts/build-android.sh`。预览 APK 位于 `apps/flutter/build/app/outputs/flutter-apk/app-release.apk`，仅含 ARM64，使用调试签名。不同构建环境的调试证书可能不同。

- 默认在前台接收。可从系统分享菜单导入文本草稿，点击发送后才会发给可信设备。
- 打开「后台保持连接」并保存后，原生 connectedDevice 前台服务独立管理设备连接、组播锁和网络变化。系统重建服务时从已保存配置恢复 Rust 核心。允许显示通知可使用暂停、继续、关闭后台操作。通知不含剪贴板内容。应用内同时显示服务、通知、后台限制及省电状态。
- 可选「在后台写入收到的文本」只处理开启后新收到的远端文本。后台不会主动读本机剪贴板。关闭后台连接后，应用切到后台会释放引擎，返回前台后自动重连。
- 开启「前台自动发送」后，只在窗口有焦点、应用活跃且有在线设备时读取新文本。系统标记为敏感的内容会跳过。参见 [Android 10 起的剪贴板读取限制](https://developer.android.com/about/versions/10/privacy/changes#clipboard-data)。
- 可选的输入法面板只提供手动发送、粘贴和切换入口。它不读取宿主输入框文本，不记录按键。使用普通应用功能无需启用输入法。
- 在设置中关闭「仅同步文本」后可发送 PNG、HTML 或单个文件。接收的图片通过临时只读 URI 提供给粘贴目标，收到的文件通过系统选择器导出。

## iOS

「切换应用后完成发送」默认开启。应用在前台开始发送后会申请有限的任务时间，发送结束或系统到期时释放。系统仍可挂起应用。

在 macOS 上准备 Xcode 和 Rust 目标 `aarch64-apple-ios`。从仓库根目录运行 `scripts/build-ios.sh`。脚本构建未签名的 `Runner.app`，检查 `CliportShare.appex` 和 Rust 桥接符号。

真机需要给主应用和分享扩展分别签名，配置相同的 App Group（当前为 `group.dev.sdutwsl.cliport`），以及局域网访问和多播相关授权。主应用在前台接收，通过用户主动粘贴读取剪贴板，写入时限制为本机。分享扩展将文本写入受文件保护的临时草稿。主应用下次打开时会删除草稿，只将两分钟内的内容送入编辑器供用户确认。

## 更新依赖或桥接

在仓库根目录执行。FRB 生成需要 `flutter_rust_bridge_codegen` 2.13.0 和 `cargo-expand`。调整 Rust 对外接口后同步重建两端。更新 Flutter 锁文件后重新生成 Nix 依赖清单。

```sh
flutter_rust_bridge_codegen generate
dart --packages=apps/flutter/.dart_tool/package_config.json scripts/flutter-lock.dart > nix/pubspec.lock.json
```
