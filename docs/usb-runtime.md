# Windows x64 USB 内核候选：c3f4008-usb1

目标是沿用现有插件、导出端和 macOS 助手的 USB/IP 流程，**不是**替换已验证的 `2df30ff-usb2`。Reims-Go [v0.3.0](https://github.com/Nwflower/Reims-Go/releases/tag/v0.3.0) 对应 [Windows x64 稳定运行时 c3f4008](https://github.com/reims-go/reims-vgpu/releases/tag/runtime-c3f4008)。官方 `usb-redir` 和本项目的 `usb-ip` 是不同后端，不能同时接管同一台手机。候选保留前者的编译选项，并给后者打入 QBridge 和 xHCI 补丁。官方兼容模式的子包只由官方内核提供，不能当作社区版的功能重新打包。

## 本地构建

在 Windows x64 的 MSYS2 CLANG64 新终端执行。需要 Git、curl、GNU tar、zstd、Python 3.11+ 和 Rustup，还需安装对应官方源码中 `scripts/install-ctl.sh` 列出的 CLANG64 依赖（含 usbredir、dtc、gnutls、spice-protocol）。目标路径必须在 Git 工作区外、不含空格且不存在，父目录已存在。仅在新目录中解包、编译，不读写现有内核或虚拟机。

```bash
rustup toolchain install --profile minimal nightly-2026-11-03-x86_64-pc-windows-gnullvm
bash scripts/build-usb-runtime.sh /d/reims-build/c3f4008-usb1
```

脚本自动获取并校验固定版本的官方源码、运行时及 QBridge 提交。已下载时，在新目录参数后依次加上存放原始两个 `.tar.zst` 的目录、包含指定提交的 QBridge Git 工作区。可在命令的脚本名后加 `--prepare-only` 只校验输入和应用补丁；这一步也可在 Linux 使用，**不代表 Windows 成功构建**。更新上游基线时先查稳定发布记录和归档 SHA-256，再核对运行时清单、QEMU、Metal2Vulkan、启动器、依赖及补丁；不接受未知版本或仅修改文件名的压缩包。

| 输入 | 固定版本 |
| --- | --- |
| Reims-Go v0.3.0 | `80561fbb5b5a5cf563220ce20f8b15dc32ffcf2c` |
| Reims vGPU | `c3f40085662c5d85682df33ac62afc6e7e33a96f` |
| QEMU | `e117172bfe0b1fd4366c1ab7cc0a6ae1ec259f81` |
| Metal2Vulkan | `50b6b515df14434eeaa2319cdca88b501dcbcce5` |
| QBridge | `42cf5d4d34372b82d3856b9e5c51c01bb80fe97c` |

## Windows 插件与控制器

此分支使用独立插件候选版本 `0.1.0-beta.7`。官方 `c3f4008` 在常见的短 NTFS 路径沿用虚拟机目录下的 `qmp.sock`，部分路径改用数据根目录 `tmp/reims-ctl` 下的套接字。插件只检查本机该虚拟机规范目录对应的哈希名称，不扫描其他虚拟机。PID 仍只从该虚拟机的目录读取。只支持 Reims-Go 的默认虚拟机目录布局；外置自定义目录不在本次验证范围内。

备用路径需要新插件和同一版本控制器配合。测试时先留存旧配置，在独立测试环境按[首次配置](build.md#首次配置一键连接)用本分支的脚本生成配置，不要单独覆盖已有控制器。未更新的控制器不会自动获得备用路径支持。现有 `0.1.0-beta.6` 和 `2df30ff-usb2` 仍保留。

## 验证与回退

构建在新目录的 `dist` 生成 `reims-runtime-win-x64-c3f4008-usb1.zip`、配套源码和 SHA-256。仅供本地测试，QBridge 整库再分发许可尚未确认。自动检查不会上传该内核、发版、接管 USB 设备或修改用户的虚拟机。

### 已验证的边界

[Windows 原生检查（代码提交 6141924）](https://github.com/mango6i/reims-go-usb-passthrough/actions/runs/49064437985)已通过：编译插件、检查插件和 QMP、运行 QBridge 测试、构建 QEMU、检查隔离后的设备类型与 WHPX 编译选项，并将实际生成的 ZIP 用 v0.3.0 的导入器在临时数据目录验证两轮。导入测试只确认旧版目录中的标记文件没有被改动，**没有启动虚拟机、恢复旧系统或连接真实 iPhone**。

### 发布前必须做的隔离冷启动与回退演练

切回旧内核不等于恢复原虚拟机。首次用新内核启动时，旧虚拟机如果没有显式指定磁盘控制器且未挂载安装器，可能从 SATA 迁移至 NVMe；启动过程也可能重建 OpenCore。只恢复系统盘或只选回旧内核不能撤销全部变化。

1. 先释放 USB，确认设备已回到 Windows。若虚拟机已挂起，先用原配内核恢复，再正常关机；不得跨版本恢复挂起状态。保留原启动器、内核 `2df30ff-usb2`、插件、控制器及其配置和客体助手，确认原版可冷启动。
2. 优先使用一次性测试虚拟机。在独立测试进程中分别指定新的 `REIMS_GO_DATA_ROOT` 和 `REIMS_GO_LOCATION_FILE`，不要改写日常使用的 `location.json`。检查配置、注册记录、共享目录和控制器中的绝对路径均指向隔离副本。若需要验证已有系统的迁移，必须在完全关机后制作独立冷备，保留 VM 配置、OpenCore/EFI、固件变量、所有磁盘、快照及完整的 backing file 依赖链。另从备份制作测试副本，逐层确认未指向原盘或只读备份；不能确认就不要启动。
3. 在测试目录导入前运行 `sha256sum -c SHA256SUMS.txt`。验证 WHPX 冷启动、普通模式 iPhone 连接、释放、同口重连、访达和 Xcode 识别；不做刷机测试。释放设备后检查 Windows 驱动是否恢复。
4. 关机后在隔离环境用未被修改的冷备另建还原副本，配回原版整套组件，用原内核冷启动并复测磁盘、共享目录和 USB 连接/释放。只有这一步通过，才算完成回退演练。使用官方 Wire 2 仍需原官方内核。
