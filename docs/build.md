# 配置与构建

从现有 macOS 虚拟机开始配置即可。平时连接和释放手机的操作见项目首页。[带箭头的日常连接图](../README.md#日常连接)

## 首次配置一键连接

1. **装内核和插件。** 正常关闭虚拟机。在 Windows 的 Reims-Go 打开「内核 → 导入运行时包」，选 `reims-runtime-win-x64-2df30ff-usb2.zip`，点「使用」并核对当前运行时。再打开「插件 → 导入插件」，选择 `0.1.0-beta.6` ZIP，核对 SHA-256 后启用「USB 直通」。[内核构建](#构建-usb-运行时-2df30ff-usb2) · [下载插件](https://github.com/mango6i/reims-go-usb-passthrough/releases/tag/usb-plugin-v0.1.0-beta.6)
2. **准备 Windows 组件。** 安装官方 usbipd-win 用于查询 Windows USB 设备，再按下文构建本项目的配套导出端，用来接管手机。解压 libusb-win32 1.4.0.2 的官方签名包，保留 `bin` 目录及其中的 `libusb0.inf`、`libusb0.cat` 和 `amd64/libusb0.sys`。[官方 usbipd-win](https://github.com/dorssel/usbipd-win/releases) · [构建配套导出端](#构建-usbip-导出端) · [签名驱动包](https://github.com/mcuee/libusb-win32/releases/tag/release_1.4.0.2)

   安装后把 `usbipd` 服务设为手动并停止：

   ```powershell
   Set-Service usbipd -StartupType Manual
   Stop-Service usbipd
   ```

   官方服务默认占用 3240，会和导出端冲突。控制器查询设备用的 `usbipd state` 不依赖服务运行。控制器接管时也会临时停掉没有共享设备的服务，结束后恢复。

3. **填写配置。** 在解压后的项目源码目录打开 PowerShell 7，把下面命令中的名字和路径换成自己的。路径保留引号。控制器会在 USB 会话期间临时为选中的手机使用签名驱动。

| 命令参数 | 怎么填 |
| --- | --- |
| `-DataRoot` | Reims-Go「设置」中的数据目录。这个文件夹下面应有 `runtimes` 和 `data`。 |
| `-VMName` | Reims-Go 左侧显示的现有虚拟机名，例如 `macos-tahoe`。 |
| `-Exporter` | 步骤 2 中自己构建的 `usbipd.exe` 的完整路径。保留同一目录里的其他构建文件。 |
| `-SignedDriverDirectory` | 签名驱动解压后的 `bin` 文件夹路径。 |
| `-DotNetRoot` | 仅在使用单独的 .NET 运行时目录时填写，指向含 `shared` 子目录的 .NET 根目录。 |

```powershell
./scripts/windows-usb/Set-ReimsIPhoneUsbProfile.ps1 `
  -DataRoot 'D:\Reims-GoData' `
  -VMName 'macos-tahoe' `
  -Exporter 'D:\reims-usb\Usbipd\bin\x64\Release\net11.0\usbipd.exe' `
  -SignedDriverDirectory 'D:\reims-usb\libusb-win32-bin-1.4.0.2\bin'
```

4. **启动原来的虚拟机。** 配置命令执行成功后会显示 `iphone-虚拟机名.json` 的路径。以管理员身份打开 Reims-Go，启动刚配置的虚拟机，再按「首次打开 macOS 助手」操作。如果 Windows 手机管理软件正在使用 iPhone，先退出该软件。用完在虚拟机助手点「释放 iPhone」，等设备从助手列表消失，Windows 就可以重新接管。

### 更新已有的 USB 直通配置

1. 手机已接入时先点「释放 iPhone」，再正常关闭虚拟机。如果虚拟机已挂起，先用原来的内核恢复，再正常关机。
2. 在「内核」导入 `2df30ff-usb2` 并点「使用」。保留旧内核。备份数据目录下的 `plugins/data/reimscommunity.usb-passthrough/iphone-虚拟机名.json`，例如 `iphone-macos-tahoe.json`。
3. 运行新版 `scripts/windows-usb/Set-ReimsIPhoneUsbProfile.ps1`，使用原来的虚拟机名、导出端和签名驱动路径。这一步会更新同一台虚拟机使用的控制器。用管理员权限打开 Reims-Go，启动原虚拟机，在助手顶部核对控制器状态。已装当前 `beta.6` 插件和 `v1.6` 助手时可以继续使用。

**回退。** 释放手机并正常关机。在「内核」选回升级前的运行时，再换回刚备份的 `iphone-虚拟机名.json`，然后启动同一台虚拟机。

测试模式切换时，保持手机接在原来的电脑 USB 口。控制器会在该端口重新捕获常见的 Apple Recovery 和 DFU 设备。模拟切换已通过，真机 Recovery、DFU 与完整恢复仍待验证。

### 首次打开 macOS 助手

1. 在 macOS 虚拟机中打开 `Reims-USB-Passthrough-Assistant-1.6.dmg`，把「USB直通助手」拖到「应用程序」，再从「应用程序」打开。已有旧款「Reims Guest Assistant」时，先退出旧助手。
2. 点「打开共享目录」。能打开 `ReimsShare` 就继续下一步。打不开时，在 Windows 的 Reims-Go「插件」页启用「Guest Tools 传输服务」，在这台虚拟机的设置中启用「共享文件夹」，然后用虚拟机菜单「挂载 Guest Tools」。在 macOS 看到 `REIMSTOOLS` 后，回助手点「安装或修复 Guest Tools」，再检查共享目录。安装好后可以在 Windows 和 macOS 之间复制文本和截图，也可以通过 `ReimsShare` 传文件。
3. 点「检查 USB 与网络」。看到「可在此连接插到 Windows 主机的 iPhone」后，就可以连接手机。[带箭头的连接步骤](../README.md#日常连接)

可以先用文本检查两端互通。在 Windows 复制一行测试文字，到虚拟机的「文本编辑」粘贴，然后从虚拟机复制另一行回 Windows 粘贴。在 `ReimsShare` 打开一个测试文件，修改并保存后，在 Windows 一侧确认能读到新内容。

### 直通控制器尚未就绪

1. 先在助手点「打开共享目录」。打不开时按上一步修复 Guest Tools，再检查是否能用 `ReimsShare` 传一个普通测试文件。
2. 在 Windows 核对 Reims-Go 已启用「USB 直通」，这台虚拟机的名字与配置命令一致。确认 Reims-Go 以管理员身份运行，并且「内核」选中了 `2df30ff-usb2`。切换内核要先正常关机，再启动才会生效。
3. 虚拟机已经运行时，可以在管理员 PowerShell 中重新初始化控制器。把示例中的 EXE 路径、数据目录和虚拟机名换成自己的。

```powershell
& 'D:\Reims-Go\reims-go.exe' --data-root 'D:\Reims-GoData' plugin run reimscommunity.usb-passthrough guest-start 'vm=macos-tahoe'
```

状态就绪后再点「连接 iPhone」。需要进一步定位时，在 Reims-Go 数据目录下查看 `plugins/logs/reimscommunity.usb-passthrough.log`。排查现有安装可以先核对控制器脚本是否已按新版刷新。[刷新控制器](#更新已有的-usb-直通配置)

### 卸载

在助手内释放 iPhone，正常关闭虚拟机，再从 Reims-Go 的「插件」页移除 USB 直通插件。需要一并清除插件为各台虚拟机保存的配置时，可用 Reims-Go 的 `plugin remove --purge` 选项。在 macOS 中可以将「USB直通助手」从「应用程序」移到废纸篓。

## 构建 Windows 插件 ZIP

需要 Go 1.26、Node.js、PowerShell 7 和一个支持 `plugin pack` 的 Reims-Go EXE。在这个独立仓库的根目录执行：

```powershell
$source = (Get-Location).Path
git clone https://github.com/Nwflower/Reims-Go.git reims-go-build
git -C reims-go-build checkout --detach fe139def0c84146e88537341b7b5943ad96e04cd

$base = (Resolve-Path reims-go-build).Path
New-Item -ItemType Directory -Path "$base/plugins" -Force | Out-Null
Copy-Item -LiteralPath "$source/plugins/usb-passthrough" -Destination "$base/plugins" -Recurse
Copy-Item -LiteralPath "$source/internal/qmp/usbip.go" -Destination "$base/internal/qmp"
Copy-Item -LiteralPath "$source/scripts/build-usb-plugin.ps1" -Destination "$base/scripts"

New-Item -ItemType Directory -Path "$source/dist" -Force | Out-Null
& "$base/scripts/build-usb-plugin.ps1" -ReimsGoExe 'D:\Reims-Go\reims-go.exe' `
  -OutputPath "$source/dist/reimscommunity.usb-passthrough-0.1.0-beta.6.zip"
```

使用 `reims-go.exe plugin doctor <ZIP路径>` 扫描生成的 ZIP。插件依赖 Reims-Go 上游 SDK 及 QMP 客户端。

## 构建 macOS 助手 DMG

在 macOS 中准备一个目录，放入 Reims-Go 的 `guest-tools.sh` 和 `Install-Reims-Tools.command`，以及此仓库的 `LICENSE`（保存为 `LICENSE.txt`）。工具脚本可以从本机的 `REIMSTOOLS` 卷复制。也可把本仓库的 `internal/guesttools/image.go` 和 `scripts/build-guest-tools-dmg` 复制到前述 Reims-Go 构建基线的对应位置，使用 `go run ./scripts/build-guest-tools-dmg -dmg-tool <libdmg-hfsplus路径>` 生成通用脚本卷。构建助手只读取这三份通用文件。

```sh
sh scripts/build-guest-app-dmg/build.sh /path/to/guest-tools-inputs \
  "$HOME/Desktop/Reims-USB-Passthrough-Assistant-1.6.dmg"
```

构建使用 macOS 自带的 AppleScript 编译器、`sips`、`iconutil`、`codesign` 和 `hdiutil`。本次发布包使用临时签名。公开发行者可以按 Apple 的 Developer ID 和公证流程签名。[Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## 构建 USB/IP 导出端

使用 Windows x64，安装 [usbipd-win 源码所要求的 .NET SDK](https://github.com/dorssel/usbipd-win/blob/26ee9494d1d356e5f602dc4f0ddcbbcf7b1463b8/global.json)。从本仓库根目录执行：

```powershell
$source = (Get-Location).Path
git clone https://github.com/dorssel/usbipd-win.git usbipd-reims
git -C usbipd-reims checkout --detach 26ee9494d1d356e5f602dc4f0ddcbbcf7b1463b8
git -C usbipd-reims apply --check "$source/patches/usbipd-win-transport.patch"
git -C usbipd-reims apply "$source/patches/usbipd-win-transport.patch"

Push-Location usbipd-reims
try {
    dotnet build Usbipd/Usbipd.csproj -c Release -p:Platform=x64 `
      -p:PublishAot=false -p:SelfContained=false
} finally { Pop-Location }
```

将配置脚本的 `-Exporter` 指向构建输出的 `Usbipd/bin/x64/Release/net11.0/usbipd.exe`，保留同目录依赖。控制器只临时使用微软签名的原始 libusb-win32 包。

## 构建 USB 运行时 2df30ff-usb2

`2df30ff-usb2` 是本项目基于官方 Windows x64 运行时 `2df30ff` 编译的 USB 版。默认运行时 `2df30ff` 用作构建输入，生成的运行时使用独立的版本号和挂起兼容标识。构建脚本只向新工作目录写入文件，可以用已安装的 `2df30ff` 目录作为只读输入。

| 组件 | 固定提交或校验值 |
| --- | --- |
| Reims vGPU | `2df30ffea95510a7f4c775967941979e2b49ef64` |
| Reims QEMU | `e6d7cb7422cd85b5afcec1cf7206d37a638f7f39` |
| Metal2Vulkan | `19090d5f2e60185359200046e0b72e96ce60099a` |
| QBridge | `42cf5d4d34372b82d3856b9e5c51c01bb80fe97c` |
| 官方源码归档 SHA-256 | `078809ae654acfa8de55744edfb197402ce73c896d053fa534bd6ea212bcb90f` |

1. 从[官方运行时发布页](https://github.com/reims-go/reims-vgpu/releases/tag/runtime-2df30ff)下载 `reims-runtime-src-2df30ff.tar.zst`。Windows 端已有官方 `2df30ff` 时，找到 Reims-Go 数据目录中的 `runtimes/2df30ff`。也可从同一发布页下载并解压 `reims-runtime-win-x64-2df30ff.tar.zst`，使用包含 `manifest.json` 的目录。
2. 在 Windows x64 的 MSYS2 CLANG64 中准备 Git、Rustup 及 Reims vGPU 官方构建依赖。Rust 使用 `nightly-2026-11-03-x86_64-pc-windows-gnullvm`。MSYS2 工具链还需要用于设备树的 `mingw-w64-clang-x86_64-dtc`。使用不含空格的新工作目录。可参照上游源码归档中的 `README.md` 和 `MSYS2-PACKAGES.txt`。[上游 Windows 构建文档](https://github.com/reims-go/reims-vgpu/blob/2df30ffea95510a7f4c775967941979e2b49ef64/scripts/install-ctl.sh)
3. 在本仓库源码目录打开 CLANG64，运行以下命令。把示例中的归档、Reims-Go 数据目录和新工作目录替换成实际路径。

```bash
rustup toolchain install nightly-2026-11-03-x86_64-pc-windows-gnullvm --profile minimal
git clone https://github.com/maasir554/qbridge.git /d/reims-build/qbridge
git -C /d/reims-build/qbridge checkout --detach 42cf5d4d34372b82d3856b9e5c51c01bb80fe97c

bash scripts/build-usb-runtime-2df30ff.sh \
  /d/reims-build/reims-runtime-src-2df30ff.tar.zst \
  /d/Reims-GoData/runtimes/2df30ff \
  /d/reims-build/qbridge \
  /d/reims-build/2df30ff-usb2
```

脚本校验官方源码、检查基础运行时及 QBridge 的版本，运行 QBridge 测试，编译带 WHPX 和 Reims vGPU 的原生 QEMU，并检查打包输入中的 `usb-ip`、`reims-graphics-pci` 和 WHPX。成功后在工作目录的 `dist` 生成以下文件。

| 文件 | 用途 |
| --- | --- |
| `reims-runtime-win-x64-2df30ff-usb2.zip` | 在 Reims-Go 的「内核 → 导入运行时包」中选择，确认当前运行时变为 `2df30ff-usb2` |
| `reims-runtime-src-2df30ff-usb2.tar.gz` | 保存本地构建对应的源码和补丁 |
| `SHA256SUMS.txt` | 校验上述两个包 |

回退时先在助手中释放 iPhone，再正常关闭将要切换的虚拟机，在「内核」选回 `2df30ff` 或之前用过的运行时。曾挂起的虚拟机要用创建挂起状态的运行时恢复，然后关机切换。

QBridge 的 QEMU 适配器声明 MIT，整库的再分发许可待确认。仓库公开的是本项目的脚本和补丁，运行时 ZIP 及对应源码由脚本在本地生成。[第三方来源](../NOTICE.md)

### 构建 USB 运行时 2df30ff-usb1

旧发布页曾指向 `2df30ff-usb1`。新安装请使用[当前构建步骤](#构建-usb-运行时-2df30ff-usb2)。已有 `2df30ff-usb1` 可保留用于回退。

## 构建带 QBridge 的运行时

以下是旧版 `3731afd` 实验运行时的构建步骤。在 Windows 的 MSYS2 CLANG64 终端中准备已初始化子模块的 [Reims vGPU](https://github.com/steelbrain/reims-vgpu) 工作副本和 [QBridge](https://github.com/maasir554/qbridge) 工作副本。实测基线如下：

| 组件 | 提交 |
| --- | --- |
| Reims vGPU | `3731afd9b13416a24f74ec27a90b3913aef2dcc0` |
| Reims 的 QEMU 子模块 | `4571bc5fecb039e8cfd6837e077810fbe074e11b` |
| QBridge | `42cf5d4d34372b82d3856b9e5c51c01bb80fe97c` |

按上游 Reims vGPU 的 Windows 构建要求准备 CLANG64 工具链，然后运行：

```sh
bash scripts/build-qbridge-runtime.sh /path/to/reims-vgpu /path/to/qbridge /path/to/new-build-directory
```

脚本会编译 QBridge 和原生 QEMU，并检查 `usb-ip` 与 `reims-graphics-pci`。输出含 `data/reims-ctl/qemu/current` 和构建来源记录。用 [打包脚本](../scripts/package-qbridge-runtime.py) 将此 QEMU 与对应的官方 Reims 基线运行时目录组合。向 `--runtime` 传入含 `bin` 和 `share` 的构建目录，向 `--qbridge-source` 传入构建保留的 `qbridge-source`。`--qemu-source` 使用对应提交的独立源码副本，并在该副本中应用实际使用的运行时补丁。源码副本还需要包含构建所用的 `hw/usb/dev-usbip.c`，可从构建保留的 `qbridge-source/qemu/hw/usb/dev-usbip.c` 复制。用 `python scripts/package-qbridge-runtime.py --help` 查看全部输入。Reims-Go 的「内核 → 导入运行时包」可导入生成的 ZIP。公开分发运行时应随包提供对应完整源码和上游许可。

## 发布 Windows 插件

[Windows 插件构建工作流](../.github/workflows/usb-plugin.yml)固定了上面的 Reims-Go 源码提交和打包所用 CLI 的 SHA-256。工作流运行 Go 测试，以 Reims-Go CLI 打包并进行静态检查，生成 Windows 插件 ZIP、SHA-256 校验文件和扫描报告。

在 Actions 手动运行工作流可下载构建产物。在 `main` 上勾选「Publish the Windows prerelease from main」，或推送与插件清单版本一致的 `usb-plugin-v<版本>` 标签，即可由工作流发布 GitHub 预发布。上架时使用预发布里的 ZIP 文件名和 SHA-256，在 [Reims-Go 插件市场](https://github.com/reims-go/plugins)登记。

## 发布助手更新

以助手版本建立正式 Release。应用从此仓库的 `releases/latest` 读取以 `v1.6` 一类格式标识的最新正式版。助手 DMG 需命名为 `Reims-USB-Passthrough-Assistant-<版本>.dmg`，作为 Release 附件上传。预发布、草稿和版本较旧的包不会触发更新。GitHub 提供的附件 SHA-256 和文件大小用于下载校验。[GitHub Release API](https://docs.github.com/en/rest/releases/releases#get-the-latest-release)
