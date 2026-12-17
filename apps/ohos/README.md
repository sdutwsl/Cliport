# HarmonyOS NEXT

鸿蒙客户端使用 ArkUI 和 ArkTS，通过异步 N-API 调用与其他客户端相同的 Rust 核心。模块声明适配二合一设备、平板和手机。兼容版本为 HarmonyOS 5.0.0（API 12），目标 SDK 为 26.0.1。当前 CI 输出 ARM64 未签名 HAP。

## 构建

从仓库根目录执行。需要 Huawei Command Line Tools、与其配套的 Node.js、JDK、Rust 目标 `aarch64-unknown-linux-ohos` 和 `protoc`。将 `DEVECO_SDK_HOME` 指向工具链内的 `sdk` 目录，确保 `ohpm`、`hvigorw` 和相应 Node.js 在当前终端的路径中。

```sh
scripts/build-ohos.sh
```

[交叉编译脚本](../../scripts/ohos-rust.sh) 在 `target/ohos-tools` 生成临时编译器入口，使用 SDK 的 Clang、sysroot 和 llvm-ar。它会编译包含 Iroh、SQLite 和协议的 `libcliport_ffi.so`。Hvigor 随后构建 ArkTS、N-API 桥和 HAP。

产物位于 `apps/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap`。[检查脚本](../../scripts/check-hap.py) 验证模块权限、ArkTS 字节码、ARM64 架构、共享库依赖和 Rust 导出符号。构建脚本不会签名或向设备安装应用。

使用与设备匹配的 HarmonyOS 应用签名与授权后才能在真机上运行。不要向仓库提交签名材料或本地 SDK 配置。具备 `x86_64-unknown-linux-ohos` 目标时可单独检查核心，以下命令不会生成模拟器安装包。

```sh
scripts/ohos-rust.sh x86_64 check --locked -p cliport-ffi
```

## 在 Linux 上运行包内核心

完成上面的 HAP 构建后，可以在有 Nix Flakes 的 Linux 上执行这项测试。需要保留 SDK 和构建时生成的 `target/ohos-tools/aarch64/clang`。

```sh
cargo build --locked -p cliport
nix develop .#hap -c python3 tests/hap.py
```

测试直接从未签名 HAP 中读取 `libcliport_ffi.so`，用 SDK 的 Clang 编译一个小型调用程序。QEMU 用户模式和 ARM64 musl 加载器执行这个库，通过与 N-API 桥相同的 Rust 导出函数连接 Linux 守护进程。默认只使用临时数据目录和回环地址。可追加 `--hap <文件路径>` 验证 CI 构建的包，或通过 `--bin <程序路径>` 指定桌面守护进程。

GitHub Actions 还会运行 `nix develop .#hap -c python3 tests/hap.py --wayland`。这会另起独立的无头 Sway 会话，使用临时身份广播 mDNS，从 ARM64 端按公钥配对，验证真实的 Wayland 剪贴板、密码管理器标记和循环抑制。测试不会读取当前桌面会话的剪贴板。

测试覆盖首次配对、双向文本、HTML、PNG、文件完整性、暂停、重启重连和撤销。运行的是打包后的 ARM64 核心，ArkUI、N-API 调度、系统剪贴板、权限和后台行为需在鸿蒙系统上另测。

## 权限与操作

- 应用声明联网权限。首次启动只启用局域网发现和文本收取。需要读取本机剪贴板时，再点「发送当前剪贴板」或开启前台监听，系统会询问 `ohos.permission.READ_PASTEBOARD`。
- 拒绝读取权限后，仍能在输入框手动粘贴和发送。监听仅处理前台文本与 HTML。应用隐藏后停止读取。默认在返回前台时写入最新的接收内容。
- 富文本、PNG 与文件在设置中开启。发送 PNG 或单文件使用系统选择器，只读取选中的文件。收到的文件保留在应用收件箱，需要时手动另存。
- 调整网络和内容设置会重启核心并保留身份。前台监听需重新开启。设备身份和收件箱位于应用沙箱的 `filesDir/cliport`。
- 未验证鸿蒙 PC 的后台保活、分屏焦点变化和实际系统授权行为。相关检查应在已获授权的真机环境中进行。

## 后台运行

在「同步设置」打开「后台保持设备连接」并保存。应用只在前台已有在线可信设备且同步未暂停时申请[多设备互联长时任务](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides-V5/continuous-task-V5/)。任务通过系统通知提供返回入口。暂停、断开全部连接或退出时释放任务。系统可能拒绝或取消任务，API 15 及以上会监听取消事件并显示原因码。取消后需主动保存设置再申请。只有在用户另行开启「在后台写入收到的文本」、任务运行且系统允许写入时，才在后台尝试写入新收到的文本。

窗口隐藏或退到后台时，界面停止定时刷新。长时任务运行期间，客户端同时只保留一个异步请求，等待 Rust 核心报告剪贴板更新、暂停状态或在线设备数量变化。返回前台会立即刷新。后台不会主动读取剪贴板。

支持[主窗口关闭拦截](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/app-stop-for-2in1/)的 PC 或二合一设备上，API 14 起点 × 默认最小化，可从任务栏恢复。支持状态栏的设备还可以点击图标打开主窗口，右键菜单提供暂停、继续和退出操作。设置内的「停止同步并退出」始终可用。最小化本身不会申请长时任务。

## NixOS 与鸿蒙 PC 联调

| 场景 | 预期结果 |
| --- | --- |
| NixOS 运行 `nix run .#gui`，鸿蒙 PC 打开已签名应用，均位于同一局域网 | 两端发现对方。若多播不可用，可手动输入完整公钥和 UDP 地址 |
| 一侧点击配对，先只在一端确认 | 另一端仍显示待确认，双方均收不到对方的新复制 |
| 两端确认后，在 NixOS 复制含中文和换行的文本 | 鸿蒙应用前台接收，在本机编辑器中可粘贴 |
| 从鸿蒙输入框主动发送，再测试授权后的前台监听 | NixOS 端分别收到内容，计数不循环增长 |
| 关闭任一端文件接收，再发送一个普通文件 | 未授权的接收端不会落盘。启用接收后重新发送并比对文件哈希 |
| 暂停后复制文本并恢复，退出再打开应用 | 暂停期间的复制不会被补发，身份和已配对设备保留 |
| 两端连接后启用后台连接，点 × 再从任务栏或状态栏打开 | 观察任务申请结果，恢复时为同一窗口和身份。验证后台写入开关的两种状态 |
| 使用系统通知取消后台任务 | 界面显示任务已取消。在下次明确保存前不重复申请 |
| 从状态栏或同步设置选择停止同步并退出 | 对端离线，本机不再显示后台通知 |
| 仅将 Android 平板与 NixOS 配对，再从鸿蒙 PC 复制 | NixOS 收到内容，平板不会从 NixOS 间接收到鸿蒙的内容 |

更多信息见 [Rust 对 OpenHarmony 的目标支持](https://doc.rust-lang.org/rustc/platform-support/openharmony.html) 和[应用权限声明](entry/src/main/module.json5)。
