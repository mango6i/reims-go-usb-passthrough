# Reims-Go USB 直通

把 iPhone 用数据线接到 Windows 电脑后，可以在 Reims 的 macOS 虚拟机里用「USB直通助手」接入或释放手机，并查看设备名称、型号和 iOS 版本。已有 macOS 虚拟机可以直接配置 USB 直通。

创建虚拟机和安装 macOS 的步骤见 [Reims-Go 原项目](https://github.com/Nwflower/Reims-Go)。

## 日常连接

已完成[首次安装](#1-在-windows-准备-usb-直通)的话，平时在虚拟机里操作即可。

1. **在 Windows 电脑上插线**。用支持数据传输的 USB 线连接 iPhone，解锁手机。
2. **在 macOS 虚拟机里点连接**。打开「访达 → 应用程序 → USB直通助手」，点窗口上方的「连接 iPhone」。
3. **在虚拟机访达里确认**。助手的「已连接的 USB 设备」出现手机后，打开访达，在左侧「位置」点 iPhone。出现配对提示时，在访达和手机上按提示点「信任」。[Apple 的信任操作说明](https://support.apple.com/zh-cn/109054)
4. **用完交回 Windows**。在助手中点「释放 iPhone」，等手机从列表消失，再拔线或在 Windows 打开手机管理软件。

U 盘等本机设备也可以在 Reims-Go 面板共享：选择虚拟机，点「扫描本机设备」，选设备后点「共享并连接」；会话结束点「释放」，设备回到 Windows。释放时虚拟机内的助手先弹出磁盘，磁盘仍被占用就中止并提示。同一时间只能有一个 USB 会话，正在使用 iPhone 时先释放 iPhone。插件版本需要 `0.1.0-beta.10` 或更新，助手需要 `1.8` 或更新。

![在 USB直通助手上方连接或释放 iPhone，连接后下方显示设备列表](docs/images/assistant-controls.svg)

刚打开助手时，可以先点「检查 USB 与网络」读取当前状态。窗口顶部出现「可在此连接插到 Windows 主机的 iPhone」就可以点「连接 iPhone」。

## 下载与获取

| 组件 | 版本 | 获取方式和用途 |
| --- | --- | --- |
| Reims-Go Windows 客户端 | v0.2.12（验证版本） | [官方发布](https://github.com/Nwflower/Reims-Go/releases/tag/v0.2.12)，在 Windows 管理虚拟机 |
| Windows x64 USB 运行时（内核） | `2df30ff-usb2` | 生成 `reims-runtime-win-x64-2df30ff-usb2.zip`，从「内核」导入。[构建步骤](docs/build.md#构建-usb-运行时-2df30ff-usb2) |
| Windows USB 直通插件 | `0.1.0-beta.10` | [下载插件 ZIP](https://github.com/mango6i/reims-go-usb-passthrough/releases/download/usb-plugin-v0.1.0-beta.10/reimscommunity.usb-passthrough-0.1.0-beta.10.zip) · [SHA-256](https://github.com/mango6i/reims-go-usb-passthrough/releases/download/usb-plugin-v0.1.0-beta.10/SHA256SUMS.txt)，从「插件」导入 |
| macOS USB直通助手 | `1.8` | [下载助手 DMG](https://github.com/mango6i/reims-go-usb-passthrough/releases/download/v1.8/Reims-USB-Passthrough-Assistant-1.8.dmg) · [SHA-256](https://github.com/mango6i/reims-go-usb-passthrough/releases/download/v1.8/SHA256SUMS.txt)，在 macOS 虚拟机内安装 |
| Windows 手机接管组件 | 首次配置时准备 | USB/IP 导出端和已签名的 USB 驱动，用来把选定的手机交给虚拟机。[获取并配置](docs/build.md#首次配置一键连接) |

`2df30ff-usb2` 由本项目基于官方 `2df30ff` 重编，加入 QBridge 的 `usb-ip` 支持，并保留 WHPX 和 Reims vGPU。此版本修复 USB 断开时的请求清理及重枚举时的描述符刷新。QBridge 整库的再分发许可待确认，包含该库的运行时 ZIP 由使用者通过本仓库提供的脚本和补丁在本地构建。

[下载项目源码和构建工具](https://github.com/mango6i/reims-go-usb-passthrough/archive/refs/heads/main.zip)

## 1. 在 Windows 准备 USB 直通

1. **导入内核。** 正常关闭这台虚拟机。在 Reims-Go 左侧打开「内核 → 导入运行时包」，选择文件名带 `2df30ff-usb2` 的运行时 ZIP，再点「使用」。核对页面写的是「当前运行时 `2df30ff-usb2`」。如果虚拟机处于挂起状态，先用原运行时恢复，再正常关机。
2. **导入插件。** 打开 Reims-Go 左侧「插件」，点右上角「导入插件」，选择文件名带 `beta.10` 的插件 ZIP。核对 SHA-256 后启用「USB 直通」。
3. **为这台虚拟机配置一次手机接管。** 准备 Windows 导出端和已签名的 USB 驱动，运行 `Set-ReimsIPhoneUsbProfile.ps1`。配置时填的是现有虚拟机的名字。然后以管理员身份运行 Reims-Go，启动这台虚拟机。[配置命令和每一项怎么填](docs/build.md#首次配置一键连接)

已经用过 USB 直通的话，按更新流程同时切换内核和刷新控制器脚本。[升级或回退](docs/build.md#更新已有的-usb-直通配置)

![带箭头的 Reims-Go 插件导入示意图](docs/images/import-plugin.svg)

## 2. 在虚拟机连接、释放和检查更新

1. **安装助手。** 在 macOS 虚拟机打开 `Reims-USB-Passthrough-Assistant-1.8.dmg`，把「USB直通助手」拖到「应用程序」，再从访达的「应用程序」打开。版本号显示在窗口主标题旁。
2. **确认共享目录。** 点助手里的「打开共享目录」。如果能打开 `ReimsShare`，就可以按日常连接操作。如果打不开，按首次打开助手的步骤安装或修复 Guest Tools。它负责共享文件夹、剪贴板和助手与 Windows 之间的连接请求。[首次打开助手](docs/build.md#首次打开-macos-助手)
3. **更新助手。** 打开助手时会检查一次，也可点右下角「检查更新」。新版 DMG 校验后保存到虚拟机桌面。打开新 DMG，拖入「应用程序」替换后重新打开。Windows 插件和 USB 内核在 Reims-Go 里更新。[更新已有安装](docs/build.md#更新已有的-usb-直通配置)
4. **登录时打开。** 勾选「登录时自动启动」，下次登录虚拟机的 macOS 后会自动打开助手。

## 3. 在 Xcode 查看真机

在虚拟机打开 Xcode，选 **Window → Devices and Simulators → Devices**。看到 iPhone 后选中它。要验证真机调试，再在自己的项目中选该 iPhone 为运行目标，按提示配置签名和开发者模式，点运行并确认断点能停住。

![带箭头的 Xcode 真机查看示意图](docs/images/xcode-device.svg)

## 已实测范围

以下为此前在 Windows 的 Reims/WHPX 搭配带 QBridge 的运行时，在 macOS 虚拟机内连接普通模式 iPhone 的真机测试记录。

| 机型 | iOS | 已验证 |
| --- | --- | --- |
| iPhone XR | 15.1（19B74） | 客体助手列出手机，爱思助手读取设备信息 |
| iPhone X | 16.6（20G75） | 接入、释放和重连，访达和爱思助手识别，Xcode 26.5 报告设备可用 |
| iPhone 14 Pro Max | 27.0.1 | 客体助手列出手机，访达显示设备管理页面 |

`2df30ff-usb2` 已通过运行时导入、WHPX 启动和模拟 USB 测试，覆盖控制传输、批量传输、零长度包、STALL、取消请求、复位及重新枚举。Windows 控制器在模拟环境中通过了同一物理端口的普通、Recovery 和 DFU 模式切换检查。新运行时上的访达、Xcode、Recovery/DFU、IPSW 刷机、备份恢复和 LLDB 调试仍待实机验收。

在已有 macOS 虚拟机中，已用 `2df30ff-usb2` 确认助手连接请求能传到 Windows，未插手机时能收到明确提示。也实测了 Windows 与 macOS 的文本双向复制粘贴，以及通过 `ReimsShare` 读写同一份文件。

面板共享本机设备（如 U 盘）已通过设备枚举、参数校验和控制器权限路径的自动检查，接入与释放的真机记录待补充。

## 常见连接问题

| 看到的提示 | 先检查哪里 |
| --- | --- |
| Windows 未找到可连接的 iPhone | 用支持数据传输的线接上并解锁，在 Windows 设备管理器确认手机出现，再回助手点「连接 iPhone」。 |
| 直通控制器尚未就绪 | 点「打开共享目录」确认 `ReimsShare` 可用，再核对插件开关和虚拟机名称。[完整排查](docs/build.md#直通控制器尚未就绪) |
| QEMU 缺少 `usb-ip` | 正常关机，在 Reims-Go「内核」选用 `2df30ff-usb2`，再启动同一台虚拟机。 |
| Windows 面板显示 `127.0.0.1:3240` 尚未监听 | 使用客体助手时，导出服务在接入手机时才启动。先看助手顶部状态，再点「连接 iPhone」。 |
| 助手列出手机，访达里还找不到 | 在「访达 → 显示 → 显示边栏」打开边栏，展开「位置」，在手机和访达中完成信任。[Apple 的设备识别说明](https://support.apple.com/zh-cn/108392) |
| 手机切换模式后暂时消失 | 保持数据线接在原来的物理 USB 口，先等设备重新出现。新版自动捕获已通过模拟测试，真机恢复流程仍待验证。[更新控制器](docs/build.md#更新已有的-usb-直通配置) |

## iPhone 镜像

当前版本暂不支持 Apple 原生 iPhone 镜像。Apple 要求两端开启 Wi-Fi 和蓝牙、使用同一个启用了双重认证的 Apple 账户，并满足设备要求。[Apple 支持](https://support.apple.com/zh-cn/120421)

## 源码与许可

[构建和配置说明](docs/build.md) · [Apache-2.0 许可证](LICENSE) · [依赖与上游来源](NOTICE.md)
