# 双面走纸回放

在仓库根目录运行 `./build.sh test`，用浏览器打开 `build/DuplexSimulator.html`。需要 macOS、Xcode、Python 3 和 Node.js 18+，不需要安装第三方包。CI 和标签构建的 `duplex-traces` 附件也包含可单独打开的离线 HTML，保留 14 天。

[Swift 模拟器](../../Tests/PhysicalPrinterSimulator.swift)记录每一步的进纸叠、出纸叠、当前纸张 ID、两面印迹和朝向。[独立判据](../../Tests/PhysicalPrinterCheck.swift)生成成品阅读结果和首个差异，重复执行并比较 JSON。播放器只显示这些记录，不调用应用、CUPS 或网络。完整纸叠快照仅用于小样例，穷举矩阵关闭轨迹记录。

1. 按原稿页数、份数、排版、纸路和结果依次筛选。后面的选项只保留已有组合，清除筛选可恢复全部样例。
2. 选择 `A-order0-turn0` 和 `B-order1-turn0` 对比顶取和底取。选择 `booklet5` 查看空格和折页，选择 `landscapeRight` 查看进纸边错误。
3. 可播放、暂停、步进、拖动进度条或跳到特定事件。`skipWhite` 演示跳白导致缺纸，`jam` 演示中断，`jamRecovery` 演示模拟器保留纸叠并从同一位置继续。应用的 P5 指定断点续打与损坏纸重建已搁置。
4. 表格始终显示最终成品。字母代表源文件，# 后为份号，方括号内为页码，□ 为空格。页面中的 A 面、B 面是物理纸张的两个面。

仅改播放器时，保留 `build/duplex-p0/index.json` 和 `traces/`，运行以下命令重新生成并逐帧检查。

```sh
python3 Tools/DuplexSimulator/build.py
node Tools/DuplexSimulator/check.js
```
