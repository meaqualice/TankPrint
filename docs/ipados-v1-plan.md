# TankPrint iPadOS v1 规划与交接文档

> **版本定位**：稳定版 v0.7.4（17）；本分支是 0.8.0（18）本地工程候选。macOS 14+ / iPadOS 17+ · Swift 5 · `LicenseRef-MITNC-1.0`。M1–M3 的历史验收与本次 M4 的模拟器验证分开记录；[M4 候选验收与边界](v0.8.0-candidate.md)。
> **文档用途**：从云端 Linux 环境切换到本地 macOS（Xcode）开发时的需求与技术边界清单，并记录 M1–M3 实机踩坑与完成状态。

---

## 1. 背景结论（为什么先做 iPadOS，暂不做 Linux/Windows）

- **代码规模**：`Sources/` 与 `Resources/Word.applescript` 合计 **8,044 行**（其中 UI 视图/控制层 6 个文件合计 **3,085 行**，约 38%）。
- **跨平台对比**：
  - **Linux（难度约 3.5/5）**：`libcups` 和 LibreOffice headless 可沿用，但 UI 需全部重写，PDFKit/CoreGraphics（含 300/600 dpi 分条灰度与二值化）和 HEIC 解码需替换。
  - **Windows（难度约 4.5/5）**：除重写 UI 和替换 PDF 引擎外，没有原生 CUPS，打印栈（IPP/Spooler）也需重写。
  - **iPadOS/iOS（难度约 2 ~ 2.5/5，仅 AirPrint）**：Swift、SwiftUI、Combine、CryptoKit、PDFKit、CoreGraphics 全部同源，双面规划/恢复/状态机与核心拼版逻辑可高比例复用。
- **战略判断**：现阶段继续深耕 Apple 生态（打磨 macOS v0.7.1 的 4 项 P2 维护与 2 项外部验收，并按需向 iPadOS 延伸）投入产出比最高。

---

## 2. 已确认的 iPadOS v1 决策

| 维度 | 决策 |
| --- | --- |
| **目标设备与系统** | 先做 **iPad（iPadOS 17+）**，底层架构预留 iPhone 适配空间 |
| **代码组织** | **同仓抽共享核心模块** + 新增 iPadOS Target（避免双份双面算法分叉） |
| **打印传输后端** | v1 只接 **系统 AirPrint**，通过 `QueueService` / `PrintTransport` 抽象预留以后扩展直连 IPP/IPPS |
| **双面发单方式** | 默认用 `UIPrinter` **锁定同一台设备静默发两趟**，避免第二趟误选打印机或改错设置 |
| **手动双面与恢复** | 保留**冻结双趟 PDF 持久化 + 断点续打/损坏纸补打**；去掉 CUPS 作业号查单，改由用户肉眼确认出纸 |
| **窗口模型** | v1 **单窗口**（用标签/Sheet 切「打印队列 / 任务与恢复 / 设置」），恢复目录简化为单份 `Pending` |
| **DOCX 处理** | v1 **不做直转**，仅接收 PDF 与图片；遇 DOCX 友好引导在 Word/Pages/WPS 导出 PDF 后导入 |
| **文件导入入口** | 「文件」选择器、拖拽导入、`Document Types`（用 TankPrint 打开）；Share Extension 放到后续按需补 |
| **预设互通** | 沿用现有 **JSON 导入导出**（纯本地离线、零 iCloud 权限配置） |
| **渲染与内存** | 保留分条（banded）渲染，默认 **300 dpi**、**600 dpi** 显式可选并加资源提示；切后台安全保存进度 |
| **分发计划** | 先面向自己 / 小范围 **TestFlight** 测试，暂不急着上 App Store |

---

## 3. AirPrint v1 能力范围

### 可直接实现（核心在本地 PDF 预处理完成）

- **文档队列**：PDF、JPEG、PNG、HEIC、TIFF 的导入、排序、移除；文件选择器、拖拽与 Open-in。
- **页码选择**：全部 / 单页 / 多段范围（支持中文逗号、去重、越界校验、跨文件连续编号、不同文件从新纸开始）。
- **拼版与预览**：每面 1/2/4/6/8/9/12/16/25 页、行/列优先、同页重复、小册子折页重排与补白、横纵向、缩放、额外边距、格间距、矢量边框、预览边界线、用纸量估算、「原稿 / 拼版」缩略图与缓存预览。
- **导出 PDF**：将拼版/小册子结果直接导出到「文件」或系统分享。
- **颜色处理**：彩色原样输出；应用端灰度转换 + 纯黑白二值化（阈值 152），配合 `UIPrintInfo.outputType`（`.grayscale` / `.photo` / `.general`）提示。
- **基础自动双面**：选定 `UIPrinter` 并 `contactPrinter` 后读取 `supportsDuplex`，设置 `UIPrintInfo.duplex`（`.longEdge` / `.shortEdge`，小册子用短边），文件间补白由 TankPrint 提前写入 PDF。
- **轻量纸张匹配**：在 `printInteractionController(_:choosePaper:)` 回调中读取 `UIPrintPaper`（含 `paperSize` 与 `printableRect`）。
- **手动双面与断点续打**：复用 `DuplexPlanner`，本地生成两趟 PDF（多份在 PDF 内展开，只需翻纸一次）；按 `UIPrinter.url` 保存“反转第一趟 / 第二趟旋转 180° / 补白微标记”；支持从第 K 张重切冻结 PDF 续打。
- **预设与多语言**：预设增删改查、排序、图标、JSON 导入导出；中/英/系统语言即时切换；导出/打印四页方向测试 PDF 与实验样稿（不含 IPP `Validate-Job` 探测）。

### AirPrint 不支持的边界（v1 明确弱化或隐藏）

- 无纸盒（tray）、介质类型（厚纸/光面等）、具体分辨率（如 1200 dpi）、渲染意图、内容优化和无边距强控。
- 无 `skip-blank-pages=false` 请求（**「补白微标记」2 pt 黑点兜底更有价值**）。
- 无后台队列监控、暂停/继续/取消已提交作业、`job-media-sheets-completed` 出纸计数及 `Validate-Job`。
- 无严格队列 UUID 身份指纹（仅能依赖 `UIPrinter.url` + 名称）。
- 无 DOCX 直转（Word/LibreOffice），无 USB 打印机支持（仅限 AirPrint 网络设备）。

---

## 4. 源码模块复用与解耦清单

> 现有代码已经具备良好的注入边界，如 `QueueService`（`Sources/QueueService.swift#L6-L19`）、`PrintJobManager`（`Sources/PrintJobManager.swift#L20-L34`），以及 `PrinterSession` / `WorkspaceSettings` 的 `defaults` 注入。

| 类别 | 文件（行数） | iPadOS 策略 | 主要改造点 |
| --- | --- | --- | --- |
| **直接/近乎直接复用** | `Localization.swift` (35)<br>`Updates.swift` (58)<br>`BackgroundRead.swift` (84)<br>`PrintResources.swift` (108)<br>`WorkspaceContext.swift` (123)<br>`Capabilities.swift` (184)<br>`QueueService.swift` (239)<br>`DuplexPlanner.swift` (303)<br>`DuplexContinuation.swift` (273)<br>`DuplexRecovery.swift` (387)<br>`DocumentSession.swift` (366)<br>`PrintJobManager.swift` (765) | 放入 **共享核心模块** | 移除对 macOS 专属 `Printing.h` / `libcups` 默认实参的直接引用（改为由平台 Target 注入 `QueueService`）。保留 `CGPDFDocument` / `CGContext` / `CryptoKit` / `Combine`（iPadOS 均原生支持）。注意 `DuplexRecovery.swift` 的默认目录按平台区分（iPadOS 单窗口用 `Application Support/Pending`）。 |
| **薄适配后复用** | `Core.swift` (562)<br>`PrintingTools.swift` (392) | 放入 **共享核心模块** + `#if os(...)` shim | `NSImage` → `UIImage`；`NSColor` → `UIColor`；`NSGraphicsContext` → `UIGraphicsPushContext`；`Core.swift#L316` 磁盘容量查询 iOS 用 `.volumeAvailableCapacityForImportantUsageKey`；`Core.swift#L352` 灰度默认分辨率在 iPadOS 默认 300 dpi（600 dpi 可选）。 |
| **仅 macOS Target** | `Printing.h` (86)<br>`Printers.swift` (263)<br>`Jobs.swift` (453)<br>`Word.swift` (240)<br>`Resources/Word.applescript` (38) | 留在 **macOS** | iPadOS 侧不编入 `libcups` 和 Word/LibreOffice 调用；新增 AirPrint 传输适配器（实现 `QueueService` 所需接口）和 DOCX 拦截提示。 |
| **iPadOS 新建 / 重写 UI** | `App.swift` (1020)<br>`Studio.swift` (700)<br>`DuplexViews.swift` (656)<br>`WorkspaceViews.swift` (460)<br>`ToolViews.swift` (146)<br>`Workspace.swift` (103) | 保留 macOS，另建 **iPadOS 视图层** | `NSOpenPanel`/`NSSavePanel` → `.fileImporter`/`.fileExporter`；`NSAlert` → `.alert`/`.confirmationDialog`；`PDFView` → `UIViewRepresentable`；`NSEvent` → `.onKeyPress`；单窗口用标签/Sheet 组织「队列 / 任务与恢复 / 设置」。 |

---

## 5. 动手开发时的 7 个关键技术坑

1. **`UIPrinter` 锁定与重连**
   - 每次提交前必须重新调用 `contactPrinter(_:)` 验证设备在线与 `supportsDuplex`。
   - 路由器重启或 DHCP 变更可能导致 `.url` 失效：**失败时禁止静默回退到其他打印机**，应暂停并提示用户重新选机确认。
   - 需在 iPadOS Target 的 `Info.plist` 中保留 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices`（参考现有 `Info.plist#L12-L13`）。
   - **真机实测坑 A（Wi-Fi 限制 IP 地址追踪）**：iPadOS Wi-Fi 设置若开启「限制 IP 地址追踪」，`PrintKit` 会出现 Bonjour 能搜到设备但连接 30 秒超时、原生面板自动退回“未选择打印机”的现象。
   - **真机实测坑 B（AirPrint `face-up` 自动倒序）**：`UIPrintInfo` 无 `outputorder=normal` 接口；对声明 `output-bin=face-up` 的喷墨机（如 HP Smart Tank 510），`PrintKit` 会自动倒序输出单面 PDF。iPadOS 传输层需在手动双面提交前默认预反转 PDF 页序（`compensateAirPrintFaceUpReverse = true`，按 `UIPrinter.url` 可关闭），以严格对齐 macOS `DuplexPlanner` 的成品顺序。

2. **文件安全域与后台挂起**
   - 来自「文件」选择器或 Open-in 的 URL 是 security-scoped URL：导入时必须 `startAccessingSecurityScopedResource()` 并**读入/拷贝本地副本**，不要只存外部引用。
   - iPadOS 切后台很快会挂起应用：渲染与两趟状态变更需**原子落盘**，关键步骤可辅以 `beginBackgroundTask`，回到前台时刷新状态提示用户核对。

3. **共享核心抽离不要破坏现有 macOS 回归**
   - 保留现有 `./build.sh`、`./build.sh test`、`./Tests/window-smoke.sh` 和 GitHub Actions macOS 工作流（`.github/workflows/ci.yml`）全绿。
   - 共享核心可优先考虑独立 Swift Package 或清晰的 `Sources/Shared` + `Sources/macOS` + `Sources/iPadOS` 目录分层，避免 `libcups` / `AppKit` / `Word` 漏进共享层。

4. **双面确认页文案与防重复提交**
   - AirPrint 模式下，隐藏或替换所有“CUPS 作业号 / 系统队列计数 / 暂停取消作业”表述，明确改为**“请肉眼确认本趟全部纸张已完整出纸”**。
   - 保留 `attempt` 标识与防双击锁，避免 `completionHandler` 延迟或网络抖动时误发两次。

5. **内存、HEIC 与 600 dpi 峰值控制**
   - `Core.swift#L356` 已有分条渲染（超过 10,000,000 像素时按 1,024 行分条），在 iPadOS 上务必保留并配合 `autoreleasepool`。
   - 在 **4GB–6GB 内存级别** 的真机 iPad 上重点压测：多张高像素 HEIC 连续导入、以及 600 dpi 灰度/二值化导出与打印准备的峰值内存。
   - 若未来补 **Share Extension**，记住扩展内存上限很紧（约百 MB 级），扩展内只做文件转存到 App Group 并拉起主应用，绝不做 PDF 渲染。

6. **Xcode / TestFlight 打包必查项**
   - 准备 iOS 规范 AppIcon（无透明通道）与启动屏配置。
   - 设置 `ITSAppUsesNonExemptEncryption = false`（仅使用系统 HTTPS / SHA256，免重复答出口合规）。
   - 提前补齐 `PrivacyInfo.xcprivacy`（使用 `UserDefaults` 需声明 Required Reason API `CA92.1`）。
   - `CFBundleDocumentTypes` 支持 PDF / JPEG / PNG / HEIC / TIFF（DOCX 可选注册用于弹窗引导导出 PDF，或仅在文件选择器内提示）。

7. **许可证说明（已切换为 `MITNC-1.0`）**
   - 项目自 v0.7.2 起已将许可证由 `GPL-3.0-only` 更换为 **MIT + NO CLAUDE License (`MITNC-1.0`)**（`LicenseRef-MITNC-1.0`，见 `LICENSE`），属源码可用许可（非 OSI 开源许可），禁止 Anthropic / Claude 相关主体使用，同时避开了 GPLv3 与 App Store DRM 条款的兼容性争议。若未来接收外部贡献 PR，仍建议提前约定许可授权。

---

## 6. 本地 macOS 建议实施步骤

- **✅ M1：抽离共享核心（不改功能）**
  - 按第 4 节拆分平台无关代码至 `Sources/Shared/`、`macOS` 专属代码至 `Sources/macOS/`，补薄 `#if os(...)` 图形类型垫片。
  - 验收：macOS 上 `./build.sh test`、`./Tests/window-smoke.sh`、`./build.sh` 与跨平台 `-typecheck` 全绿。
- **✅ M2：搭建最小 iPadOS Target（无打印，先跑通文档流）**
  - 单窗口 SwiftUI 壳子：文件选择器 + 拖拽 + Open-in → 拼版/小册子/预览 → 导出 PDF；遇 DOCX 弹出导出 PDF 引导。
  - 验收：模拟器与真机均可导入 PDF/JPEG/PNG/HEIC/TIFF、预览与导出正确，内存稳定。
- **✅ M3：接入 AirPrint 与双面状态机**
  - 实现 `AirPrintTransport`（`UIPrinterPickerController`、`contactPrinter`、`UIPrinter` 锁定直发、`choosePaper` 匹配）。
  - 接入冻结双趟 PDF 持久化、用户出纸确认 UI、断点续打/损坏纸重建、按 `UIPrinter.url` 存纠错与补白偏好，以及 `output-bin=face-up` AirPrint 自动倒序补偿。
  - 验收：iPad 真机实体打印与手动双面测试通过。
- **M4：工程候选与体验打磨；分发待后续授权**
  - 本分支验证未签分发的设备归档、隐私声明、图标和中英说明；窗口、预览、选机与重连采用独立模拟器和无纸驱动。
  - 未提交 TestFlight；分机型真机矩阵、正式签名/账号信息和公开隐私政策待开发者确认。
  - 后续按需评估：Share Extension、iPhone 紧凑布局、局域网 IPP/IPPS 直连后端、iPadOS 多场景双窗口。

---

## 7. 给本地开发环境的一句话开场 Prompt（可选）

> 请先阅读本仓库的 `docs/ipados-v1-plan.md`（或粘贴本文件），按 M1 阶段先把 `Sources/` 中与 `libcups` / `AppKit` / `Word` 解耦的共享模块方案列出来给我确认，暂不改动现有 macOS 行为，确保 `./build.sh test` 和 `./build.sh` 全绿。
