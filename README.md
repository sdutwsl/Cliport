# Cliport

[![Rust 和原生剪贴板](https://github.com/sdutwsl/Cliport/actions/workflows/core.yml/badge.svg?branch=main)](https://github.com/sdutwsl/Cliport/actions/workflows/core.yml)
[![Flutter](https://github.com/sdutwsl/Cliport/actions/workflows/clients.yml/badge.svg?branch=main)](https://github.com/sdutwsl/Cliport/actions/workflows/clients.yml)
[![HarmonyOS NEXT](https://github.com/sdutwsl/Cliport/actions/workflows/ohos.yml/badge.svg?branch=main)](https://github.com/sdutwsl/Cliport/actions/workflows/ohos.yml)
[![私有中继](https://github.com/sdutwsl/Cliport/actions/workflows/relay.yml/badge.svg?branch=main)](https://github.com/sdutwsl/Cliport/actions/workflows/relay.yml)
[![安全检查](https://github.com/sdutwsl/Cliport/actions/workflows/security.yml/badge.svg?branch=main)](https://github.com/sdutwsl/Cliport/actions/workflows/security.yml)
[![六平台构建包](https://github.com/sdutwsl/Cliport/actions/workflows/release.yml/badge.svg?branch=main)](https://github.com/sdutwsl/Cliport/actions/workflows/release.yml)

Cliport 让你在一台设备上复制，在另一台设备上粘贴。局域网内用 mDNS 找到附近设备，双方核对六位配对码后，通过 Iroh 的加密 QUIC 连接互传内容。无需账号或中心服务器。远程使用可配置[私有中继](server/relay/README.md)。

**开发预览版**。默认关闭公网中继、文本历史、文件接收和复制文件时自动发送。请只配对自己信任的设备，复制密码前先暂停同步。

![Cliport 的 Linux 桌面窗口，已直连一台测试设备，另发现一台附近设备](docs/desktop.png)

## 开始使用

**NixOS x86-64 快速启动**。在 [Verify release packages](https://github.com/sdutwsl/Cliport/actions/workflows/release.yml) 的成功运行中下载 `cliport-nixos-x86_64`，解压外层 ZIP 后进入包含 `default.nix` 的目录。保留其中的 Linux 压缩包。以下命令会校验文件，首次运行会获取所需依赖，省去重新编译 Rust 和 Flutter 的时间。

```sh
sha256sum --check SHA256SUMS
nix run --file default.nix
```

使用启用了 Flakes 的 NixOS 或 Linux 时，也可以从源码运行图形客户端。

```sh
nix run github:sdutwsl/Cliport#gui
```

其他平台可从 [Verify release packages](https://github.com/sdutwsl/Cliport/actions/workflows/release.yml) 最近一次成功运行的 **Artifacts** 下载 `cliport-verified-packages`。GitHub 要求登录。预览构建保留 14 天，包含六个平台的包和 `SHA256SUMS`。也可以[从源码构建](docs/development.md)。

1. 在同一局域网的两台设备上打开 Cliport。移动端先保持应用在前台。
2. 在一端「附近设备」点击「配对」。未发现时，在对端「本机信息」查看完整公钥和 UDP 地址，再选「手动配对」。IPv6 地址写成 `[fd00::2]:45678`。
3. 核对两端显示的设备和六位数字。两端都在两分钟内确认后才开始同步。配对码不一致或不认识对方时请选择「拒绝」。
4. 看到「直连」或「中继」后，复制一段**新文本**试试。移动端可在「发送」页粘贴并发送。可信设备会自动重连，离线内容不会补发。

## 后台运行

- **Linux、Windows、macOS** 默认点窗口的 × 隐藏到托盘。用「显示 Cliport」或再次打开应用恢复窗口。托盘可以暂停、继续或「停止同步并退出」。在「设置 → 后台运行」里可关闭点 × 隐藏、开启当前用户登录启动、调整同步服务崩溃恢复。登录启动默认关闭。没有托盘宿主的桌面也可以再次启动应用唤回原窗口。
- **HarmonyOS NEXT** 在「同步设置」启用后台设备连接。支持关闭拦截的鸿蒙 PC 上，点 × 默认最小化，可从任务栏或状态栏恢复。任务是否获批以系统反馈为准，详见[鸿蒙后台设置](apps/ohos/README.md#后台运行)。
- **Android** 在设备页点击「后台运行」，打开「后台保持连接」并保存。看到「后台服务运行中」后再切换应用。服务通过[设备连接前台服务](https://developer.android.com/develop/background-work/services/fgs/service-types#connected-device)运行。允许显示通知后，可从通知栏暂停、继续或关闭后台。需要直接覆盖手机剪贴板时，另行打开「在后台写入收到的文本」。默认回到前台才写入。普通应用受[系统剪贴板读取限制](https://developer.android.com/about/versions/10/privacy/changes#clipboard-data)约束，发送可用分享或输入法面板。强行停止和系统省电管控仍可能中断连接。
- **iOS** 可在「设置」打开「切换应用后完成发送」。只为正在发送的内容申请[有限的后台执行时间](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app)，接收和写入仍需回到前台。

CLI 可用 `cliport daemon --supervise` 开启异常退出恢复。短时间内最多重试 4 次，`cliport stop` 会同时结束守护和恢复进程。

## 平台与预览包

| 平台 | 同步方式 | 构建产物与限制 |
| --- | --- | --- |
| Linux | X11、支持 data-control 的 Wayland 桌面可后台同步 | x86-64 tar.gz，基于 Ubuntu 24.04。NixOS 推荐 Flake。GNOME Wayland 另附[纯文本扩展](docs/development.md#gnome-wayland) |
| Windows | Win32 剪贴板与独立守护进程 | x86-64 zip，解压后运行 `cliport.exe` |
| macOS | NSPasteboard 与独立守护进程 | macOS 12 起，Intel 与 Apple Silicon 通用 zip，临时签名，未公证 |
| HarmonyOS NEXT | ArkUI、多设备互联长时任务、可选后台写入文本与 PC 状态栏 | [ARM64 HAP](apps/ohos/README.md)，未签名，鸿蒙 PC 真机权限与后台行为待验证 |
| Android | 可选后台保持连接和接收文本，支持前台监听、分享和输入法面板 | ARM64 APK，预览用调试签名 |
| iOS | 前台收取，主动粘贴或从分享扩展导入草稿 | [ARM64 设备版 .app](apps/flutter/README.md)，含分享扩展，未签名，需配置 App Group 与相应授权 |

移动端默认仅同步文本。在允许富内容后，可选择 PNG、单个文件，或粘贴带有 HTML 的文本发送。移动系统会限制后台运行和剪贴板读取。支持构建不等于所有设备均可无感后台同步。

## 命令行

使用 Rust 工具链、C 编译器和 `protoc`，或先进入 `nix develop`。在两台机器的仓库根目录分别运行以下命令。可把 `Office` 改为易辨认的名称。

```sh
cargo build --locked -p cliport
./target/debug/cliport daemon --name Office
```

在各自的另一终端运行 `export PATH="$PWD/target/debug:$PATH"`。打包版中 CLI 的文件名是 `cliport-daemon` 或 `cliport-daemon.exe`，子命令相同。

| 要做的事 | 命令 |
| --- | --- |
| 查看本机、候选地址、附近设备、待确认请求和连接路径 | `cliport status` |
| 从一端发起配对 | `cliport pair <对端公钥>`，可附加 `--address 192.168.1.20:45678` |
| 在两端查看 `pending` 并各自确认 | `cliport approve <对端公钥> <六位码>` |
| 拒绝或撤销 | `cliport reject <对端公钥>`、`cliport revoke <对端公钥>` |
| 主动发送 | `printf 'hello' \| cliport send`、`cliport send-image photo.png`、`cliport send-file report.pdf` |
| 查看最近一次同步或文件收件箱 | `cliport read`、`cliport inbox` |
| 控制同步 | `cliport pause`、`cliport resume`、`cliport stop` |
| 查看或清除本机文本历史 | `cliport history`、`cliport clear-history` |

在无桌面的环境中可运行 `cliport daemon --headless`，通过 `send` 和 `read` 收发。用 `--data-dir` 为每个实例指定不同的私有目录。更多选项见 `cliport daemon --help`。

## 隐私与数据

- 新内容直接发给当时在线的每台可信设备。接收方不会继续转发。暂停状态在重启后保留。撤销设备会关闭本机与它的会话。
- 局域网可见设备名、系统类型、公钥和端口。可关闭自动发现或使用 `--no-mdns`。只有明确配置中继才会尝试跨网连接。
- 敏感内容过滤只能识别部分验证码和凭据，无法识别所有密码或检查图片、文件内的秘密。配对前请阅读[协议与信任边界](docs/architecture.md)。
- 私钥、信任关系和逻辑时钟保存在应用数据目录的 SQLite 中。开启 `--history` 后会明文保留最近 50 条短文本。关闭记录不会删除已有条目。
- `--receive-files` 允许接收文件，`--share-files` 允许自动分享单个复制的文件。单文件上限 512 MiB。接收文件保存在私有 `inbox`，不会自动打开，清除文本历史也不会删除文件。

## 开发与验证

- [构建、测试与 GitHub Actions](docs/development.md)
- [核心架构、协议和数据边界](docs/architecture.md)
- [Flutter 与原生移动端](apps/flutter/README.md) · [HarmonyOS NEXT](apps/ohos/README.md) · [私有中继](server/relay/README.md)
