# 可选的私有中继

Cliport 默认关闭公网发现和中继。只在需要跨网络、无法使用局域网地址时启用。两端使用同一个 Iroh Relay 地址，通过完整设备公钥发起连接。中继可以看到连接时间、IP、设备公钥和流量大小。剪贴板内容通过端到端 QUIC 会话传输，仍需在两端比对验证码并批准。

## 构建与配置

在仓库根目录运行 `server/relay/build.sh`，可执行文件位于 `target/relay/bin/iroh-relay`。脚本使用锁定依赖的上游 Iroh Relay 1.7.0，不启动进程。

在已有托管环境中准备指向服务器的域名、受信任的证书链和私钥。将 [示例配置](relay.example.toml) 另存为 `server/relay/relay.toml`，替换所有示例域名并设置证书路径。相对路径按启动进程时的工作目录解析。示例使用 TCP 8443 提供 HTTPS、UDP 7842 提供 QUIC 地址发现，HTTP 仅监听回环，指标关闭。托管环境需要具备相应的网络可达性。

`access.allowlist` 预设为空，拒绝所有客户端。在各设备上用 `cliport status` 或界面复制完整的 64 位十六进制公钥，将这些公钥填入 TOML 字符串数组。不要将私钥、实际名单或证书提交到仓库。配置准备好后，可在服务器上从仓库根目录运行以下命令。

```sh
target/relay/bin/iroh-relay --config-path server/relay/relay.toml
```

## 两端连接

以下域名仅作示例。两台设备均用自己的原有数据目录启动，保留公钥和信任记录。

```sh
cliport daemon --no-mdns --relay https://relay.example.org:8443/
```

在另一终端用 `cliport status` 检查 `relay_connected`。一侧执行 `cliport pair <对端完整公钥>`，两端对照本地显示的六位数并分别批准。移除客户端的 `--relay` 即可恢复局域网模式。中继访问名单和设备之间的信任独立管理，撤销某台客户端时应分别移除。

## 隔离验证

```sh
cargo build --locked -p cliport
server/relay/build.sh --debug
python3 tests/relay.py --relay target/relay/bin/iroh-relay
```

测试使用临时证书在回环地址验证 TLS 模板，再启动一个独立回环开发中继，关闭 mDNS，仅凭对端公钥配对并双向收发。开发中继只用于本机测试。此检查不覆盖公网 NAT 或实际托管环境。
