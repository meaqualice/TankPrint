# TankPrint 持续优化清单

本轮从已发布的 [v0.6.4 · 177e60e](https://github.com/meaqualice/TankPrint/tree/v0.6.4) 继续，完成 P2-1。保留原始编号。下一项为 P2-2，并发边界与取消语义。

| 优先级 | 待办 | 下一步 |
| --- | ---: | --- |
| [P0](#v062-已完成) | 0 | 每次提交运行五组回归 |
| [P1](#v064-已完成) | 0 | 保留无纸回归和窗口集成检查 |
| [P2](#p2-架构兼容性与维护) | 4 | 并发与取消、DOCX 版面、诊断隐私和发布预检 |
| [外部验收](#需要外部条件的验收) | 2 | 取得试印授权或 Apple 发布凭据后分别执行 |

## v0.6.5 已完成

- [x] **P2-1　拆分会话、设备和作业职责。** [Studio](Sources/Studio.swift) 保留窗口绑定、导入导出和确认流程。[文档会话](Sources/DocumentSession.swift) 管理各自的文档、草稿、选页起点、拼版和预览缓存。[队列服务](Sources/QueueService.swift) 可注入设备探测、诊断、作业查询、发送及控制。[作业管理器](Sources/PrintJobManager.swift) 接收确认后的计划，负责准备、提交、状态更新、重试与恢复。取消只作用于对应的准备任务。[工作区](Sources/WorkspaceContext.swift) 共享语言、引擎、预设和校准，协调同名队列占用与跨窗口原稿保护。两个窗口不再通过 `peer` 互写属性，沿用原配置键和恢复格式。

**迁移验收**　[五组新增回归](Tests/SessionBoundaries.swift)验证复制草稿后独立选页、份数和界面通知，校准共享和旧确认失效，设备切换时丢弃迟到结果，同名队列互斥与取消后释放，以及临时文件在重试期间的存续与清理。保留[双面竞态与恢复测试](Tests/DuplexSafety.swift)、[提交复核与原稿保护](Tests/Reliability.swift)和[原生窗口测试](Tests/WindowHarness.swift)。

**无纸验证**　`./build.sh test` 输出 68 条 PASS，中英文各校验 389 条文案。原生窗口、11 组性能基准、Word 与 LibreOffice 转换、Word 占用检测、队列查询、GitHub 版本检查、本地通用版 ZIP 和 DMG 验证通过。三组 CUPS Validate-Job 成功，直连设备 IPP 结果未知。合成打印数据仅发送至本机回环 IPP 接收器，未向实体设备提交作业。

## v0.6.4 已完成

- [x] **P1-7　大文件与设备查询性能。** [文档会话](Sources/Studio.swift)按文档版本、选页、份数及拼版参数复用预览和打印计划。[后台读取](Sources/BackgroundRead.swift)限制并发，支持取消、超时和丢弃过期结果，覆盖导入、预检、导出准备、队列和诊断查询。导出仅在准备成功后替换目标。无法中断的系统调用可能继续运行。[回归](Tests/Responsiveness.swift)和[性能记录](docs/performance.md)覆盖缓存失效、慢查询、取消与迟到结果。
- [x] **P1-8　跨模块集成测试。** [本机 IPP 接收器](Tests/virtual-queue.py)核对 [libcups 提交](Tests/VirtualQueue.swift)的自动短边双面、手动正面和背面，逐份匹配 PDF 摘要、页数及作业属性。[原生窗口测试](Tests/WindowHarness.swift)覆盖恢复、打开 PDF 回调、两窗口菜单与 ⌘P、Esc 取消、关闭窗口后查看任务。修复焦点切换时 ⌘P 误用主窗口的问题。等待超时报告用例与状态。两项均接入主分支与发布工作流。

**无纸验收**　`./build.sh test` 输出 63 条 PASS，中英文各校验 389 条文案。`./Tests/window-smoke.sh`、8 组打印准备及 3 组预览基准、Word 和 LibreOffice 转换、Word 占用检测、系统队列读取、GitHub 版本查询及本地通用版 DMG 和 ZIP 验证通过。三组 CUPS Validate-Job 返回成功，直连设备 IPP 结果未知。仅本机回环接收器收到合成 PDF，没有向实体打印机提交作业。

## v0.6.3 已完成

- [x] **P1-1　复核实际提交参数。** [提交路径](Sources/Jobs.swift)在单面、手动及自动双面、校准、恢复和重试时重新查询能力，并在查询前后检查队列身份摘要。核对纸张和可打印区、纸盒与介质组合、颜色、质量、分辨率、份数、双面和生成的 CUPS 参数。区分能力缺失、明确不支持、拒收和队列被替换。发送前拦截不产生新作业，保留已有重试资格。旧版无身份摘要的任务不能直接续打。
- [x] **P1-4　跨窗口管理任务。** [打印任务窗口](Sources/App.swift)分别观察控制中心和快速打印会话。任一文档窗口关闭后仍可查询和管理。停止轮询后可手动复查。状态未知时经确认可仅移除本地副本，保留系统作业与本次会话历史。
- [x] **P1-5　保护批量导入与导出原稿。** [导入](Sources/Studio.swift)汇总失败项，在用户明确同意前不加入成功子集。[导出](Sources/Core.swift)写入前后核对原稿，保护两个窗口、草稿中的文件及其链接。PDF 和图片允许明确选择导入时的副本。DOCX 继续检查占用和内容变更。临时文件写完后原子替换，取消或失败不提交。
- [x] **P1-6　按文档和页保存选页起点。** 换序及返回草稿保留起点，移除相应文档或重新编辑页码后重置。覆盖 Shift 连选和无效范围修正。

**验收记录**　[新增回归](Tests/Reliability.swift)与原有五组 P0 一起运行。\`./build.sh test\` 输出 58 条 PASS，中英文各校验 388 条文案。8 组性能基准、Word 和 LibreOffice 真实样稿转换、Word 占用检测、队列查询、CUPS 三组 Validate-Job、GitHub 在线版本查询及本地通用版 DMG、ZIP 校验通过。作业提交使用注入的模拟队列，未向实体设备发送作业。两个本机队列均能取得身份摘要，直连设备 IPP 验证结果未知。队列地址与标识完全一致的替换设备可能无法区分。

## v0.6.2 已完成

- [x] **P0-1　背面提交与正面状态一致。** [发送前检查](Sources/Studio.swift)绑定正面、待打任务和重试编号。工作线程在调用发送函数前检查取消。发送已经开始时遇到迟到的取消，保留冲突记录，提示核对两趟作业并阻止重发。
- [x] **P0-2　两个窗口协调同一队列。** 从准备正面到背面完成或明确放弃，另一窗口的打印、试印和重试须等待。可继续编辑、导出或使用其他队列。重启后识别两份记录。保护范围限于 TankPrint 的两个窗口和同名队列。
- [x] **P0-3　确认与提交使用同一计划。** [确认页](Sources/ToolViews.swift)和[预检](Sources/PrintingTools.swift)共用文档版本、参数和校准快照，队列消失后恢复、设备能力变化或另一窗口校准都会使旧确认失效。渲染前后继续检查原稿。
- [x] **P0-4　校验恢复记录。** [RecoveryStore](Sources/Jobs.swift)保存格式版本、任务标识、正背面编号、页数、含纸张尺寸的参数和 PDF 的 SHA-256。拒绝替换、损坏及旧格式记录，保留文件直到用户明确放弃。升级前请在旧版完成待打背面。
- [x] **P0-5　非对称边距下安全旋转。** [渲染](Sources/Core.swift)以可打印布局中心旋转，保持小册子折线居中。预检、预览及拼版缩略图使用背面方向，导出保留阅读方向。四边不等的 A4 样稿覆盖纵横向、长短边、校准补偿和小册子，逐像素核对禁印区与预览。
- [x] **P1-2　预览缓存区分方向。** 缓存键包含横纵向及背面旋转。方形纸张 2、6、8、12 合一切换方向后分别渲染。
- [x] **P1-3　跟踪已提交的背面。** 取得作业号后继续保留记录。重启按原队列和编号查询，背面中止后由用户确认，仅重试背面。完成或明确放弃后清理。

**无纸验证**　[五组专项回归](Tests/DuplexSafety.swift)已接入 \`./build.sh test\`，与[作业测试](Tests/Workflow.swift)和[校准测试](Tests/ToolsCheck.swift)一同运行。完整离线测试输出 54 条 PASS，简体中文和英文各校验 371 条文案。8 组性能基准、Word 和 LibreOffice 转换、队列查询、CUPS 三组 Validate-Job 和 GitHub 更新检查通过。没有向物理队列提交任务。CUPS 接受参数无法证明实体走纸、实际耗墨或物理分辨率。

<details>
<summary>展开 v0.6.1 无纸复现记录和 P0 验收条件</summary>

### v0.6.1 审查记录

优先解决**手动双面的提交时序**。模拟队列已复现界面显示「未发送背面」但发送函数仍被调用。建议先把这条路径写成稳定失败的测试，再修复状态转换。下列「复现」均指无纸实验，「源码」表示从实现推断的风险，「待实测」表示仍缺少设备或真实环境证据。

| 检查范围 | 结果与边界 |
| --- | --- |
| 独立构建和测试 | 从发布标签导出源码，在 Apple Silicon 重新构建，临时签名校验通过。`./build.sh test` 输出 49 条 PASS，含中英文各 358 条文案检查。PASS 行数不等于独立测试用例数。 |
| 性能 | [基准脚本](Tests/benchmark.sh)的 8 种组合均完成。32 页样稿耗时 0.70–2.36 秒，峰值常驻内存约 63–95 MiB。同参数 1 份与 99 份的临时 PDF 大小相同。该测试未测导入延迟和界面响应。 |
| 转换及更新 | Word、LibreOffice 实际转换、Word 占用检测和 GitHub 稳定版查询通过。两份复核 PDF 均为 2 页，只有 Word 版能提取批注正文 NOTE77。 |
| 打印与诊断 | 本机 CUPS 接受单色、1200 dpi 和组合三组 Validate-Job 请求。设备直连未取得结果。未向真实队列提交作业，未验证实体走纸、装订、用墨或物理分辨率。 |
| 额外检查 | 用临时测试程序注入模拟队列、切换窗口、替换合成 PDF，并检查 PDF 像素。模拟流程重复 3 次，主要结果一致。下列新增场景尚未纳入仓库回归。 |

### 打印流程与修改边界

1. [导入与选页](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L450) → [拼版与正反面计划](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Core.swift#L272) → [预览缓存](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/PrintingTools.swift#L3)。检查相同原稿在选页、旋转、补白后是否仍与最终输出对应。
2. [预检](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/PrintingTools.swift#L83) → [用户确认](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/ToolViews.swift#L4) → [后台渲染](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L798) → [CUPS 提交](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Jobs.swift#L54)。保留现有渲染前后原稿校验，补上确认参数和队列能力的一致性检查。
3. [跟踪作业](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L217) → [等待翻纸与恢复](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Jobs.swift#L165) → [发送背面或重试](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L846)。区分本地已准备、CUPS 已接收、队列报告完成和用户已确认出纸。

### v0.6.1 问题与原始验收条件

- **P0-1　保证背面发送与正面状态一致**（复现）。[Studio.swift](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L777) 在安排异步任务前确认正面，稍后的 [submit](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L846) 在 `back` 已清空时仍可能发送。模拟正面连续 3 次查不到，人工确认后、后台任务执行前注入取消，得到「未发送背面」和新的背面作业号。**验收**：绑定正面任务 ID、当前待打背面和发送阶段。发送前已收到取消或中止时，发送次数为 0。已开始发送才收到迟到状态时，保留待核对记录，禁止错误提示和自动重发。覆盖重复确认和重启。
- **P0-2　防止两个窗口在同一队列交错送纸**（复现）。[Workspace](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Workspace.swift#L4) 分开保存两套任务，但没有协调同一纸叠。主窗口与快速打印分别发送四页手动双面，模拟队列连续收到两份正面，两边同时等待翻纸。**验收**：从正面准备到背面结束或明确放弃，另一窗口对同一队列的普通任务、试印和重试都应先提示并等待。不同队列可并行，两边仍可编辑和导出。重启后识别两份待恢复记录。
- **P0-3　让实际提交与确认页使用同一份打印计划**（复现）。[确认页](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/ToolViews.swift#L45) 只用设备状态等字段触发复检，提交时 [重新生成计划](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L795)。快速打印确认页打开时，主窗口[保存新校准](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Studio.swift#L274)，同一四页文档的背面从 2、4 变成 4、2，并额外旋转 180°。**验收**：固定原稿版本、选页、份数、队列、排版和校准。确认与提交使用同一快照，相关设置改变时撤销旧确认并显示差异。覆盖另一窗口校准、队列暂时消失和能力刷新。
- **P0-4　校验待恢复的背面与原任务是否匹配**（复现）。[RecoveryStore.restore](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Jobs.swift#L192) 仅检查 PDF 可打开且页数大于零。将预期 2 面的背面文件换成另一份有效的 1 页 PDF 后仍能恢复。**验收**：持久化任务标识、格式版本、背面面数、纸张尺寸和内容摘要。页数不符、同页数内容替换、损坏和旧版缺少校验信息分别测试。不匹配时阻止发送并提供安全清理入口，旧记录不得静默丢弃。
- **P0-5　旋转背面后仍须落在可打印范围内**（复现）。[Renderer.draw](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Core.swift#L449) 绕整张纸旋转，连非对称边距一起对调。[裁切检查](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/Core.swift#L432) 未考虑该变换。A4 上边距 2 mm、下边距 12 mm，使用铺满可打印区的黑色测试页，预览从下沿约 12 mm 起有内容，短边背面实际 PDF 在约 2.1 mm 就出现黑色，未触发警告。**验收**：按最终纸面坐标计算安全区域，预览和预检覆盖背面。用四边不等的纸张验证纵横向、长短边、校准补偿和小册子，逐像素检查禁印区。

</details>

## P2 架构、兼容性与维护

- [ ] **P2-2　收紧并发边界和取消语义**。使用 Swift 6.4.4、Swift 5 语言模式和 `-strict-concurrency=complete -typecheck` 对照两个版本的应用源码。v0.6.4 输出 16 条警告，v0.6.5 输出 7 条，其中 [WorkspaceViews](Sources/WorkspaceViews.swift) 4 条，[WordConverter](Sources/Word.swift)、[PrintTransport](Sources/Jobs.swift) 和 [BackgroundRead](Sources/BackgroundRead.swift) 各 1 条。警告数含重复位置，不能据此推断竞态数量。临时文件所有者已通过编译器的 Sendable 检查。继续明确 PDFKit 对象、后台闭包和转换引擎的并发边界，验证快速翻页、双窗口并发导出、取消预检以及关闭窗口时的清理，将严格检查加入 CI。
- [ ] **P2-3　加强 DOCX 版面回归**。[双引擎测试](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Tests/WordCheck.swift#L36) 主要比较页数和文本标记，字体、删除修订和批注正文部分只记录结果。v0.6.4 和 v0.6.5 的样稿在两个引擎均为两页，批注正文标记 NOTE77 仅由 Word 导出的 PDF 提取到。补充跨页表格、不同字体环境、公式、批注与修订的可见区域对照，记录引擎版本。核对转换中原稿变更、Word 弹窗超时和临时副本清理，避免将文本可提取当作视觉一致。
- [ ] **P2-4　统一诊断记录和预设的隐私提示**。[诊断导出](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/App.swift#L635) 和[实验报告](https://github.com/meaqualice/TankPrint/blob/v0.6.1/Sources/PrintingTools.swift#L267) 包含打印机名称或队列标识，限定队列的预设也可带出这些信息。提供可预览的脱敏诊断副本，保留原有可恢复的预设备份，并提示两者的区别。切换队列后清空或明确标记旧实验结果，测试分享副本不含私人路径和设备地址。v0.6.4 已在提交参数变化时清空旧实验结果。
- [ ] **P2-5　让发布检查可重复执行**。[发布工作流](.github/workflows/release.yml) 只在推标签后执行完整打包验证。给打包脚本及工作流变更加无发布权限的预检，覆盖版本不符、附件缺失和校验失败。为[更新检查](Tests/UpdateCheck.swift) 补充断网、超时、重复点击、失败后重试和中英文界面状态测试。

## 需要外部条件的验收

- [ ] **实机验证矩阵**（待实测）。另获试印授权后，按机型、连接方式和驱动记录单面、自动双面、手动双面、不同纸盒、非对称边距、跳过空白页和多份小册子的实际结果。真实转发、设备接收、纯黑墨及物理 1200 dpi 仍为未知。优先补充非同品牌设备，区分模拟、队列报告和量测结果。
- [ ] **Developer ID 签名、公证与全新系统安装**。当前无可用 Developer ID Application 签名身份或公证凭据。取得后对发布构建签名并公证，验证公证票据，在未安装过 TankPrint 的 Mac 上从公开发布页下载、安装和首次启动。v0.6.1 的隔离复制检查未覆盖这项验收。

## 验收约定

- 基础回归运行 `./build.sh test`，允许本机回环连接。图形会话运行 `./Tests/window-smoke.sh`，均无需实体打印机。引擎与设备检查见 [开发与测试](README.md#开发与测试)。
- 新增界面文案同步简体中文和英文。涉及选页、拼版或双面的改动同时核对原稿页、输出面和用纸数。
- 设备实测单独记录机型、队列、驱动、纸张和参数。模拟测试不能证明实际走纸、耗墨或物理输出分辨率。

## 历次已完成工作

<details>
<summary>展开 v0.5.0 之后至 v0.6.1 的历史清单</summary>

历史基线为 [0a3f36b](https://github.com/meaqualice/TankPrint/commit/0a3f36b)。以下勾选项保留当时的交付和验证范围。本轮新增的问题与验收条件见上方未勾选项。

### 已完成，保留回归覆盖

- [x] 修改质量、颜色或拼版时保留指定的原稿页。
- [x] 修复 PDF 旋转与裁切坐标，覆盖四种角度与两种裁切状态。
- [x] 快速打印暂存并恢复原队列。批量换序和删除文件时，按文件身份重新映射仍存在的选页。
- [x] 后台生成临时 PDF，按份整理交给 CUPS。32 页单面打印 99 份只需渲染 32 面。
- [x] 按队列和作业编号跟踪本次会话的 CUPS 状态，区分手动双面的正反两趟。

### P0 · v0.5.1 已完成

1. [x] **自动回归与发布准备**。新增 [macOS CI](.github/workflows/ci.yml)、10+10 页换序和删除回归。版本号更新至 0.5.1，已写入[更新日志](CHANGELOG.md)，见 [v0.5.1 Release](https://github.com/meaqualice/TankPrint/releases/tag/v0.5.1)。
2. [x] **准备进度与取消**。单面、正面和背面分别显示面数。渲染逐面、分带和提交前检查取消，保留选页并释放临时目录。
3. [x] **大文件性能**。完成 [8 组性能测量](docs/performance.md)，增加分带灰度转换、输出校验及低磁盘空间提示。
4. [x] **双面恢复**。保存待打背面、原队列、参数、份数和正面编号。重启后人工确认，提交结果不明时不自动重发。
5. [x] **作业控制与故障反馈**。支持暂停、继续、取消、失败重试和单独重试背面。显示队列上报的故障原因。

验证覆盖见[核心回归](Tests/Test.swift)和[模拟队列测试](Tests/Workflow.swift)。重启和通信中断通过重建会话及模拟无应答验证。设备检查只查询状态，未进行实体走纸或断电测试。

### P1 · 性能、设备与打印可靠性（已完成无纸验证）

- [x] **预览缓存**。按文档版本、页组和影响画面的参数缓存，最多 12 面、32 MiB，预取相邻两面。改份数、缩放或切换同布局队列时复用，改颜色、方向或拼版时更新。快速翻页不显示旧结果。
- [x] **动态打印机能力与跨品牌适配**。读取 CUPS 与 IPP，按队列调整纸张、边距、无边距规格、介质、纸盒、颜色、质量和分辨率。去除特定品牌的名称和优先级，切换时校验预设，未知设备回退到基础选项。见[能力回归](Tests/PrinterCheck.swift)。
- [x] **硬件自动双面**。按支持方向显示长边或短边，单作业逐文件补白，提交前复核能力。已覆盖选页、拼版、多份、旧预设、单面回退以及手动双面并存。见[模拟工作流](Tests/Workflow.swift)。实际走纸仍待不同机型验证。
- [x] **双面校准和翻纸图示**。用两张带方向标记的纸确认出纸面、堆叠顺序、进纸方向、逆序与旋转，按打印队列保存。根据校准结果生成翻纸图，验证长短边、奇数面补白和多份整理。
- [x] **打印前检查**。汇总实际原稿页、份数、纸张数和队列。复用已有页码及 DOCX 检查，补充 PDF/图片变更、设备状态、介质冲突、裁切风险和双面校准提示。区分阻止提交的错误和可确认的警告。
- [x] **黑墨与分辨率实验**。制作文字、灰阶、细线和二维码样稿。分别记录应用请求、CUPS 转发、设备接收和实测结果。已分别无纸校验单色、1200 dpi 和组合参数。真实作业转发与接收、纯黑墨和物理 1200 dpi 均为未知。
- [x] **DOCX 转换**。展示转换阶段与引擎，补充 Word 和 LibreOffice 的字体替换、表格、修订、批注及分页用例，记录差异与回退行为。

详见 [P1 无纸验证记录](docs/p1-verification.md)、[预览、校准与打印前检查回归](Tests/ToolsCheck.swift)和 [DOCX 双引擎回归](Tests/WordCheck.swift)。校准走纸使用模拟队列，未提交实体打印任务。

### P2 · v0.6.0 排版和操作体验已完成

- [x] **常用拼版**。支持每面 6、9 页、单元格边框和自定义间距。用横竖混排及末面不足的样稿核对预览、导出和打印布局。
- [x] **扩展拼版**。增加每面 12、25 页、行列优先顺序、自定义边距、同页重复和小册子模式，验证装订页序和补白。
- [x] **缩略图导航**。提供可折叠侧栏、跳转、⌘ 多选、Shift 连选、右键排除和拼版预览。选页与范围输入保持同步。
- [x] **预设管理**。支持编辑、重命名、复制、拖动排序、图标、按打印机保存和最近使用。旧版 JSON 仍可导入。
- [x] **快捷键**。增加 ⌘S 导出、⌘+/− 缩放、⌘0 适合窗口、方向键翻页、⌘R 刷新、⌘, 设置和空格预览，避免干扰文本输入。
- [x] **快速打印独立会话**。在现有草稿恢复基础上支持两个窗口独立编辑文件和参数，验证连续外部打开文件不会覆盖正在编辑的任务。

详见[拼版与会话回归](Tests/WorkspaceCheck.swift)、[各规格方向及像素检查](Tests/Test.swift)和[使用说明](README.md#拼版和小册子)。本轮使用合成样稿核对拼版 PDF 和模拟打印数据，未进行实体装订或走纸测试。

### 发布与维护 · v0.6.1

- [x] **文档**。补充[英文 README](README.en.md)、[中英文实机截图](docs/screenshots)及[问题与功能建议模板](.github/ISSUE_TEMPLATE)。模板提示隐去文件名、路径、队列和设备地址。
- [x] **自动发布**。[版本标签触发测试](.github/workflows/release.yml)、构建 arm64 与 x86_64 通用应用、验证架构、打包并生成 SHA-256 校验和。检查通过后创建草稿 Release，下载复核后手动发布。
- [x] **安装与更新**。提供可拖入「应用程序」的 DMG 和通用版 ZIP，支持[手动检查 GitHub 稳定版](Sources/Updates.swift)。已增加[版本检查测试](Tests/UpdateCheck.swift)和[安装包验证脚本](Tools/verify-release.sh)，覆盖只读挂载、隔离复制、架构、临时签名和包内容一致性。

</details>
