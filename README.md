<p align="center"><img src="docs/icon.png" width="96" alt="TankPrint 应用图标"></p>

# TankPrint

TankPrint 是一款支持多品牌打印机的原生 macOS 打印工具。你可以把 PDF、图片和 DOCX 放进同一个队列，选择页码、调整每面页数、预览排版，再导出 PDF 或发送给系统打印机。

**[v0.5.1](https://github.com/meaqualice/TankPrint/releases/tag/v0.5.1) · macOS 14+ · SwiftUI · [GPL-3.0-only](LICENSE)**

TankPrint 使用 macOS 已安装的 CUPS 队列，无需替换 AirPrint 驱动。程序根据所选队列和设备声明的能力显示打印选项。项目独立开发，与打印机厂商无隶属关系。

[快速开始](#快速开始) · [已实现功能](#已实现功能) · [已知限制](#已知限制) · [待办清单](#待办清单) · [参考项目](#参考项目)

## 界面语言 · Language

默认跟随 macOS。可在「设置 → Language / 语言 → 界面语言」选择简体中文或 English，切换后即时生效并记住选择。已有的预设名称和打印参数不会被改写。系统对话框和第三方应用返回的错误原文可能仍使用系统语言。

TankPrint follows your macOS language by default. Go to **Settings → Language / 语言 → Interface language** to select English, Simplified Chinese or System default. Changes apply immediately and persist across launches. Custom preset names and print settings stay unchanged.

## 快速开始

从 [GitHub Releases](https://github.com/meaqualice/TankPrint/releases/latest) 下载 macOS 通用版 ZIP，解压后将 TankPrint.app 移至「应用程序」。支持 Apple Silicon 和 Intel。应用采用临时签名，未经 Apple 公证，macOS 可能阻止打开。

如需从源码构建，请在安装了 Xcode 和 macOS SDK 的 Mac 上运行以下命令。构建脚本使用当前机器的架构，生成带本地签名的应用，尚未公证。

```sh
git clone https://github.com/meaqualice/TankPrint.git
cd TankPrint
./build.sh
open build/TankPrint.app
```

PDF 和图片可以直接打开。导入 DOCX 还需安装 [Microsoft Word](https://www.microsoft.com/microsoft-365/word) 或 [LibreOffice](https://www.libreoffice.org/download/download-libreoffice/)。

### 不耗纸试用

1. 点击「查看 32 页样稿」，展开右侧「高级设置」。
2. 将「每面页数」设为 8 或 16。32 页原稿分别排成 4 面或 2 面。
3. 点击「导出 PDF」检查效果。导出按阅读顺序保留一份拼版结果，不包含打印专用的双面补白、逆序和旋转，也不会提交打印任务。

下图为内置样稿经过应用渲染后的第一页。每面 8 页时，原稿旋转以利用横向单格。

| 每面 8 页 · 2 列 × 4 行 | 每面 16 页 · 4 列 × 4 行 |
| :---: | :---: |
| ![每面 8 页的实际输出](docs/sample-8.png) | ![每面 16 页的实际输出](docs/sample-16.png) |

## 已实现功能

| 功能 | 当前支持 |
| --- | --- |
| 打印入口 | 独立控制中心、快速打印窗口、可选的 macOS 打印对话框 PDF 菜单入口 |
| 文档队列 | 打开或拖入 PDF、DOCX、JPEG、PNG、HEIC、TIFF，添加、排序和移除文件 |
| 页码选择 | 全部、指定一页、多段范围，如 `2-5, 8, 11-13`。支持中文逗号，按原稿顺序去重并检查越界 |
| 排版与预览 | 横纵向、缩放、翻页、边界、用纸量估算，每面 1、2、4、8、16 页 |
| 自动双面 | 根据设备声明显示长边或短边翻转。按文件补白，一次提交给打印机 |
| 手动双面 | 长边或短边装订、奇数面补白、第二趟逆序、翻纸确认。两趟锁定同一队列 |
| 打印参数 | 动态纸张与可打印边距、无边距规格、介质、纸盒、质量、分辨率、内容优化和渲染意图 |
| 颜色处理 | 彩色、单色灰度、纯黑白二值化、混合灰度、自动灰度、自动 |
| 预设 | 7 个内置预设，另存自定义预设、设为默认、删除自定义项、JSON 导入和导出 |
| 打印机 | 切换并记住所选队列，区分设备在线状态与队列是否启用，手动刷新及每 30 秒更新 |
| 任务与诊断 | 打印进度与取消、CUPS 作业跟踪、暂停、继续、取消和重试、系统队列查询、查看拟提交参数、导出诊断记录 |

从外部打开快速打印任务时，原队列和选页会暂存，可通过「返回原队列」恢复。单页模式调整打印参数时保留原页。

批量选页按队列连续编号。例如第一份文件有 5 页，选择 `4-7` 将取第一份的第 4、5 页和第二份的第 1、2 页。**不同文件分别从新纸开始**，不会把两份文件拼到同一张纸上。

### 从其他应用打印

先将 TankPrint 放到固定位置，再到「设置」添加 PDF 菜单入口。在原应用中按 ⌘P，打开系统打印对话框的 PDF 菜单，选择 TankPrint。建议原应用保持每面一页，由 TankPrint 负责拼版。要移除入口，可在 Finder 中打开 `~/Library/PDF Services`，移除 TankPrint 别名。

### DOCX 双引擎

在「设置 → DOCX 文档渲染」选择首选引擎。设置影响之后的导入。转换时显示文件进度、引擎和当前阶段。预览和队列会标明实际使用的引擎。

- **Microsoft Word** 为默认引擎。应用通过 AppleScript 打开临时副本并导出 PDF。如果 Word 导出失败且检测到 LibreOffice，会先询问是否仅对本文件切换引擎。
- **LibreOffice** 使用独立的临时配置后台调用 Writer，超时为 120 秒。两种引擎的换行和分页可能不同，打印前请核对预览。
- 导入和提交打印前会检查 Word 占用状态。若原稿在 Word 中打开，请先关闭。若导入后原稿已修改，请移除旧条目并重新导入。
- 按文档内容和引擎在内存中分别缓存 PDF，调整打印参数不需要重新调用 Word。应用退出后缓存失效。

### 打印机能力与自动双面

首次启动时优先使用系统默认的可用队列，否则选取可用队列。手动选过打印机后，程序会记住它。已保存的队列消失时需重新选择，避免误发到其他设备。

- 先查询 macOS CUPS 队列，再对可直连的 IPP/IPPS 设备读取属性。设备离线或通过 USB、Socket 等方式连接时，仍可使用系统队列报告的选项。若能力未知，保留基础纸张、应用端灰度处理和手动翻纸，隐藏硬件自动双面。
- 纸张尺寸和边距同时用于预览、导出和打印。无边距需有可识别的纸张规格或零边距信息。介质和纸盒可能显示驱动提供的原始名称。切换队列、应用旧预设时，请检查调整提示。旧版专用介质编号回退到打印机默认介质，原预设保持不变。
- 在「单双面」中选择设备支持的自动长边或短边。拼版后每份文件若有奇数面，程序会在末尾补一个空白面。例如两份各 3 页的文件，每面 1 页时打印一套用 4 张纸。正反面按阅读顺序一次提交，由硬件翻纸。多份交给 CUPS 逐份处理。
- 发送自动双面任务前会再次核对双面能力、纸张、介质、纸盒及份数。若设备能力变化导致设置不再适用，请刷新并重新确认。诊断页显示拟提交的参数。

### 预览与打印前检查

预览会缓存最近使用的拼版结果，最多 12 面、合计 32 MiB，并预取前后各一面。改份数、调整查看倍率或切换到相同布局的队列可复用预览。更换原稿、颜色、方向或拼版后会按新设置生成。

点「打印」或按 ⌘P，先核对队列、各文件的原稿页、份数和用纸量。队列不可用、页码无效或原稿已更改时，需先解决问题。边距未知、可能裁切、纸盒和介质组合未列出、手动双面未校准等提示需要核对后确认。DOCX 请特别留意批注、修订及分页。

### 手动双面校准

在「设置 → 手动双面 → 双面校准向导」中可直接导出四页 PDF，不会打印。需要实际校准时，请按以下步骤操作。

1. 选择目标队列和纸盒，点「打印两张校准纸」。这会实际提交一份校准样稿，保留原文档队列。第一趟打印第 1、3 页，记录印刷面朝向和最上方的页码。
2. 保持整叠纸的顺序，放回纸盒，记下空白面朝向和先进纸的一边。确认后打印第 2、4 页。若两趟都印在同一面，请翻转整叠纸后重新测试。
3. 等待两张纸全部出纸，像翻书一样左右翻页。记录第 1 页背面是第 2 页还是第 4 页，以及背面箭头是否朝下。核对两张纸后保存。已有同一向导的试印结果也可以点「录入已有测试结果」。

应用按队列保存翻纸图示、第二趟顺序和旋转补偿。改用走纸路径不同的纸盒时，请重新校准。设备跳过空白页时，奇数面的补白可能受影响。

### 黑墨与分辨率实验

在「诊断工具 → 黑墨与分辨率实验」中可预览或导出包含文字、灰阶、细线和二维码的样稿。点「无纸校验单色和 1200 dpi」，分别检查单色、1200 dpi 和组合请求，再点「导出实验记录…」。校验不发送文档，不创建打印作业。即使校验成功，仍需另行验证真实作业的转发、设备接收、耗墨与输出分辨率。分享记录前请检查打印机和队列名称。

### 取消、重试和背面恢复

- 在打印准备期间点「取消」可停止渲染并保留选页。开始提交后，到「打印任务」查看状态。暂停、继续和取消是否生效取决于 CUPS 和设备，已经进入打印机的纸张仍可能输出。
- 本次会话内，已取消或已中止的作业可重试。重试会按原参数重印这一趟的全部内容，包括原份数。背面失败时只重试背面。请先核对已出纸张，必要时重新整理纸叠。
- 等待翻纸时可以退出。重新启动后，先核对原打印队列与份数，确认正面全部出纸且背面尚未提交，再放回纸叠并点「打印背面」。缺纸或离线时，先检查系统队列中已有的任务，避免重复提交。

## 权限与数据

- TankPrint 在本机处理文档，不通过项目服务器转换文件。打印时，CUPS 会把作业发送到你选择的打印队列。
- 查询局域网 IPP 或 IPPS 设备状态可能需要本地网络权限。其他连接方式可能显示「在线状态未知」。
- 首次调用 Word 时，macOS 可能要求允许自动化控制。Word 如请求转换目录访问权限，只需选择 `~/Library/Caches/local.tankprint.desktop/Word`。转换完成后应用尝试清理临时副本，异常退出可能残留文件。
- 添加系统 PDF 菜单入口是可选操作。构建和启动不会修改系统默认打印机。

## 已知限制

- 已有队列查询及模拟 IPP 自动化测试。个别纸张、纸盒、介质与自动双面组合可能受到驱动限制，启用跳过空白页的设备也可能影响文件间补白。跨品牌实际出纸仍需逐机验证。
- **单色请求不能保证只消耗黑墨。** 分辨率列表只包含探测到的请求值，实际输出由驱动和设备决定。应用端灰度与二值化处理在草稿、普通质量下使用 300 dpi，高质量使用 600 dpi。
- CUPS 完成不保证实际出纸。异常原因以队列上报为准。状态未知或上次背面提交结果不明时，应用不会自动重发。
- 手动双面在 `~/Library/Application Support/local.tankprint.desktop/Pending` 保存一份待打背面 PDF 和作业信息，背面提交成功、正面取消或中止、主动放弃时清除。会话内重试使用当前用户的临时目录，完成或放弃重试后释放。异常退出可能残留临时文件。
- DOCX 仅支持未加密文件。旧版 DOC、DOCM、修订与批注控制、缺失字体检查尚未支持。多页 TIFF 请先转为 PDF。
- 打印和导出会直接将 PDF 写入磁盘。多份打印只渲染一份，由 CUPS 逐份处理，手动双面两趟使用相同份数。高分辨率灰度转换仍可能占用较多内存。未取得设备边距时采用应用预留边距，实际裁切取决于设备和介质。

## 待办清单

详见 [TankPrint 持续优化清单](TODO.md)。本轮改动见[更新日志](CHANGELOG.md)。

## 开发与测试

应用使用 SwiftUI、PDFKit、Core Graphics 和系统 libcups。构建入口为 [build.sh](build.sh)。核心代码包括 [拼版与渲染](Sources/Core.swift)、[文档转换](Sources/Word.swift)、[设备查询](Sources/Printers.swift)、[能力匹配](Sources/Capabilities.swift)、[作业跟踪](Sources/Jobs.swift)、[打印流程](Sources/Studio.swift) 和 [界面](Sources/App.swift)。

基础测试需要 Python 3 生成合成 DOCX 样稿，不需要实体打印机。

```sh
./build.sh test
```

推送至 main 或发起 PR 会触发 [macOS 回归和构建](.github/workflows/ci.yml)。运行 `./Tests/benchmark.sh` 可复测[打印准备性能](docs/performance.md)。

发布时，在 `docs/releases/` 中添加与版本标签同名的 Markdown 发布说明，例如 `v0.5.1.md`。推送与 Info.plist 版本匹配的 `v*` 标签后，[发布工作流](.github/workflows/release.yml)运行回归测试、构建通用应用、检查解压后的签名和架构，并将 ZIP 与 SHA256SUMS.txt 上传至草稿。下载复核后再发布。可用 `./Tools/package.sh v0.5.1` 在本地试构建。

以下可选检查在基础测试之后运行，分别调用本机 Word、LibreOffice 或查询打印机。它们均不会提交打印作业。

```sh
./Tests/word-smoke.sh
./build/word-check --libre
./build/printer-check --live
./build/sample --jobs
./build/sample --validate-ink -interfaceLanguage zh-Hans
```

参见 [P1 无纸验证记录](docs/p1-verification.md)，包括两种 DOCX 引擎的差异和本机 IPP 参数校验结果。

## 参考项目

感谢以下项目提供的实现思路。它们无需作为依赖安装。

| 项目 | 参考内容 |
| --- | --- |
| [yasasalwis/macos-manual-duplex](https://github.com/yasasalwis/macos-manual-duplex) | macOS PDF Services 入口、走纸校准与奇偶页处理 |
| [MacroModel/macos-manual-duplex](https://github.com/MacroModel/macos-manual-duplex) | 双面 PDF 重排、补白和装订方向 |
| [aff1dav1t/HP_Smart_Tank_500_MacOS](https://github.com/aff1dav1t/HP_Smart_Tank_500_MacOS) | HP 打印参数与灰度模式研究，针对 520/540 的驱动实现 |
| [Abla25/FlipStack](https://github.com/Abla25/FlipStack) | 手动双面交互、任务管理、预设和异常场景测试 |
| [Pompe11/quickprint](https://github.com/Pompe11/quickprint) | SwiftUI 批量打印界面与文件队列组织 |

## 许可证

Copyright © 2026 meaqualice。TankPrint 按 [GNU General Public License v3.0 only](LICENSE)（SPDX 标识符 `GPL-3.0-only`）发布，不提供任何担保。
