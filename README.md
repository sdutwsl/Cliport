# Cliport

[![Rust and native clipboard](https://github.com/sdutwsl/Cliport/actions/workflows/core.yml/badge.svg)](https://github.com/sdutwsl/Cliport/actions/workflows/core.yml)
[![Security](https://github.com/sdutwsl/Cliport/actions/workflows/security.yml/badge.svg)](https://github.com/sdutwsl/Cliport/actions/workflows/security.yml)

在同一局域网的设备之间同步剪贴板。Rust 核心用 mDNS 发现设备，用 Iroh QUIC 建立加密连接。首次配对要求两端核对六位码。无需账号，默认关闭公网上的发现服务、中继、文件接收和历史记录。

## 桌面端快速开始

有 Nix 的机器可运行 `nix run . -- daemon`。使用 Cargo 时需要 Rust、C 编译器和 `protoc`。

```sh
cargo build --locked -p cliport
./target/debug/cliport daemon --name Office
```

在另一台机器上也启动守护进程。在各自的新终端里执行下列操作，命令中的公钥均指对端的完整 ID。

1. 运行 `cliport status` 查看设备。若 mDNS 不可用，向对端索取 ID、IPv4 和 UDP 端口。
2. 在发起端运行 `cliport pair <对端ID>`，也可以指定 `--address 192.168.1.20:45678`。
3. 两端再次运行 `cliport status` 并核对 pending 中的设备和六位码。仅在一致时，双方分别执行 `cliport approve <对端ID> <六位码>`。可用 `cliport reject <对端ID>` 拒绝。
4. 等待双方 trusted 中的 online 变为 true，然后复制新的文本、HTML 或图片。可用 `cliport pause`、`cliport resume` 和 `cliport revoke <对端ID>` 控制同步。

使用 `--headless` 测试时，运行 `printf 'hello' | cliport send` 发送，在另一端用 `cliport read` 查看最新事件。每个独立进程需单独的 `--data-dir`。命令默认将数据存入当前用户的应用数据目录，请妥善保护其中的私钥。

## 隐私与边界

- 请仅与自己信任的设备配对。新内容直发所有在线可信设备，不转发其他设备的消息，不补发离线期间的内容。设备名称、操作系统、端口、公钥会广播给局域网，可用 `--no-mdns` 关闭。
- 过滤器拦截部分验证码、密钥和凭据，不能识别所有密码。复制敏感内容前请暂停。可选 `--history` 会在本地 SQLite 明文保留最近 50 条短文本。使用 `cliport clear-history` 清除。
- 文件接收需显式使用 `--receive-files`。接收的文件保留在配置目录的 inbox 中。用 `cliport send-file <路径>` 主动发送，或用 `--share-files` 开启单文件剪贴板自动发送。上限 512 MiB。收到的文件不会自动打开。
- 使用 `--relay https://relay.example.org` 可让配置同一中继的设备通过 ID 远程配对。网络运营者仍能观察连接元数据。
- 本项目处于开发阶段，尚未进行独立安全审计。

## 开发

```sh
nix develop
cargo test --workspace --locked
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo build --locked
python3 tests/native.py --wayland --mdns
```

原生测试用独立的 Xvfb 和无头 Sway 显示会话。无需修改桌面配置。
