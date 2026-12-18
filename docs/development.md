# 构建与验证

所有命令均从仓库根目录运行。普通局域网同步只需两台客户端，私有中继是独立的可选组件。

## 获取预览包

在 [Verify release packages](https://github.com/sdutwsl/Cliport/actions/workflows/release.yml) 的成功运行中，选择 `cliport-verified-packages`。或使用已登录的 GitHub CLI，在具备 `sha256sum` 的终端下载并校验。

```sh
repo=sdutwsl/Cliport
run_id=$(gh run list -R "$repo" --workflow release.yml --status success --limit 1 \
  --json databaseId --jq '.[0].databaseId')
test -n "$run_id" &&
  gh run download "$run_id" -R "$repo" -n cliport-verified-packages -D "dist/$run_id" &&
  (cd "dist/$run_id" && sha256sum --check SHA256SUMS)
```

预览包保留 14 天。校验和用于核对下载是否完整，请同时核对运行所属的仓库、分支和提交。Android 为调试签名的 ARM64 预览包，iOS 和鸿蒙需要自行签名。macOS 使用临时签名，未公证。没有向应用商店发布。

## Nix 与桌面

```sh
nix flake check --no-build --all-systems
nix build
./result/bin/cliport --help
nix build .#gui --out-link result-gui
./result-gui/bin/cliport-ui
```

默认包是 CLI 和 daemon。Flake 支持 x86-64 Linux、ARM64 Linux 和 Apple Silicon。[Nixpkgs 26.11](https://nixos.org/manual/nixpkgs/unstable/release-notes#x86_64-darwin-26.11) 已移除 Intel Mac 支持。Intel Mac 可用 Cargo 直接构建。

`gui` 和 `gnome` 是 Linux 输出。图形包带有桌面入口并指定同一套 Rust 守护进程。也可用 `nix run .#gui` 直接运行，或 `nix run . -- status` 控制正在运行的实例。

使用 Cargo 构建需要 Rust 1.95 或更高版本、C 工具链和 Protobuf 编译器。CI 使用稳定版 Rust。Windows 需 MSVC 工具链，macOS 需 Xcode。Flutter 开发环境和预览构建见 [Flutter 客户端](../apps/flutter/README.md)。

### GNOME Wayland

可选扩展源码位于 [apps/gnome](../apps/gnome/cliport@sdutwsl.github.io)。Linux 预览包内有 `cliport@sdutwsl.github.io.shell-extension.zip`，Nix 可用 `nix build .#gnome --out-link result-gnome` 单独构建。构建和测试不会安装或启用扩展。

在已有授权的 GNOME Shell 扩展环境中，扩展需能在 Shell 的 PATH 找到 `cliport-daemon` 或 `cliport`。Nix 版本已写入匹配的 CLI 路径。图形设置选「使用 GNOME Shell 扩展」，或用 `cliport daemon --headless --text-only`。扩展仅在解锁、有在线可信设备、守护进程处于无界面纯文本模式且未暂停时处理剪贴板。普通 X11 和支持 data-control 的 Wayland 环境无需此扩展。

### Linux 非 Nix 发行包

Ubuntu 24.04 x86-64 包依赖 GTK 3、Ayatana AppIndicator、EGL 和可用的 OpenGL 驱动。解压后保留 `data`、`lib` 和两个可执行文件的相对位置，运行 `./cliport/cliport`。若窗口无法启动，先用 `ldd ./cliport/cliport` 查看缺失的动态库，再试 `./cliport/cliport-daemon --help`。NixOS 推荐直接使用 Flake。

## 本地回归测试

```sh
nix develop
cargo fmt --all --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cargo build --locked -p cliport -p cliport-ffi
python3 tests/peers.py
python3 tests/discovery.py
python3 tests/native.py --wayland --mdns
python3 tests/gnome.py
python3 tests/bundle.py --bundle ./result-gui/bin
python3 tests/bundle.py --wayland --bundle ./result-gui/bin
```

- `peers.py` 在临时目录创建两个无界面实例，使用回环地址测试配对、UTF-8、文件授权、暂停和撤销。
- `nix develop -c python3 tests/limits.py --bin ./result/bin/cliport` 需要约 1 GiB 临时空间。它实际收发 1 MiB 文本、空文件和 512 MiB 文件，复核 SHA-256，并验证多 1 字节时拒绝传输、传输中暂停时清理临时文件。
- `discovery.py` 使用 mDNS 和两个临时身份。双方重启后必须在新端口上重新连接，不得重放之前的文本。
- `native.py` 启动独立 Xvfb 和无头 Sway 会话。去掉 `--wayland` 可测两个 X11 会话，去掉 `--mdns` 可改用回环直连。测试包括启动基准、暂停恢复、敏感标记、双向传输和回声抑制。交替复制富文本、图片和文件后，核对双方收发次数，检查发送方收件箱中是否出现回传副本。
- `gnome.py` 使用 GJS、两个真实核心和内存剪贴板模拟 Shell 回调。完整 GNOME Shell 会话仍需单独验证。
- `supervision.py` 在临时数据目录中终止测试用的同步进程，检查自动恢复后的身份、暂停状态、可信设备和消息送达。正常停止后不会重启。
- `bundle.py` 使用独立 Xvfb 或原生 Wayland 会话（无头 Sway，关闭 XWayland）、临时会话总线和主目录。通过窗口系统发送关窗请求，检查隐藏时的双向剪贴板同步、再次启动恢复窗口、托盘暂停和退出。再关闭「点 × 隐藏到托盘」，重复检查关窗能否正常结束应用和服务。普通测试关闭自动发现。生成演示截图时在 X11 测试中另加 `--screenshot <路径>`，需要 ImageMagick 和局域网多播。
- `hosted_desktop.py` 只允许在 GitHub 托管的临时 Windows 和 macOS 运行器上写入测试剪贴板。检查隐藏启动、双向传递、重新启动时唤回原窗口和避免重复发送。Windows 另测 `WM_CLOSE` 和托盘左键回调。macOS 使用同一份通用应用包在两种架构上验证。`hosted_macos.sh` 还通过 XCTest 在应用内点击关闭按钮，检查 Dock 重开能否恢复原窗口。
- `hosted_android.py` 限于 GitHub 托管运行器上的隔离容器。Android 14 与打包后的 Linux 程序通过回环网络配对。测试按 Home、从最近任务划掉、桌面端重启后在后台重连、重新打开后粘贴、关闭后台和回到前台自动重连。测试不授予通知权限，不依赖实体手机。厂商省电策略和强制停止需要另外验证。

带 mDNS 的测试会在局域网投放临时测试设备的广播。私有中继测试使用本机回环和临时证书，详见[中继测试说明](../server/relay/README.md#隔离验证)。

## GitHub Actions

| 工作流 | 检查内容 |
| --- | --- |
| [Rust 与原生剪贴板](../.github/workflows/core.yml) | Linux、Windows、Intel Mac 上的 Rust 测试，格式与 Clippy，端口变更后的发现和重连，X11、Sway、GNOME 桥接及 Nix GUI 启动 |
| [Flutter 客户端](../.github/workflows/clients.yml) | Dart 格式与分析、不同屏幕尺寸、FFI 与 CLI 配对、Nix 依赖锁和五个平台的构建。桌面包实际启动 daemon，移动端在构建时执行 CodeQL |
| [Android 后台连接](../.github/workflows/android-background.yml) | 在主分支构建和发布校验中使用同一批 ARM64 APK 与 Linux 程序。手动复测可指定主分支中 Android 和 Linux 打包成功的 Flutter 客户端运行编号 |
| [HarmonyOS NEXT](../.github/workflows/ohos.yml) | 校验固定 SDK 归档的 SHA-256，交叉编译 Rust，构建未签名 HAP，验证权限声明与动态依赖，运行[包内 ARM64 核心与 Linux 无界面实例、Wayland 桌面的互传测试](../apps/ohos/README.md#在-linux-上运行包内核心) |
| [私有中继](../.github/workflows/relay.yml) | 编译上游 Iroh Relay，检查生产配置模板的 TLS 1.3 握手，关闭 mDNS 后按公钥配对并双向同步 |
| [安全与工作流](../.github/workflows/security.yml) | RustSec 依赖审计、actionlint、ShellCheck、Python 语法及 Actions、Rust、Python、JavaScript、C/C++ 的 CodeQL |
| [六平台包校验](../.github/workflows/release.yml) | 对同一次运行的六个包核对文件结构、原生架构、桥接符号等，生成并复核 SHA256SUMS |
| [NixOS 预编译包](../.github/workflows/nixos-preview.yml) | 在六平台校验通过后适配同一份 Linux 包，测试隔离窗口和后台进程，确认替换过的压缩包被拒绝 |

[Dependabot](../.github/dependabot.yml) 每周检查 Cargo、GitHub Actions 和 Pub 版本。依赖更新需通过检查并经人工审核。涉及 Flutter 锁文件时要同步生成 `nix/pubspec.lock.json`。

有仓库写权限的维护者可以手动运行预览打包。手动运行只生成 Actions 构件。只有推送已存在的 `v*` 版本标签，工作流才会在校验成功后创建 GitHub Release 草稿。

```sh
gh workflow run release.yml --ref main
gh run list --workflow release.yml --limit 3
```

### NixOS 预编译包

下载 `cliport-nixos-x86_64` 后，将 `default.nix`、`cliport-linux-x86_64.tar.gz` 和 `SHA256SUMS` 保存在同一目录。运行 `sha256sum --check SHA256SUMS` 和 `nix run --file default.nix`。启动器需要启用 Nix 的 `nix-command` 功能。它从项目的 `flake.lock` 固定 nixpkgs 版本和哈希，为已有程序配置 Nix 库路径。首次启动需要下载当前机器尚未缓存的依赖。命令行程序位于 `$(nix build --no-link --print-out-paths --file default.nix)/bin/cliport-daemon`。

要重新打包仍在保留期内的预览版，可以单独运行 NixOS 工作流。将下面的 `RUN_ID` 替换为同一仓库中从 main 手动触发或由版本标签触发的成功六平台打包运行编号。

```sh
gh workflow run nixos-preview.yml --ref main -f release_run=RUN_ID
```

在仓库根目录执行 `python3 nix/preview.py verified nixos <完整提交哈希>` 也能生成这三份文件。`verified` 需包含同一次六平台校验的 Linux 压缩包和校验和文件。生成器会核对该压缩包的 SHA-256，输出目录 `nixos` 必须尚未创建。

## 排查连接问题

1. 在设备页查看本机信息，或执行 `cliport status`。核对完整公钥、当前端口和 `warning`。请勿将 `control`、`cliport.sqlite3`、配对码或剪贴板内容粘贴到公开问题中。
2. 设备发现依赖局域网多播。若网络隔离了客户端或不传递多播，先尝试用双方实际可达的局域网地址和完整公钥直接配对。多个网卡时注意虚拟机、容器与 Wi-Fi 的地址可能不同。
3. 看到「已配对」但没有同步时，分别检查在线状态、暂停开关、内容类型、文件接收开关和移动端前台权限。先试一段新的无敏感标记的文本。
4. 有多个实例时，检查窗口和 CLI 是否使用相同的 `CLIPORT_DATA_DIR`。同一数据目录只允许一个核心实例。已有 Unix 目录过于开放时选择一个新的私有目录。
5. 远程同步要求双方配置同一个中继，并由中继允许两台设备的公钥。检查 `relay_connected` 后再发起配对。真实公网穿透成功率取决于两端网络，回环中继测试不覆盖该场景。
