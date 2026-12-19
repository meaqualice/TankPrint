# P1 无纸验证记录

本轮在 macOS 上使用合成文件、模拟队列和只校验参数的 IPP 请求。没有向真实队列提交打印作业，没有测量实体走纸、墨水消耗或打印分辨率。

## 基础测试与构建

- `./build.sh test` 通过，输出 35 条 PASS 记录，含中英文各 319 条文案检查。[专项回归](../Tests/ToolsCheck.swift)覆盖预览复用、相邻预取、容量及字节上限、取消、原稿变更、介质组合、裁切和手动双面流程。
- `./Tests/benchmark.sh` 完成 8 组 32 页测试，组合为 300 或 600 dpi、单面或双面、1 或 99 份。每组相同分辨率与单双面设置下，1 份与 99 份的临时 PDF 大小一致。本次峰值常驻内存约 63–94 MiB。
- `./build.sh` 构建成功，应用通过 `codesign --verify --strict` 本地签名检查。

基础测试生成 `build/TankPrint-Feed.pdf` 和 `build/TankPrint-Grayscale.pdf`。模拟队列验证了校准两趟的页序、配置按队列隔离、长短边旋转、奇数面补白与份数。另在本机将灰阶 PDF 栅格化，成功解码二维码为 `TankPrint grayscale test 01`。实体纸张上的方向、页序和二维码可读性仍待实测。

## 单色和 1200 dpi

运行 [README 中的可选检查](../README.md#开发与测试)。本机 HP Smart Tank 510 series 的可用队列报告单面、彩色及单色，分辨率列表只有 600 dpi。应用默认拟提交 A4、普通纸、单面、单色、普通质量、1 份，未指定分辨率。独立实验使用 `Validate-Job`，均设置 `ipp-attribute-fidelity=true`，不上传文件。初次直连未获得响应，最终复测如下。

| 独立校验的属性 | 本机 CUPS | 设备直连 IPP |
| --- | --- | --- |
| `print-color-mode=monochrome` | successful-ok | successful-ok |
| `printer-resolution=1200dpi` | successful-ok | successful-ok |
| 同时指定以上两项 | successful-ok | successful-ok |

参数校验通过后，应用仍按队列和设备声明列出可选分辨率。单色请求没有指定墨盒。以下四项结果均为**未知**，没有依据将 1200 dpi 或纯黑墨标为已支持。

| 待确认事项 | 缺少的证据 |
| --- | --- |
| CUPS 实际转发的参数 | 真实作业的转发记录 |
| 设备实际接收的参数 | 对应作业的设备端记录 |
| 是否仅使用黑墨 | 受控试印与分色耗墨测量 |
| 物理输出是否达到 1200 dpi | 按原始尺寸输出和可分辨细节测量 |

## DOCX 双引擎对照

`./Tests/word-smoke.sh` 和 `./build/word-check --libre` 均通过。使用[合成样稿](../Tests/fixture.py)生成的 `build/word-test/review.docx`，比较本机 Word 与 LibreOffice 导出的 PDF。下表为 PDFKit 文本提取结果。

| 检查项 | Microsoft Word | LibreOffice |
| --- | --- | --- |
| 强制分页及第二页标记 PAGE66 | 2 页，标记存在 | 2 页，标记存在 |
| 指定缺失字体 TankPrintMissingFont987 的 FONT42 | 可提取，首字符属性为 Helvetica | 可提取，首字符属性为 Helvetica |
| 表格 LEFT11、RIGHT22 | 均存在 | 均存在 |
| 修订 OLD33、NEW44 | 均存在 | 均存在 |
| 批注锚点 ANCHOR55 | 存在 | 存在 |
| 批注正文 NOTE77 | 可提取 | 未提取到 |

文本可提取性不能证明批注可见、实际字形或版面一致。引擎版本、字体和修订显示设置可能影响结果。可对照 `build/word-test/Output-review.pdf` 和 `build/word-test/LibreOffice-review.pdf`。

引擎分别使用独立缓存。Word 转换失败时，用户可确认对当前文件改用 LibreOffice。若文档正在 Word 中打开，需先关闭文档，不能通过切换引擎绕过占用检查。
