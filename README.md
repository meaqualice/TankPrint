<p align="center"><img src="docs/icon.png" width="96" alt="TankPrint 应用图标"></p>

# TankPrint

**简体中文** · [English](README.en.md) · **公开稳定版 [v0.7.4](https://github.com/meaqualice/TankPrint/releases/tag/v0.7.4)** · macOS 14+ / iPadOS 17+（源码） · [MITNC-1.0](LICENSE)

TankPrint 是一款原生 Apple 平台打印工具，支持跨文件选页、预览、拼版、PDF 导出和双面打印。macOS 使用现有 CUPS 打印队列，iPadOS 使用系统 AirPrint；无需替换打印机驱动，实际打印选项取决于设备能力。

![主窗口的四合一预览](docs/screenshots/screen-zh-Hans-main.png)

## 下载与安装

- **macOS（Apple Silicon / Intel）**：[下载 DMG](https://github.com/meaqualice/TankPrint/releases/download/v0.7.4/TankPrint-0.7.4-macOS-universal.dmg) 或 [ZIP](https://github.com/meaqualice/TankPrint/releases/download/v0.7.4/TankPrint-0.7.4-macOS-universal.zip)，将 TankPrint.app 放入「应用程序」。
- **iPadOS**：可在 Xcode 打开 TankPrintiPad.xcodeproj 自行构建；目前仅发布源码，无已签名安装包或 TestFlight 分发。
- macOS 安装包为临时签名，未经 Apple 公证，系统可能阻止打开。下载同版本的 [SHA256SUMS.txt](https://github.com/meaqualice/TankPrint/releases/download/v0.7.4/SHA256SUMS.txt)，可在下载目录运行相应校验命令：

```sh
grep 'macOS-universal\.dmg$' SHA256SUMS.txt | shasum -a 256 -c -
grep 'macOS-universal\.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

应用内「检查更新…」连接 [GitHub 最新稳定版](https://github.com/meaqualice/TankPrint/releases/latest)。替换应用前完成待打印任务；旧 v1 手动双面记录不能恢复或转换。

## 当前功能

- **导入与拼版**：支持 PDF、JPEG、PNG、HEIC 等图片；macOS 还支持通过 Word / LibreOffice 转换 DOCX（iPad 请先转为 PDF）。支持跨文件选页、单面最多拼排 25 页、小册子、重复页、自定义边距、预设与 PDF 导出。
- **打印和恢复**：单面、自动双面、手动双面、逐文件配对补白、多份输出；支持任务断点续打及单张损坏纸的双面重建。iPad 的两趟手动双面使用 AirPrint 直连流程。
- **macOS 快速打印**：主窗口与快速打印独立编辑；支持系统 PDF 菜单入口及快捷键。
- **性能与可靠性**：后台预检和预览、取消与过期结果保护、磁盘预算；macOS 普通和自动双面作业核对队列指纹与唯一提交身份。全分辨率 JPEG 和受支持的 8 位 SDR PNG 优化保留颜色及方向，透明 PNG 保留透明度；其他编码仍走原路径。
- **隐私**：文档转换与排版在本地进行；双平台诊断支持脱敏预览和导出，预设备份另行确认。界面支持简体中文和 English。

## 最新开发进度：v0.8.0（构建 18，未发布）

- **Word（P2-3）：** Word 16.108.2 正常退出并重新启动后恢复本地 PDF 导出，未更新 Word 或扩大权限，诊断结束后默认打印队列配置与原设置一致。与 LibreOffice 的真实合成稿双引擎版面对照均为 2 页，字体、跨页表格、公式及审阅标记实测通过，渲染差异保留。内部根因尚未确定；若再次发生 -1708，可保存文档、⌘Q 完全退出 Word 后，在 TankPrint 中主动重试。不会自动退出 Word 或自动切换引擎。
- **iPadOS（M4）：** AppIcon、中英离线隐私说明、出口字段及未签分发设备归档通过工程核验；横竖屏、紧凑分屏布局、大文件预览、首次选机、离线重连和故障提示已实现。5 项模拟器界面用例通过，实际窗口缩至 367pt；两 App 真正并排平铺尚未验收。
- **验证：** 本地完整无纸回归 139 条 PASS，另 10 项模拟 Word 烟测通过；两端严格并发检查、iPad 双 SDK 构建及 macOS 通用包预检通过。真实 iPad/打印机矩阵、Apple 签名公证及 TestFlight 分发仍待完成。本轮未提交实体打印作业。

[完整候选验收记录](docs/v0.8.0-candidate.md) · [Word 复验](docs/docx-v080.md) · [待办路线](TODO.md)

## 使用提示与已知限制

- 可先点「查看 32 页样稿」，完成预览后用 ⌘S 导出 PDF；导出不会提交打印任务。打印前用 ⌘P 核对纸张、份数、页序和装订方向。未知作业结果或纸张数量不符时，先查看设备和任务状态，勿直接重发。
- iPad 系统 AirPrint 面板仅用于一趟任务；PDF 已包含份数，系统面板需保留 1 份、全部页面并核对所选设备。
- 公开 v0.7.4 安装包尚不含上述 Word 恢复流程。如果转换失败，可明确选择「使用 LibreOffice」，检查分页、字体、公式和修订；无需扩大 Word 的整盘权限。[v0.7.4 发布验收](docs/v0.7.4-verification.md)

## 开发与测试

需要 Xcode（含 macOS/iOS SDK）、Python 3 和 Node.js 18+。测试使用合成 PDF 及本机模拟队列，不向实体打印机发单。

```sh
git clone https://github.com/meaqualice/TankPrint.git
cd TankPrint
export CUPS_SERVER=127.0.0.1:1
./build.sh test
./Tests/strict-concurrency.sh
./Tests/window-smoke.sh
./Tests/ipad-build.sh
./Tests/ipad-resource-stress.sh    # 可选：需要安装 iOS 模拟器运行时
./Tools/release-preflight.sh       # 本地验证，不发布
./build.sh
```

窗口测试需要已登录的 macOS 图形会话。更多见 [CI](.github/workflows/ci.yml)、[性能基准](docs/performance.md)、[开发路线](TODO.md) 与 [问题反馈](https://github.com/meaqualice/TankPrint/issues)。

## 版本记录与许可

[最新发布说明](docs/releases/v0.7.4.md) · [CHANGELOG](CHANGELOG.md) · [全部 Release](https://github.com/meaqualice/TankPrint/releases) · [LICENSE](LICENSE)

本项目采用 MIT + NO CLAUDE License (MITNC-1.0)，为源码可用许可而非 OSI 开源许可。项目独立开发，与打印机厂商无隶属关系。

感谢参考项目：[yasasalwis/macos-manual-duplex](https://github.com/yasasalwis/macos-manual-duplex)、[MacroModel/macos-manual-duplex](https://github.com/MacroModel/macos-manual-duplex)、[HP_Smart_Tank_500_MacOS](https://github.com/aff1dav1t/HP_Smart_Tank_500_MacOS)、[FlipStack](https://github.com/Abla25/FlipStack)、[quickprint](https://github.com/Pompe11/quickprint)。
