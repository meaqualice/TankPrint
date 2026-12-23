# TankPrint 持续优化清单

**最新稳定版 [TankPrint v0.7.2](https://github.com/meaqualice/TankPrint/releases/tag/v0.7.2) · 构建号 15 · 2026-12-22**　[中英文发布说明](docs/releases/v0.7.2.md) · [iPadOS 规划与实机记录](docs/ipados-v1-plan.md) · [双面打印设计规范](docs/duplex-v0.7.0.md)

双面打印专项 P0～P7 已全部交付。[v0.7.0](https://github.com/meaqualice/TankPrint/releases/tag/v0.7.0) 完成当时发布范围内的 17 项验收，支持整趟重试。v0.7.1 正式交付 [P5 与 T12](#p5-断点续打与损坏纸重建)，支持两趟断点续打、损坏纸双面重建和重启恢复。既有维护清单另有 4 项 P2 和 2 项外部验收，以下按版本安排后续工作。

**升级提示**　v0.7.1 可读取 v0.7.0 的 v2 任务。保存断点后请用支持断点的版本完成。v1 记录无法续打或转换，从 v0.6.x 或更早版本升级前请先用旧版完成待处理的手动双面任务。

## 迭代路线（2026-12-23）

优先保证 Mac 与 iPad 输出一致、故障可恢复。建议投入比例为打印正确性与恢复 40%、自动化与跨平台一致性 25%、性能与并发 15%、体验 10%、分发与维护 10%。沿用共享规划器和独立纸路模型。开发和回归禁止提交实体打印任务。

### v0.7.3 打印可靠性

- [x] 01 直连与系统 AirPrint 面板使用同一冻结执行计划。两趟任务仅走带恢复的直连流程。
- [x] 02 按文件补白、保留微标记，手动双面单趟及多份准确展开，避免二次复制。
- [x] 03 按任务冻结 AirPrint 面朝上倒序补偿，换偏好、重启、续打和补打均保持一致。
- [x] 04 处理启动失败、回调超时、丢回执与迟到回调。结果不明时由用户核实，禁止自动重发。
- [x] 05 适配七个内置预设与 macOS JSON，保留原预设，统一预检和提交检查。
- [x] 06 按实际提交范围显示续打与补打张数、补白数，区分整套数量。
- [x] 07 按拖入顺序导入混合文件，部分失败保留成功项相对顺序。
- [x] 08 增加模拟 AirPrint 驱动及故障注入，覆盖上述错误路径和重启。
- [x] 09 在 GitHub Actions 加入 iPadOS 编译检查。

**本地验证（2026-12-23）**　九项实现已完成，尚未发布。未向实体打印机提交作业。模拟驱动只接收合成 PDF，测试结果不代表设备实际出纸。

| 检查 | 结果 |
| --- | --- |
| 基础回归 | 使用项目内临时目录，`./build.sh test` 在虚拟队列前得到 94 条 PASS。单独执行同一脚本的后续步骤得到 9 条 PASS，合计 103 条。整套命令仍因虚拟队列受阻而非零退出。 |
| [AirPrint 回归](Tests/AirPrintCheck.swift) | 已计入上述结果。7 组通过，包含最终 PDF 像素与补白微标记、预设兼容、丢回执及重启、10 → 6 → 1 张续打和补打、旧记录、回调时序与混合拖放。 |
| [性能](Tests/benchmark.sh) | 8 组准备和 3 组响应场景通过。32 页、600 dpi、手动双面 99 份准备耗时 3.89 秒，写出 3,168 面。 |
| 编译 | macOS arm64 与 x86_64 通用构建及本地签名校验通过。[iPadOS](Tests/ipad-build.sh) 模拟器与未签名设备 Release 编译通过，未运行设备。当前环境下仅本地为 Swift 宏插件添加 `-Xfrontend -disable-sandbox`，仓库和 CI 保持默认编译参数。 |

**待补验**　当前环境拒绝绑定回环端口，虚拟 IPP 收发未执行。窗口测试应用已编译，LaunchServices 启动失败，直接运行在 AppKit 注册时中止。可选集成检查中，Word 自动化无法定位应用，LibreOffice 在 AppKit 注册时中止，GitHub 在线检查无网络权限。只读队列查询未发现可用队列，无法做 IPP 参数验证。后续在允许本机回环、具备桌面会话的环境复跑无纸测试，并核对远程 CI 结果。

### v0.7.4 性能、并发与隐私

- [ ] 收紧 UIKit、PDFKit 和后台任务并发边界，将 iPad 预检移到后台（P2-2）。
- [ ] 补齐多份、倒序 PDF 磁盘预算与取消清理，压测低内存 iPad 的大文件与高分辨率图片。
- [ ] 统一双平台脱敏诊断导出与分享提示（P2-4）。
- [ ] 加强 macOS 单面、自动双面作业身份校验。
- [ ] 完善 DOCX 转换取消、弹窗超时和版面回归（P2-3）。
- [ ] 建立独立发布预检，覆盖打包与更新检查失败路径（P2-5）。

### v0.8.0 iPadOS 测试分发（M4）

- [ ] 核对 AppIcon、隐私声明、出口合规配置和归档产物。
- [ ] 打磨横竖屏、分屏、大文件预览、首次选机、离线重连与故障提示。
- [ ] 建立分机型实测矩阵，实体试印须另获授权。
- [ ] 具备发布条件后进行小范围 TestFlight 测试，推进 macOS Developer ID 签名、公证与全新系统安装验收。

### v0.9.0 高级打印能力探索

按优先级评估 iPadOS 分享扩展、常用打印机与快速切换、历史与用纸统计、IPP/IPPS 直连后端、iPhone 适配。暂缓 Windows、Linux 移植及新增打印模式，保留现有双面算法。

## 既有维护清单

以下统计仅含既有优先级。专项的 P0～P7 表示开发阶段，独立于下表的维护优先级。同名阶段不重开历史问题。

| 优先级 | 待办 | 下一步 |
| --- | ---: | --- |
| [P0](#v062-已完成) | 0 | 每次提交运行五组回归 |
| [P1](#v064-已完成) | 0 | 保留无纸回归和窗口集成检查 |
| [P2](#p2-架构兼容性与维护) | 4 | 并发与取消、DOCX 版面、诊断隐私和发布预检 |
| [外部验收](#需要外部条件的验收) | 2 | 取得试印授权或 Apple 发布凭据后分别执行 |

## v0.7.0 双面打印专项

**进度　8/8 个阶段已交付，T01～T18 已分两版完成软件验收。** 每阶段完成实现、补齐回归并取得验收证据后再勾选。记录提交、执行命令、结果、失败样例或种子和未验证范围。每阶段保留原有回归，变更旧断言时说明对应的新行为和替代测试。禁止连接实体打印机提交作业。

| 阶段 | 依赖 | 核心交付 | [发布验收编号](docs/duplex-v0.7.0.md#发布验收) |
| --- | --- | --- | --- |
| [P0](#p0-独立物理模拟器与验收基线) | v0.6.5 | 独立纸路模型、固定样例、错误对照 | 为 T01～T05、T11、T12 建立判据 |
| [P1](#p1-纸面配对与双趟规划) | P0 | 逻辑纸张和执行映射 | T01、T02、T03、T05 |
| [P2](#p2-多份展开补白与资源控制) | P1 | 两趟 PDF、提交参数与资源基线 | T06、T08、T16 |
| [P3](#p3-设置确认与翻纸引导) | P1、P2 | 配置、打印确认与翻纸页面 | T07、T11 |
| [P4](#p4-任务状态机与-v2-恢复) | P2、P3 | 冻结计划、两趟持久化、互斥与恢复 | T13、T14 |
| [P5](#p5-断点续打与损坏纸重建) | P4 | 恢复向导和完整双面补打 | T12 已随 v0.7.1 发布 |
| [P6](#p6-自动双面与特殊排版) | P1～P4 | 模式兼容、方向、预览与导出 | T04、T09、T10、T15 |
| [P7](#p7-可视化全量回归与发布) | P0～P4、P6 | 轨迹回放、验收报告与发布产物 | T17、T18，汇总 v0.7.0 发布范围内的 17 项 |

### P0 独立物理模拟器与验收基线

依据[模拟与验证](docs/duplex-v0.7.0.md#模拟与验证)。先建立判定成品是否正确的独立测试，再调整生产算法。

- [x] 在 `Tests/PhysicalPrinterSimulator.swift` 建立虚拟纸张、进纸盒和出纸托盘，逐步记录取纸、印面、角度、堆叠、整叠翻面及再次进纸。模拟器只消费输出，不借用生产排序或旋转逻辑计算答案。
- [x] 实现 A～F 六种设备行为。建立独立预期纸叠和非对称角标、箭头、页码编码合成 PDF。预留可视化轨迹及故障注入接口，记录首个错位纸张、期望和实际内容。
- [x] 固化 8 页顶取、底取、7 页补白、5 页三份、跨文件、非连续选页和特殊排版样例。保留“只反转第二趟导致倒序”、回放错面、方向颠倒、跳白、重复纸等反例。
- [x] **验收**　独立模拟能逐张识别正确成品并拒绝人为错误。8 页底取反例即使配对正确也必须因成品为 7、5、3、1 而失败。错误样例可复现，实际实体提交数为零。

**无纸验收记录**　[实现 8e013c4](https://github.com/meaqualice/TankPrint/commit/8e013c42fc3c5aa05a78f9af6ed38443d25eca04) · macOS 27.3 arm64 · Swift 6.4.4 · [基线复查方法](docs/duplex-v0.7.0.md#p0-基线的运行与复查)

- `./build.sh test` 输出 71 条 PASS，含本机回环 IPP。独立运行 `./build/physical-printer`，50 个固定场景中 18 个正确纸叠通过、32 个错误对照被拒绝。所有 JSON 轨迹从磁盘重放一致。合成 PDF 的文档号、页码、方向、镜像及换页检查均通过。
- `bottomWrongPass.json` 的正面为 7、5、3、1，反面为 8、6、4、2。首处差异在成品第 1 张，纸张 ID 4，期望 1/2，实际 7/8。`pdfSwapped.json` 从像素读回换页后定位到第 2 张、纸张 ID 3。轨迹位于 `build/duplex-p0/traces/`，按固定文件名复现。
- `./Tests/window-smoke.sh`、`./Tests/benchmark.sh`（8 组打印准备与 3 组响应性检查）、`./build.sh` 及临时签名校验通过。[可选无纸检查](README.md#开发与测试)中的 Word、LibreOffice、只读队列、Validate-Job 和 GitHub 版本查询均完成。两种转换器各输出 2 页，批注正文可见性仍有差异。本次日志在本机 `build/duplex-p0/*.log`。
- 实体打印提交 **0**。本阶段只验收纸路模型、固定面流及测试判据。当时未调整生产双面逻辑。生产计划矩阵见下方 P1 记录。真实走纸、黑墨和物理分辨率保持未验证。

### P1 纸面配对与双趟规划

依据[规划与排序](docs/duplex-v0.7.0.md#规划与排序)。衔接 [Core.swift](Sources/Core.swift)、[DocumentSession.swift](Sources/DocumentSession.swift) 与 [PrintingTools.swift](Sources/PrintingTools.swift)。

- [x] 拆分 Page、Face、Sheet 和趟次概念，建立 `SheetPlan` 与 `DuplexPlanner`。先选页、拼版、按文件配对补白，再按整套展开纸张引用。建立任务、份、文件、纸张到每趟执行位置的双向映射。
- [x] 默认先倒序反面，后倒序正面。反向取纸只调整第一趟，额外 180° 只作用于第二趟。全体反面均为程序补白时仅需一趟，混合任务保留每张纸位。
- [x] 迁移旧 `fronts/backs`、`reverse`、`rotateBack` 及页数统计的调用点。预检和实际打印共用一份版本化计划，保留选页起点、缓存失效与文件换序回归。
- [x] **验收 T01、T02、T03、T05**　每组固定样例核对源页出现次数、格子、正反配对、最终顺序及总张数。顶取和底取各完成 1～100 页 × 1～99 份的 9,900 组逻辑验证，保留错误对照与随机种子。

**无纸验收记录**　[实现 0205fc0](https://github.com/meaqualice/TankPrint/commit/0205fc0133eee71cb067949257ae3dab03c4c43a) · macOS 27.3 arm64 · Swift 6.4.4 · [规划器](Sources/DuplexPlanner.swift) · [生产测试](Tests/DuplexPlannerCheck.swift) · [复查方法](docs/duplex-v0.7.0.md#p1-生产计划的无纸核对)

| 独立纸路 | 页数 × 份数 | 通过组合 | 逐张核对 |
| --- | --- | ---: | ---: |
| A 顶取，默认顺序 | 1～100 × 1～99 | 9,900 / 9,900 | 12,622,500 张 |
| B 底取，仅反转第一趟 | 1～100 × 1～99 | 9,900 / 9,900 | 12,622,500 张 |

- `./build.sh test` 输出 77 条 PASS。可单独运行 `./build/planner-check`。固定用例核对两趟面流、格子、份号、文件边界、补白、纸张 ID 双向查找及成品。A～D 各跑四组开关，保留 E 跳白与 F 忽略逐份对照。跨文件另跑 268 组，含 6 组指定输入与 128 组随机输入的两种纸路，种子 `0x070001`。P0 的 18 个正确样例及 32 个反例仍单独通过。
- 8 页两份从实际 PDF 像素读回再走 A、B。原先正面先印和反转背面的断言已迁移为先反后正、只反转第一趟。阅读预览及导出不带走纸旋转，第二趟另做非对称边距像素回归。保留普通短边模式的基础方向变换，横向与折页实物方向待验。
- 手动计划已包含全部份数，为避免重复展开，同步迁移渲染和提交。回环 IPP 验证 4 页两份手动任务每趟 4 面、`copies=1`，自动双面仍为单次 4 面、`copies=2`。旧校准独立保留，旧顺序的恢复记录拒绝续打。当前只保留第二趟恢复文件，双文件持久化和完整映射仍归 P4。
- `./Tests/window-smoke.sh`、`./Tests/benchmark.sh`（8 组打印准备、3 组响应性检查）、`./build.sh` 与签名校验通过。600 DPI 手动 32 页 × 99 份对应 1,584 张，两趟各 1,584 面，耗时 3.78 秒，峰值 RSS 约 96.6 MiB。此为 P1 样本，完整指标见下方 P2 记录。
- [可选无纸检查](README.md#开发与测试)均完成。Word 与 LibreOffice 各输出 2 页，批注正文差异仍在。只读队列、无文档 Validate-Job 和 GitHub 版本查询完成。本地日志在 `build/duplex-p1/*.log`。实体打印提交 **0**，实机走纸、黑墨和物理分辨率未验证。

### P2 多份展开、补白与资源控制

依据[补白规则](docs/duplex-v0.7.0.md#补白与跳白)和[性能要求](docs/duplex-v0.7.0.md#性能与资源)。修改 [Core.swift](Sources/Core.swift)、[Jobs.swift](Sources/Jobs.swift) 与 [Capabilities.swift](Sources/Capabilities.swift) 的渲染及参数边界。

- [x] **随 P1 完成**　手动模式由应用展开 1～99 份。分离逻辑份数与实际提交份数，两趟均只发 `copies=1` 的单面作业。保留单面和硬件双面的设备份数限制，检查所有预检、诊断和提交路径。
- [x] P1 已按趟缓存一套 PDF 并流式展开。已验证资源复用与补白策略。区分完整补白、局部空格、源白页。默认真空白，可选微标记，按设备声明尝试仅对当前任务关闭跳白。检查标记在灰度、二值化及非对称边距下的可见性。
- [x] 估算缓存、双趟、恢复和续打文件空间。保留分带、逐面空间检查、取消与清理。扩展 [性能基准](Tests/Benchmark.swift)，在 [performance.md](docs/performance.md) 记录 1 与 99 份的运行环境、峰值内存、耗时、磁盘、主线程间隔和取消延迟，实测后确定门槛。
- [x] **验收 T06、T08、T16**　32 页单文件、每面 1 页、99 份应为 1,584 张，两趟各 1,584 面，高成本源面渲染目标不超过 32 次。即使设备最多 1 份或忽略逐份参数，成品仍逐套有序。空间不足、取消不发送作业，清理无效产物且不误删有效恢复文件。

**无纸验收记录**　[实现 a6a78fb](https://github.com/meaqualice/TankPrint/commit/a6a78fb31a4fb169c4b33c197b2a273e5d25a74d) · Apple M5 24 GiB · macOS 27.3 arm64 · Swift 6.4.4 · [像素及故障测试](Tests/PrintResourcesCheck.swift) · [性能记录与门槛](docs/performance.md#v070-p2-打印准备与资源上限)

- **T06**　32 页 × 99 份，设备上限 1 份的模拟队列只收到两次单面提交，各 1,584 面、`copies=1`，中间只确认一次。忽略逐份请求的 F 模型也得到 99 套有序成品。顶取、底取各 9,900 组及 268 组跨文件检查通过。
- **T08**　补白默认完全空白，可按队列选择 2 pt 黑色方点，设置变更撤销旧确认。用实际 PDF 检查两档像素采样、灰度、二值化、缩放、非对称边距、局部空格、自然白页、小册子和导出。修正灰度分带最后一个像素可能出现的灰边。回环 IPP 核对 `skip-blank-pages=false`，未知能力不发送该选项，声明消失则拒发。数量异常的交互入口留给 P3。
- **T16**　`./Tests/benchmark.sh` 的 8 组打印准备、3 组响应性检查和性能门槛通过。600 DPI 手动双面 1 → 99 份的源面渲染次数均为 32，最终写出 32 → 3,168 面。99 份准备 3.644 秒，RSS 94.67 MiB，临时文件峰值 22.78 MiB，主线程最长采样间隔 6.44 ms，取消清理 0.65 ms。另验证预算溢出、启动与写盘低空间、取消清理、恢复副本与第二趟提交前拒发，空间恢复后原任务仍可继续。
- `./build.sh test` 输出 83 条 PASS。原生窗口 `./Tests/window-smoke.sh`、`./build.sh` 和签名校验通过。[可选无纸检查](README.md#开发与测试)均完成，Word 与 LibreOffice 各输出 2 页，已知批注正文差异仍在。日志留在本机 `build/duplex-p2/*.log`。实体打印提交 **0**。实际设备是否跳白、过滤标记或遵守可选作业属性仍待授权试印。

### P3 设置、确认与翻纸引导

依据[界面与操作](docs/duplex-v0.7.0.md#界面与操作)。更新 [App.swift](Sources/App.swift)、[ToolViews.swift](Sources/ToolViews.swift)、[DuplexViews.swift](Sources/DuplexViews.swift)、[WorkspaceContext.swift](Sources/WorkspaceContext.swift) 及中英文文案。

- [x] 合并普通手动入口，保留单面、自动长边与短边。删除六项向导，保留旧配置备份与四页测试 PDF 导出。按队列保存「反转第一趟打印顺序」「将第二趟旋转 180°」及独立的补白偏好，支持恢复默认值。
- [x] 增加冻结前的参数确认、逐趟执行预览和阶段进度。使用纵向、横向、折页指引，明确进纸边、空白面朝向、容量限制、整叠翻转和预计张数。系统计数与实物状态分开显示。
- [x] 提供纸张数量不符入口，支持重新查询、返回及放弃。数量不足不得自动归因为跳白，也不得自动继续。允许最小化、关闭窗口、从任务中心继续。
- [x] **验收 T07、T11**　两个窗口同步队列偏好，切换队列互不串用。四种纠错组合分别符合目标纸路。正常多份任务只需一次翻纸确认，全空反面不提示翻纸。8 页加 9 页共 3 份显示 27 张、3 个补白面。无纸窗口测试覆盖取消、旧确认失效及数量异常。

**P3 无纸验收记录**　[实现及回归 1857b0d](https://github.com/meaqualice/TankPrint/commit/1857b0d1b262fb8f4fa1f89c0602cb792a8d15cb)

- **T07**　[模拟提交与恢复](Tests/DuplexSafety.swift)逐面核对 8 页和 9 页各 3 份的份号、文件、格位及补白位置。共 27 张、3 个补白面，每趟 27 张。重复点击仍只提交两趟，全空反面只提交一趟。纸数不符时暂停，刷新和重启保持暂停。实收 24 张只提示排查跳白，同时列出缺纸、卡纸和未完成。返回指引或放弃均不发送作业。系统未提供纸张计数时显示未报告。
- **T11**　[窗口共享配置](Tests/SessionBoundaries.swift)覆盖按队列保存、同步、重置和旧配置备份。移除旧向导的真实试印入口，以四页 PDF 导出回读、普通任务互斥与旧短边预设复核替代试印断言。第二趟旋转只由独立开关控制。[纸路矩阵](Tests/DuplexPlannerCheck.swift)验证 A～D 四种纠错组合，纵向顶部、横向及小册子左短边进纸，默认额外旋转 0°。非对称边距下同步核对实际渲染与阅读预览。
- `./build.sh test` 输出 86 条 PASS，含顶取、底取各 9,900 组，跨文件 268 组（种子 `0x070001`）和回环 IPP。原生 `./Tests/window-smoke.sh` 覆盖取消、共享设置使旧确认失效、关闭文档窗口后从任务中心进入指引及纸数异常。`./Tests/benchmark.sh` 的 8 组准备及 3 组响应性检查通过。`./build.sh` 和严格签名校验通过。
- [可选无纸检查](README.md#开发与测试)完成。Word、LibreOffice 各导出 2 页，批注正文差异仍在。日志保存在本机 `build/duplex-p3/*.log`。实体打印提交 **0**。实际进纸边、跳白、墨水和物理分辨率未验证。P4 继续实现两趟文件与映射持久化，P6 验证特殊排版及折页方向。

### P4 任务状态机与 v2 恢复

依据[状态与恢复](docs/duplex-v0.7.0.md#状态与恢复)。演进 [PrintJobManager.swift](Sources/PrintJobManager.swift)、[Jobs.swift](Sources/Jobs.swift)、[DuplexRecovery.swift](Sources/DuplexRecovery.swift) 与 [QueueService.swift](Sources/QueueService.swift)。

- [x] 以任务 UUID 和趟次驱动准备、提交、跟踪、等待翻纸、完成、异常及放弃。冻结文件版本、两趟映射、设备身份和参数。保留同队列双窗口互斥、发送前取消、防迟到冲突与试印保护。
- [x] 引入 v2 清单和两趟文件，按任务隔离，原子落盘并核验摘要、尺寸、页数及映射。每次发送前记录意图，发送后持久保存作业号及尝试范围。双趟任务未完整落盘不得开始提交。
- [x] 重启按原设备和作业号复查，在任务中心恢复两个窗口各自的进度。v1 只提示核对和主动清理，禁止续打、自动迁移或重发。完成且无未决恢复、或明确放弃后清理。放弃不取消系统作业。
- [x] **验收 T13、T14**　在准备、两趟提交前后、等候翻纸和恢复写入时模拟退出。覆盖队列替换、无应答、双击、迟到取消、损坏记录、原稿删除和磁盘不足。状态未知不自动重发，不能误用另一个窗口或新设置的参数，旧文件不被静默删除。

**P4 无纸验收记录**　[实现及回归 1a40d7e](https://github.com/meaqualice/TankPrint/commit/1a40d7ee8da514be52f6c2d449e53014b89eed39)

- **T13**　每次提交先写入任务、趟次、尝试 UUID 和执行范围，收到应答后记录作业号。通过[回环 IPP](Tests/virtual-queue.py)检查两趟独立作业名、Get-Jobs、PDF 内容与参数。恢复时按原队列、设备摘要和尝试标识匹配作业，覆盖无应答找回、重复点击、作业号复用、队列替换、迟到取消及冲突跨重启保留。状态未知不自动推进或重发。P3 已移除校准试印入口，保留普通提交与重试互斥。
- **T14**　[恢复测试](Tests/DuplexRecoveryCheck.swift)从两趟文件就绪、发送意图已写、作业号已写、等待翻纸和应答写入中断等落盘状态重新创建会话。校验两份 PDF、清单及按原稿版本和选页重建的逐张映射，覆盖原稿删除、窗口错配、过期写入、清单篡改、两趟文件互换、低空间与旧版主动清理。取消或中止第一趟后保留双文件与占用，替代旧版立即释放的断言。完成或明确放弃后清理，放弃不取消系统作业。P4 交付整趟重试，按 K 张续打和独立补打见 P5。
- `./build.sh test` 输出 91 条 PASS，顶取、底取各 9,900 组，跨文件 268 组（种子 `0x070001`）。`./Tests/window-smoke.sh`、`./build.sh`、严格签名校验及 `./Tests/benchmark.sh` 的 8 组准备、3 组响应性检查均通过。[性能记录](docs/performance.md#p4-双趟恢复复测)含两份恢复副本的开销。
- [可选无纸检查](README.md#开发与测试)已完成。Word 和 LibreOffice 各输出 2 页，批注正文差异仍在。本机日志为 `build/duplex-p4/*.log`。实体打印提交 **0**。故障注入未实际断电，真实走纸、驱动转发、黑墨及物理分辨率仍待实机验证。

### P5 断点续打与损坏纸重建

**已随 [v0.7.1](#v071-正式发布与校验) 正式发布，2026-12-21。** [实现及回归 ed56493](https://github.com/meaqualice/TankPrint/commit/ed56493ad653ce2ca451a065a05392f4ee24a682) 遵循[续打与补打规则](docs/duplex-v0.7.0.md#断点续打与损坏纸重建)。恢复操作均复用原任务的冻结映射和提交保护。

- [x] 在任一趟明确终止后允许用户确认连续正确的前 K 张，展示下一纸张及剩余范围。K 为 0、末尾、越界和多次中断分别处理。未知状态、半张和不连续缺口不得直接推算进度。
- [x] 按执行位置生成剩余 PDF，持久化每次确认、尝试和重新合叠指引。第一趟补齐后再翻叠，第二趟续打后指导用户按顺序合并成品。
- [x] 实现 Q60 方案 B。按纸张 ID 串联两趟内容，展示损坏纸的份号、文档、两面和插入位置。另用新纸完整补打，跳过原任务中已重建的纸张，记录补打未决、完成及冲突状态。
- [x] **验收 T12**　小任务逐一模拟两趟每个中断位置，大任务覆盖首尾、份边界、文档边界及重启。10 张第二趟完成 4 张后从第 11 页续打剩余 6 张。损坏纸、补白纸与补打再中断均可追溯，恢复成品逐张等同正常基线，无损坏纸混入、重印或漏印。

**T12 无纸验收记录**

- [断点与补打日志](Sources/DuplexContinuation.swift)按原趟执行位置保存累计确认、缺口后逐张核实的好纸、隔离 ID 和每次发送范围。重启时重放日志，复核两份 PDF、原队列和作业号。补打失败从新纸开始。核对成品或明确放弃才释放占用。文档用原文件序号标识，不在清单里写入文件名。
- [逐张回归](Tests/DuplexContinuationCheck.swift)可用 `./build/sample --continuation -interfaceLanguage zh-Hans` 复查。固定输入 3+4 页，在 A～D 四种纸路对两趟遍历 K=0…4 及 4 个损坏位置，共 72 组。解码实际提交的 PDF，再用独立纸路模型逐张核对正反面、方向、份号、文件、补白及成品位置。10 张第二趟 K=4 的剩余 PDF 依次为 11、9、7、5、3、1。
- 5+7 页 × 5 份覆盖首尾、文档与份边界、多张隔离、保留缺口后的好纸、续打与补打再中断。15+15 页 × 99 份共 1,584 张，覆盖同一任务两趟分别损坏及重启。另测全部纸张重建、拒收、丢应答、失效确认、低空间、日志异常、重复点击、状态缺失与迟到冲突。校验通过，未发现错配、漏印或重复混入成品。
- [回环 IPP](Tests/VirtualQueue.swift)保留 6 份历史载荷，另加中止的第一趟、单张补白和正面、第一趟余下 4 面及第二趟 5 面。[接收器](Tests/virtual-queue.py)校验 11 份 PDF 的摘要、页数、请求参数与尝试名称。仅绑定 127.0.0.1，无转发。
- `./build.sh test` 输出 97 条 PASS，简中和英文各 437 条文案。`./Tests/window-smoke.sh` 首轮发现放弃补打时清理失败与缩略图提前释放，修复后通过，覆盖任务中心、队列互斥与清理。`./build.sh` 与严格签名验证通过。`./Tests/benchmark.sh` 的 8 组准备和 3 组响应性测试通过，600 dpi 手动 99 份准备耗时 3.738 秒，渲染 32 面，写出 3,168 面。
- [六项可选检查](README.md#开发与测试)均已执行。Word、LibreOffice、Word 占用检测、只读队列查询和 GitHub 更新检查通过。三个 CUPS Validate-Job 均成功，设备直连 IPP 结果未知。实体打印提交 0。实际走纸、跳白、耗墨及物理分辨率未验收。

### P6 自动双面与特殊排版

依据[排版与设备](docs/duplex-v0.7.0.md#排版与设备)。覆盖 [WorkspaceCheck.swift](Tests/WorkspaceCheck.swift)、[DuplexSafety.swift](Tests/DuplexSafety.swift) 和 [Workflow.swift](Tests/Workflow.swift)。

- [x] 硬件双面按文件配对补白，单次提交长边或短边参数及设备份数。能力变化要求重新选择或重新确认，不静默降级。验证无手动排序、旋转、翻纸提示和手动恢复。
- [x] 覆盖九种每面页数、同页重复、横纵向、混合页面、非连续选页及小册子。确定并记录横向和折页的短边图示与基础旋转配对，分别叠加用户补偿，保持折线和禁印区。
- [x] 普通预览、导出保持阅读或固有拼版顺序，执行预览逐趟匹配实际 PDF。按新行为迁移旧预览旋转断言，保留裁切、格子、边距和旋转的逐像素检查。
- [x] **验收 T04、T09、T10、T15**　5 页与 8 页小册子可折后顺读。小册子选 1 页与 2 页、横向六合一选 6 页与 7 页验证单遍和双遍边界。实际 PDF 无镜像、越界和错误标记。虚拟 IPP 确认自动与手动的提交次数、双面参数及份数相互独立。

### P7 可视化、全量回归与发布

以下清单保留 v0.7.0 的发布范围。v0.7.1 的发布与复验见[正式发布与校验](#v071-正式发布与校验)。

依据[测试矩阵与工具](docs/duplex-v0.7.0.md#测试矩阵与工具)和[发布验收表](docs/duplex-v0.7.0.md#发布验收)。

- [x] 在 `Tools/DuplexSimulator/` 实现离线 HTML 轨迹播放器。展示纸叠、两面、方向、每趟进度、错误位置及最终结果，支持选择样例、步进、回放翻面、跳白、卡纸和恢复。读取 Swift 轨迹，不重复实现生产算法，不随应用打包。
- [x] 扩展 [虚拟队列](Tests/VirtualQueue.swift) 和 [回环接收器](Tests/virtual-queue.py)，核验实际 PDF 内容、摘要、提交属性和纠错行为。收集随机种子、失败轨迹及旧用例迁移对照。将关键矩阵接入 [CI](.github/workflows/ci.yml) 与[发布工作流](.github/workflows/release.yml)。
- [x] 运行 `./build.sh test`、`./Tests/window-smoke.sh`、`./Tests/benchmark.sh` 及 [README 中的可用无纸检查](README.md#开发与测试)。核对本地化、Word 与 LibreOffice、模拟设备和历史回归。记录未具备条件的外部项目，不将跳过记为通过。
- [x] **验收 T17**　逐项收齐 T01～T17 中除 T12 外的证据。原有 P0、P1、P2-1 回归均保留或有等价覆盖，错误样例能检出故障，性能阈值有实测依据，模拟器轨迹可复现。
- [x] **验收 T18**　更新版本、双语说明、变更日志与 v1 升级警告。核对唯一版本和同一提交，主分支 CI 通过后再触发发布构建。用 `./Tools/package.sh v0.7.0` 本地复核，下载 GitHub 草稿附件运行 `./Tools/verify-release.sh <下载目录>`。确认两包内容、SHA-256、签名、双架构、资源无误后再公开发布，复查公开附件与更新接口。不得重复发版。

### P6 与 P7 无纸验收记录

2026-12-20，基于 P4 完成后的 [554d22e](https://github.com/meaqualice/TankPrint/commit/554d22e6c22767ea93fa9793af49c087dc7a901d)。本机日志位于 <code>build/duplex-p67/</code>，不上传本地设备信息。以下结果只覆盖合成文档、模拟纸路、软件流程和无纸设备检查。

| 编号 | 可复现证据及结果 |
| --- | --- |
| T01～T03、T05 | [规划矩阵](Tests/DuplexPlannerCheck.swift)通过顶取、底取各 9,900 组，每组矩阵累计 12,622,500 张虚拟纸。跨文件 268 组，种子 <code>0x070001</code>。对照漏页、错序、重复和跨文件错配。 |
| T04、T09、T15 | [拼版](Tests/WorkspaceCheck.swift)覆盖九种每面页数 × 两种方向 × 两种行列顺序、混合原稿、重复与非连续选页。[PDF 核验](Tests/DuplexLayoutCheck.swift)读取四角编码、页码和字头，比较普通预览与导出、执行预览与两趟 PDF。5/8 页小册子折后顺读，1/2 页小册子与 6/7 页横向六合一跨越手动单遍边界。横向和折页左侧短边先进，基础 0°，另测手动第二趟 180°，右侧进纸反例检出倒置。 |
| T06～T08、T11、T16 | [资源测试](Tests/PrintResourcesCheck.swift)、[方向与安全](Tests/DuplexSafety.swift)和窗口回归验证 99 份、一次翻纸、无须翻纸、补白、纠错、张数异常及取消。<code>./Tests/benchmark.sh</code> 8 组准备及 3 组响应性检查均通过。600 dpi 手动 99 份渲染 32 面，写出 3,168 面，耗时 3.676 秒，临时峰值 30.4 MiB。万页 PDF 首预览 13.5 毫秒。阈值见[性能基线](docs/performance.md)。 |
| T10 | [回环 IPP](Tests/VirtualQueue.swift)两文件 3+2 页、2 份。自动长短边各 1 个作业，设备份数 2。手动默认与双纠错各 2 个作业，设备份数 1。[接收器](Tests/virtual-queue.py)验证 6 份载荷的 SHA-256、请求参数、独立尝试名及作业查询。每份 PDF 均解码核对文件、页码、补白及方向。 |
| T12 | v0.7.0 未纳入，v0.7.1 已通过 [P5 无纸验收](#p5-断点续打与损坏纸重建)。播放器仍只模拟停机后原位继续进纸。 |
| T13、T14 | [恢复](Tests/DuplexRecoveryCheck.swift)、[工作流](Tests/Workflow.swift)和[窗口隔离](Tests/SessionBoundaries.swift)覆盖未知状态、重复提交、损坏、v1 拒发、重启与清理。 |
| T17 | <code>./build.sh test</code> 输出 94 条 PASS，含简中和英文各 404 条字符串。<code>./Tests/window-smoke.sh</code>、<code>./build.sh</code> 和严格签名检查通过。[离线播放器](Tools/DuplexSimulator/)经 Chrome 离线加载与脚本逐帧验证，53 条确定性轨迹、1,460 帧，20 组通过，33 个错误对照均检出。CI 的 <code>duplex-traces</code> 保存 Swift 轨迹和 HTML，包括跳白、卡纸及错误进纸边的首个差异。 |

**旧用例迁移**　[Workflow](Tests/Workflow.swift)中自动边失效后静默改为单面的期望改为保留选择、拒绝旧确认、显式切换并重新限制份数。[ToolsCheck](Tests/ToolsCheck.swift)改为自动作业不携带手动纠错。[PrinterCheck](Tests/PrinterCheck.swift)保留底层未知能力的保守参数断言。回环原有短边及手动两趟断言扩展至长短边和两种手动配置。既有 P0、P1、P2-1、裁切及旋转回归均继续执行。

**T18 本地检查**　<code>./Tools/package.sh v0.7.0</code> 已通过。版本 0.7.0，构建号 13。ZIP 和 DMG 的 SHA-256、隔离复制、签名、arm64 与 x86_64、双语资源、应用内容一致性及播放器排除检查均通过。

**T18 GitHub 发布核验**　[发布提交 5b62bd0](https://github.com/meaqualice/TankPrint/commit/5b62bd05ca18e4f900a6ba05ac7119be0be7d7ab) 的 [main CI](https://github.com/meaqualice/TankPrint/actions/runs/50632816512) 和 [v0.7.0 标签构建](https://github.com/meaqualice/TankPrint/actions/runs/50633321292) 均通过。下载草稿后运行 `./Tools/verify-release.sh` 通过，随后公开为最新正式版。公开附件再次下载并验证，三份文件与草稿逐字节一致。[SHA-256 清单](https://github.com/meaqualice/TankPrint/releases/download/v0.7.0/SHA256SUMS.txt)与 GitHub 附件摘要相符。`./build/update-check --live` 已返回 0.7.0。此项记录在发布后补录，未改动标签。

**外部检查**　[README 中的六项无纸检查](README.md#开发与测试)全部执行。Word 与 LibreOffice 各生成两页，批注正文 NOTE77 仅 Word 导出保留。只读队列和 CUPS、IPP 的单色、1200 dpi 及组合 Validate-Job 检查成功。发布前更新接口返回 v0.6.5。实体打印提交 0，实机跳白、翻纸、驱动转发、黑墨与物理分辨率、Intel 真机、全新安装及 Developer ID 签名公证未验收。

### v0.7.1 正式发布与校验

2026-12-21，[v0.7.1 正式版](https://github.com/meaqualice/TankPrint/releases/tag/v0.7.1) 已公开并设为最新稳定版。版本号 0.7.1，构建号 14。标签指向[发布提交 2232c57](https://github.com/meaqualice/TankPrint/commit/2232c57026336357e50956aa8f2b6bc750f3c38a)。GitHub 发布正文与[中英文说明](docs/releases/v0.7.1.md)一致。

| 检查项 | 验收结果 |
| --- | --- |
| 本地无纸回归 | `./build.sh test` 输出 97 条 PASS，简中和英文各校验 437 条文案。`./Tests/window-smoke.sh` 通过。两趟断点、1,584 张双趟损坏、回环 IPP 及性能基准详见 [P5 验收记录](#p5-断点续打与损坏纸重建)。 |
| GitHub Actions | 同一提交的 [main CI](https://github.com/meaqualice/TankPrint/actions/runs/50726613900) 和 [v0.7.1 标签构建](https://github.com/meaqualice/TankPrint/actions/runs/50727425464) 均通过。两次均完成离线回归、纸路轨迹归档和模拟窗口测试。标签构建另核对版本与发布说明，生成并校验通用安装包后上传草稿。 |
| 本地打包与下载复验 | 从发布提交独立导出源码运行 `./Tools/package.sh v0.7.1`。分别下载草稿和公开附件，运行 `./Tools/verify-release.sh <下载目录>`。三轮均通过 SHA-256、DMG 只读挂载、Applications 链接、隔离复制、arm64 与 x86_64 双架构及签名、版本与双语资源、播放器排除及 ZIP 与 DMG 内应用一致性检查。 |
| 公开附件与更新 | 三个公开附件均与已校验的草稿逐字节一致，摘要与 GitHub 记录相符。两份安装包均通过[校验清单](https://github.com/meaqualice/TankPrint/releases/download/v0.7.1/SHA256SUMS.txt)复核。GitHub 最新稳定版接口和 `./build/update-check --live` 均返回 v0.7.1。 |

| 公开附件 | SHA-256 |
| --- | --- |
| [TankPrint-0.7.1-macOS-universal.dmg](https://github.com/meaqualice/TankPrint/releases/download/v0.7.1/TankPrint-0.7.1-macOS-universal.dmg) | `d1d1b230939d91bb7b229d05a6b72797e36f71d8560929e2071205d23bdcfb69` |
| [TankPrint-0.7.1-macOS-universal.zip](https://github.com/meaqualice/TankPrint/releases/download/v0.7.1/TankPrint-0.7.1-macOS-universal.zip) | `91a7007ec2fde0bce93316c7b462bbf3d174ab153e813d664aa813463323e167` |
| [SHA256SUMS.txt](https://github.com/meaqualice/TankPrint/releases/download/v0.7.1/SHA256SUMS.txt) | `44b45ca3e3134ab16f2b6378c909a538248f089d13039217c65f6f63b444c698` |

**验证边界**　全程无纸，实体打印作业提交 0。三组 CUPS Validate-Job 成功，设备直连 IPP 结果未知。实际走纸、跳白、耗墨、物理分辨率、Intel 真机和全新安装仍待验证。应用使用临时签名，未做 Developer ID 签名和 Apple 公证。

---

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
