# USB直通助手

在 macOS 虚拟机中打开 `Reims-USB-Passthrough-Assistant-1.8.dmg`，把「USB直通助手」拖到「应用程序」，再从访达的「应用程序」打开。窗口主标题旁显示版本号。[下载 v1.8](https://github.com/mango6i/reims-go-usb-passthrough/releases/tag/v1.8)

点「打开共享目录」确认 `ReimsShare` 可用。打不开时，先在 Reims-Go 里给这台虚拟机挂载 Guest Tools，再回助手点「安装或修复 Guest Tools」。它负责剪贴板互通、文件共享和防休眠。[第一次设置助手](../../docs/build.md#首次打开-macos-助手)

## 连接实体 iPhone

1. 按首次步骤配置 Windows 和这台虚拟机。打开助手后，确认窗口顶部显示「可在此连接插到 Windows 主机的 iPhone」。[Windows 首次配置](../../docs/build.md#首次配置一键连接)
2. 把 iPhone 用数据线接到 Windows 并解锁。在助手点「连接 iPhone」，等「已连接的 USB 设备」出现手机，再到虚拟机访达左侧「位置」查看。遇到信任提示时按访达和手机的提示确认。
3. 用完点「释放 iPhone」，等手机从助手列表消失。下次使用时可以直接在助手里再次连接。[带箭头的连接说明](../../README.md#日常连接)

设备列表会自动刷新。取到 Xcode 的设备信息时会显示名称、型号和系统版本。只看到「iPhone」加虚拟 USB 端口时，可以打开访达确认是否已识别并完成信任。[常见连接问题](../../README.md#常见连接问题)

## 面板共享 U 盘时自动弹出

1.8 版助手常驻后会每 20 秒刷新一次 `ReimsShare` 里的 `Reims-USB-Assistant.txt` 心跳。在 Reims-Go 面板释放本机 U 盘时，插件写入 `Reims-USB-Eject-request-<随机串>.txt`，内容包含 VID:PID 和写入时间。助手用 `find-disk.sh` 查 IORegistry 找到设备对应的整个磁盘，再用 `eject-disk.sh` 执行 `diskutil eject` 并核对挂载表，结果写入 `Reims-USB-Eject-ack-<随机串>.txt`。磁盘无法弹出时插件中止释放，设备保持连接，面板提示先关闭占用它的程序。请求和应答都走 `ReimsShare` 的双向同步，每侧可能延迟几秒，所以每次尝试使用独立的文件名，请求以内容里的时间为准；超过 30 秒没有应答就报超时。助手未运行或版本低于 1.8 时，插件沿用直接释放的行为。

## 检查更新

点右下角「检查更新」。发现新版本后，助手将通过 SHA-256 校验的 DMG 保存到虚拟机桌面。打开新 DMG，把里面的助手拖到「应用程序」替换并重新打开。需要登录 macOS 后自动打开助手时，勾选「登录时自动启动」。


## 从源码构建

在 macOS 中挂载使用 `scripts/build-guest-tools-dmg` 生成的通用 Guest Tools 镜像，再运行以下命令。第一个参数指向含 `guest-tools.sh`、`Install-Reims-Tools.command` 和 `LICENSE.txt` 的挂载卷。

```sh
sh scripts/build-guest-app-dmg/build.sh /Volumes/REIMS-GUEST "$HOME/Desktop/Reims-USB-Passthrough-Assistant-1.8.dmg"
```

构建过程会校验应用签名和 DMG 校验和。本地构建使用临时签名。面向公众分发时，发行方可按 Apple 的 Developer ID 签名和公证流程处理。[Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
