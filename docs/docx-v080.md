# P2-3：Word 的本地 PDF 导出与证据边界（2026-12-24）

**实际本机 Word 自动导出已恢复；P2-3 真实双引擎对照通过。** macOS 27.3 / Word 16.108.2（构建 16.108.26042616），无需重装、更新、联网转换、扩大文件夹/宏权限或提交打印任务。2026-12-24，在确保工作已保存、所有 Word 文档已关闭的受控测试中，旧 Word 进程正常退出，新进程启动后确认没有打开文档；同一产品原生 PDF 导出命令立即恢复。此结果说明正常重启可以恢复本次故障，但未定位 Word 内部具体组件，也不保证永不复发。

### 逐步隔离与实际恢复证据

1. 原默认队列处于停用状态（CUPS state=5），另一个队列 idle（state=3）。受控测试临时换成 idle 队列，PrintCore 验证确实选择新队列；现代单行合成稿的 Word PDF 仍报 `-1708`。测试后恢复原默认配置，配置文件前后逐字节相同。这证明换默认队列不足以解决此故障。
2. Word 菜单「文件 → 打印…」和标准快捷键未呈现可供检查的系统 PDF 面板，未点击任何实体打印键。独立 TextEdit 使用原停用默认队列时，系统 `PDPrintPanel` 仍有正常页预览，明确选择 PDF → 保存为 PDF，保存在私有本地目录。PDFKit 验证有效 PDF 1.3、1 页、可见随机批号 `PLAIN82AAF368A8E14120`、612 个深色像素，生成器为 macOS Quartz PDFContext，作者字段为空；系统通用本地 PDF 生成链没有整体失效。
3. 同一 Word 16.108.2、同一原默认打印设置下，正常退出旧进程（没有打开或未保存文档），再启动全新进程。本次无需改变任何 Word 安装、许可、隐私、宏或缓存设置。新合成稿直接由 TankPrint 既有 `save as … file format format PDF` 脚本生成有效单页 PDF、精确可见批号、414 个墨迹像素；随后实际 `--real`、`--libre`、`--compare` 均退出 0。没有真实打印提交。
4. 本批 `82AAF368A8E14120`：Word 16.108.2 与 LibreOffice 26.2.5.2 对同一两份新合成源分别生成两页，36 行双列表格，均在第 25 行分页；已知字体 Georgia 与缺失字体回退 Helvetica 均可见；公式实测墨迹 Word 123、LibreOffice 388 像素。旧修订文字 OLD33 双方可见，批注正文 NOTE77 在 Word 可见、LibreOffice 未在页面文字或注释定位。不同引擎实际差异保留，不宣称像素一致。两份真实 PDF 的源/输出指纹及可见区域均验证；不存在手工或旧结果冒充自动引擎成功。

### 如再次出现同一错误

只在经过核对的 Word 临时副本已经打开且真实 PDF 导出返回 `-1708` 时提示：先保存 Word 中的工作，按 ⌘Q 完全退出 Microsoft Word，再选择「重试 Word」。TankPrint 按需打开 Word，不自动关闭或重启 Word，不修改打印机/权限；每次导入仅在使用者选择后主动重试一次，其他失败不误分类。若仍失败，可以检查微软官方更新、取消或仅为此文件切换已有的 LibreOffice。`-1708` 本身不是文件权限错误；关闭窗口也不等于退出 Word。
## 已分辨的问题

- 在 Word 对旧的合成稿 `layout.docx` 手工另存 PDF，也收到“未能将文稿『layout - 兼容性模式』保存为『layout.pdf』”。这排除了该次手工失败仅由 TankPrint 的 AppleScript 引起，但没有单凭提示推断权限或安装故障。
- 旧的测试 DOCX 没有 settings 部件；Word 成功另存的原生 DOCX 对照文件里明确写着 `compatibilityMode=12`。另存 DOCX 本身不会证明兼容模式已升级。新生成的所有样稿均通过 OPC 关系指向 `word/settings.xml`，使用微软规定的 `compatibilityMode=15`；不更改任何真实文档的兼容设置。[微软格式规范](https://learn.microsoft.com/en-us/openspecs/office_standards/ms-docx/90138c4d-eb18-4edc-aa6c-dfb799cb1d0d)
- 使用上述现代设置，仅有一行英文、没有表格/批注/公式的独立合成对照：Word 成功打开，PDF 保存仍返回 -1708，目标文件不存在，按 UUID 清理成功。**旧兼容模式和复杂排版均不能独自解释该故障。** 当时因此停止后续样稿测试，未把历史 Word PDF 算作成功；正常重启后重新执行本页记录的新批真实对照。
- 其他受控测试：基于安装软件自带的 `Word.sdef` 调用 Word 的 `save as … file format format PDF`；相同文档/目录另存为 DOCX 可成功。现代 AppleScript 与 JXA 均仅在 PDF 专用保存失败。POSIX/HFS、已预留空输出和重分页均未得到 PDF。标准 `save` 曾返回成功但没有输出，或写出带 `.pdf` 扩展名的 **OOXML ZIP**。没有用标准 Save 冒充导出，也没有切到会触发真实打印或在线转换的路径。
- **修复的独立软件缺陷：** Word 原生另存成功可导致打开对象改名，此时用旧引用关闭会报 -1728。现在仅按 Word 自报临时目录、本次 UUID、精确文件路径重新定位并关闭自有输入或输出，不能确认关闭则失败；不使用当前活动文档。Word 引擎只有在 PDF 签名、PDFKit 解析、非锁定、页数和打印许可全都合格后才发布。只在正确打开后、PDF 保存这一步的 -1708 才显示明确的中英文恢复说明。该软件缺陷修复不能单独解释恢复；上述实际重启及双引擎试验才证实本机恢复。

## 自动验收（具备可用的 Word 时）

```sh
CUPS_SERVER=127.0.0.1:1 ./build.sh test    # 纯离线 Word 输出、取消、权限/清理与反例
./build/word-check --real               # 真实 Word，失败即不发布 Word 成功记录
./build/word-check --libre              # 真实 LibreOffice
./build/word-check --compare            # 必须有此批两份真实引擎成功记录和原始 PDF
./Tests/word-app-smoke.sh --real-word build/word-test  # 可选原生 App，无纸、仅合成稿
```

原生应用可选检查仅在明确 `--real-word` 参数、完整正确的合成批号及角色校验通过后才会启动独立 test bundle；通过产品 Studio.load 入口实际 Word 导入单页控制、跨页稿和审阅稿共 5 页，核对 Word 引擎身份、原稿指纹、真实缩略图与标记墨迹，不允许切换引擎或调用任何打印队列。本次测试环境已有所需 Automation 权限，无需新增授权；在其他环境仍需按系统提示由用户授权，不应扩大权限。独立测试窗口自行退出。缺少显式参数及错误批号均在启动前拒绝。

两引擎用同一次生成的两份源 DOCX。每批有单独随机可见批号，且 layout 和 review 有不同前缀；测实际可见墨迹，不只匹配文本。结果同时核对 DOCX 和导出 PDF 指纹、记录类型。用旧 PDF、交换两份 PDF、将 LibreOffice 冒充 Word，或者只保留成功 JSON，都不能通过。

**早期诊断 LibreOffice 26.2.5.2：**现代批号 `A69CF2688FE64410`，两份 PDF 均 2 页；36 行、左右列全部可见，第 25 行进入第二页；Georgia 正常，缺失字体回退 Helvetica；分式可见墨迹 388 像素。修订旧字 OLD33 可见，批注正文 NOTE77 未在页面文字或注释中定位。此参考由真正离线的 LibreOffice 渲染，当时 Word 未通过。最终同批真实 Word/LibreOffice 结果见本页顶部的新批号。

## 手工对照（不启动 Word，更不能标记为“自动通过”）

对一批新标记样稿，可在不打扰正在使用的 Word 时单独生成参考：

```sh
./build/word-check --prepare-marked-reference        # 仅调用本机 LibreOffice 的专用无界面实例
./Tests/word-manual-kit.sh /path/to/new-empty-kit    # 目标必须尚不存在
```

在 Word 里对包内 `layout.docx`、`review.docx` 选择“文件 → 另存为 → PDF → 最适合打印”，分别存为同目录下的 `layout.pdf`、`review.pdf`；不要覆盖 LibreOffice 参考，不选择云端转换。[微软对 Mac 本机 PDF 保存的说明](https://support.microsoft.com/en-us/word/save-or-convert-to-pdf-on-your-mac)

双击包内 `verify.command` 仅处理已有 PDF。要求两份 PDF 携带可辨识的 Word 创建器/生成器信息（这是来源线索，不是签名）、分别显示本期可见标记，并通过同样的跨页表格、字体、分式、修订和批注区域测量。报告独立写入 `manual-word-report`，不写自动成功记录。没有可信的来源线索时拒绝归因。

**旧的、已交付而无可见批号的两份源稿**不要求重新制作：事先用 `--fixture-dir <密封参考副本> --prepare-unmarked-reference --not-before <会话开始UTC时间>` 为原始两份 DOCX 创建本地 LibreOffice 实测和源指纹。若已有手工 PDF，可运行：

```sh
./Tests/word-unmarked-diagnostic.sh <密封参考副本> <原两份DOCX和手工PDF所在目录>
```

该命令不调用 Word。它要求源文件逐字节相同、PDF 创建器/生成器信息与 Word 相符，且文件内注明的创建日期不早于本次任务；再以相同几何/墨迹门槛比较。未标记 PDF 无法从图面排除另一份内容相同的稿件，结果只能出现在 `unmarked-diagnostic` 下，**不计任何正式比对或 Word 自动导出通过**。失败、弹窗或缺少文件时停止，不点击弹窗或强制退出用户 Word。
