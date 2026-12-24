# iPadOS M4：本地归档与隐私核对

这是**工程验收**，不是已发布的版本，也不是通过 App Review 的证明。正式分发前仍有单独的开发者确认事项。这里的检查不连接实体 iPad 或打印机，也不登录 Apple 开发者账号。

## 如何复验

在装有 Xcode、对应 iOS SDK 和 Python 3 的 Mac 上，从仓库根目录执行：

```sh
./Tools/ipad-archive.sh
# 或指定尚不存在的本地归档路径（已有路径会拒绝，不覆盖）
./Tools/ipad-archive.sh "$PWD/build/TankPrint-engineering.xcarchive"

# 不重编译，只验已生成、与当前版本匹配的无签名归档
./Tools/verify-ipad-archive.py --negative-tests "$PWD/build/TankPrint-engineering.xcarchive"
```

- 工程 `TankPrintiPad`，Release，`generic/platform=iOS`；关闭签名及配置文件更新。输出 `.xcarchive`，**不是可安装的 IPA**。不会执行 `-exportArchive`、上传或自动提交。
- 检查 `Products/Applications/TankPrint.app` 及归档元数据的版本、构建号、标识符；以 macOS `Info.plist` 的版本与构建号交叉核对。iPad 的 Info 模板从 Xcode 目标的 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION` 展开。
- 不只读工程配置：读实际可执行文件的 Mach-O 平台与最低版本（iOS 17.0）、arm64 单架构及对应 dSYM UUID；查验包内不含分发签名或配置文件。
- 从 Xcode 编译后的 `Assets.car` 查找 iPad 可用的 1024×1024 不透明主图；检查 Info 注册和实际发货的 152×152 不透明 iPad 主屏 PNG。主图来自已有的打印机矢量图，不放大网页缩略图；iPad 的外形遮罩由系统应用。重生主图：`xcrun swift Tools/Icon.swift --ipad Sources/iPadOS/Assets.xcassets/AppIcon.appiconset/TankPrint.png`。
- 查验成品中的中英文局域网权限说明、设置里的完整离线隐私说明、`PrivacyInfo.xcprivacy` 和出口配置。源文件存在不代表已打入包。新建仓库本地分支不会发布这些文本。
- 七类负对照：模拟器平台元数据、错误 dSYM UUID、缺编译目录、缺主屏图、漏磁盘空间理由、把出口布尔值误写成字符串、缺中文隐私说明。每种都改一份成功归档的临时副本；必须以预期原因拒绝，原件不动。

## 隐私说明与工程证据

iPad 设置中的**隐私与本地数据 / Privacy and local data** 可离线阅读；中英文正文与局域网权限提示分别存放在 `Sources/iPadOS/{en,zh-Hans}.lproj/`。这是当前 iPad 代码行为说明，不代替上架时开发者发布的隐私政策。

| 实现 | 本次核对 |
| --- | --- |
| 导入与排版 | `DocumentImporter` 只复制用户选取的文件到应用自己的临时目录；预览、排版、生成 PDF 在本机进行。移除导入项不删用户原件。文件提供方若使用云存储，遵循其自身行为。 |
| 打印与恢复 | 使用系统 UIKit AirPrint，联系选中的打印机；用户选择打印才交接作业。打印机地址/显示名与偏好保存在本机。手动双面的待恢复任务会保存页面与状态，放弃任务删除本地恢复资料，不撤销已提交作业。 |
| 本地诊断、分享 | `AppLog` 只持久化限量的事件计数；可在设置清除。主动导出的脱敏摘要列出状态与选项，不含文件路径、打印机标识或内容。预设备份不等于脱敏诊断。用户选择共享、打印或云文件时数据可以离开本机；这不等同于 TankPrint 自动采集或传送给开发者。 |
| 跟踪与 SDK | iPad 目标未接入广告、分析 SDK、第三方二进制库或自动遥测。当前清单不声明收集类型、跟踪或跟踪域名。正式提交时仍须按实际版本、接收方和保留方式复核 App Store 隐私标签。 |

**Required-reason API：**

- `NSPrivacyAccessedAPICategoryUserDefaults / CA92.1`：`WorkspaceContext`、`AirPrintTransport`、`AppLog` 和语言设置使用本应用的偏好；不申报跨应用组用途。
- `NSPrivacyAccessedAPICategoryDiskSpace / E174.1`：`Platform.availableDiskCapacity` 在 iPad 使用 `volumeAvailableCapacityForImportantUsageKey`。写入大任务前，`PrintSpace.require` 在不足时终止并提示用户；不向打印机、诊断副本或服务器传出空间数值。
- 对照 Apple 的列举清单，iPad 源码未直接读取文件创建/修改时间、系统启动时间或活动键盘。写出时只用文件标识避免覆盖原件，资源预算只取文件大小，不读取时间戳。预检检查当前声明；它不能自动证明未来新增代码、静态库或 SDK 的所有行为。

## 出口配置与正式分发的边界

- 当前目标沿用布尔型 `ITSAppUsesNonExemptEncryption = NO`。源码的 SHA-256 通过系统 CryptoKit 做文件完整性、恢复校验和本地设备标识；系统打印与网络由 UIKit/Foundation 等提供。未发现自行实现的加密协议或随包发货的第三方加密实现。预检查验实际 Mach-O 的动态依赖；新增静态实现、预编译 SDK、联网服务或分发地区变化时，应重新审计，而非机械复用此设置。
- **发布者确认**：核对实体、联系方式、数据保留及分发地区；复核面向用户的政策、App Store 隐私标签与适用出口要求。正式上架时，按 Apple 要求在商店元数据和 App 内提供可访问的正式政策链接。离线说明和本地验证不冒充正式 URL、签名、公证、加密归类批准或商店审核。此任务没有代填、代签或上传。
- **下一阶段另行安排**：真机机型矩阵、实体打印（需另行授权）、开发者签名的分发包及小范围 TestFlight。工程归档通过不代表这些外部步骤已完成。

官方依据：[AppIcon 资产目录](https://developer.apple.com/documentation/xcode/configuring-your-app-icon)、[创建归档](https://developer.apple.com/documentation/xcode/creating-an-archive-of-your-app)、[符号与构建 UUID](https://developer.apple.com/documentation/xcode/building-your-app-to-include-debugging-information)、[Required-reason API 分类](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)、[App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)、[App Review Guidelines 5.1.1](https://developer.apple.com/app-store/review/guidelines/#privacy)、[ITSAppUsesNonExemptEncryption](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)、[Apple 出口合规概览](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/)。
