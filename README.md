# XMGlass · 喜马拉雅 UI 实验开关台

把 [WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass) 的思路搬到喜马拉雅上的工程骨架。

**先说清楚它是什么、不是什么：**

- ✅ 它能：在未越狱的直板 iPhone 上，借用 iOS 26/27 的 `worse_query` 沙盒扩展，读喜马拉雅自己的
  数据容器，把里面像「UI / 实验开关」的 plist / JSON 键列出来，并（在你确认后）改写单个键或原始字节。
- ❌ 它不能：像 WCDuoGlass 那样「一键打开液态玻璃」。微信 8.0.81 有一个**已逆向确认**的实验 key
  （`clicfg_ios26_redesign_enabled`）和 mmexpt/PBCoder 缓存格式；喜马拉雅**没有任何公开资料**
  证明它存在同类开关，键名、存储格式、判定链全部未知。所以这里不预置任何 key，改成「先探测、再决定」。

换句话说：WCDuoGlass 是对着已知答案做的工具；XMGlass 是去找答案的工具。找不到就是找不到，工具不编造。

---

## 为什么不能直接照抄 WCDuoGlass

| 微信那套 | 喜马拉雅这边 |
| --- | --- |
| 实验缓存固定叫 `mmexpt/`，两个文件 `exptappkey.cache` / `exptappitem.cache` | 目录名、文件名未知 |
| 值是微信自研 PBCoder（protobuf 线格式的字典容器） | 可能是 plist、JSON、MMKV、SQLite 或自定义二进制 |
| 开关 key 已逆向确认 | 无公开资料，需要自己找 |
| 判定链 `WCUIConfig isLiquidGlassRedesignEnabled` | 类名、方法名未知 |

能复用的只有底层：**沙盒扩展获取**（`worse_query`，GPL-3.0，原样引用）、**容器定位**、
**遍历/备份/写后校验**这套工程做法。业务层必须重写，这就是本工程做的事。

---

## 先判断路线：值不值得改

用 `scan_ipa.py`（或 App Store 页面的「兼容性」）看喜马拉雅是用哪个 SDK 编的，结论完全不同：

| 构建 SDK | 系统标准控件（标签栏、导航栏、开关…） | 能做什么 |
| --- | --- | --- |
| **iOS 26 / 27 SDK** | 已经是 Liquid Glass（除非 Info.plist 里写了 `UIDesignRequiresCompatibility=YES`） | 只有「它自己画的界面」才需要内部开关；扫不到就说明没有可开的 |
| **iOS 18 及更早 SDK** | 跑在兼容模式，**不会**变玻璃 | 数据层改任何 key 都没用；只能等官方用新 SDK 重编，不存在「打开」的办法 |

这一条比找 key 更重要：如果包是老 SDK 编的，本工程只能帮你确认「没有开关」，省得白折腾。

---

## 三步工作流

### 1. 探测：它到底有没有把开关落在本地

构建安装后（见下），依次点：

1. **诊断 → 检测沙盒能力**：定位 `com.gemd.iting` 的 Data 容器，申请 sandbox extension，
   打印容器条目数和 metadata 头。`handle >= 0` 才算这条路走得通。
2. **扫描 → 右上角刷新**：遍历容器（`Library/Preferences`、`Documents`、`Application Support`、
   `Library/Caches` 等），把 plist / JSON 解析成扁平 key，把二进制文件抽成带偏移的可打印字符串，
   按关键词分三档：
   - **高**：`glass` / `liquid` / `redesign` / `ios26` / `duo` / `fold`
   - **中**：`expt` / `abtest` / `experiment` / `blur` / `translucen` / `tabbar` / `navbar` / `theme` / `skin`
   - **低**：`config` / `switch` / `enable` / `layout` / `ui_`
3. 看结果。点进任意文件可以「显示全部键」，点任意键可以看 hexdump、改值、按偏移写原始字节。

判断标准很朴素：

- 出现 `clicfg_…` / `abtest_…` 这种**像实验 key 的字符串**，且对应一个 bool 值 → 值得试；
- 出现 `Glass` / `LiquidGlass` / `Duo` 这种**类名或方法名** → 说明二进制里有实现，开关可能存在；
- 什么都没扫到 → 大概率喜马拉雅就没有这个开关（它可能只是用系统控件，或者根本没做玻璃 UI）。
  这种情况继续折腾数据层没有意义。

### 2. 验证：改完必须冷启动

喜马拉雅在运行时会把自己内存里的配置写回磁盘。所以：

1. 上滑完全退出喜马拉雅（不是回桌面）；
2. 在 XMGlass 里改键；
3. 冷启动喜马拉雅，看界面变化；
4. 没变化或被覆盖 → 用「备份」页还原，换下一个候选。

### 3. 收尾：随时能退回去

每次写入前都会把原文件整份备份到本 App 的 `Documents/Backups/<时间戳>/`（带 manifest 和 SHA-256），
写后立刻回读比对，不一致自动还原。备份最多保留 20 份，「备份」页可以单独还原或删除，
也可以用「文件」App 整体导出。

---

## 已经编译好的 IPA

GitHub Actions 用 macOS runner（实测 Xcode 26.6 / iPhoneOS 26.5 SDK）编译通过：

- 仓库：<https://github.com/zhuof725/XMGlass>
- Actions → 最新一次 **Build unsigned IPA** → Artifacts → `XMGlass-unsigned-ipa`

产物是**未签名**包（`CODE_SIGNING_ALLOWED=NO`），必须用 AltStore / SideStore / Sideloadly 重签后才能装。

安装要点：

- **必须保留 App Group 能力。** 签名工具如果丢掉 entitlements，「诊断」页会显示 `no-app-group`，
  整个方案直接失效——这是唯一的硬门槛。
- 免费 Apple ID 的 profile 是否带 App Groups 取决于签名工具；带不上就换付费账号。
- 装好后先点「诊断 → 检测沙盒能力」，`handle >= 0` 才算这条路通。

## 本地构建

依赖 macOS + Xcode 26+（本工程没有在真机上编译过，见下「状态」）。

```bash
brew install xcodegen
cd XMGlass
# 编辑 project.yml，把 DEVELOPMENT_TEAM 改成你的 Team ID
xcodegen generate
open XMGlass.xcodeproj
```

命令行打包（无签名，交给侧载工具重签）：

```bash
xcodebuild -project XMGlass.xcodeproj -scheme XMGlass \
  -sdk iphoneos -configuration Debug \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

侧载要求：

- **必须保留 App Group 能力**（AltStore / SideStore 自动处理；Sideloadly 要勾选保留 entitlements）。
  `worse_query` 依赖一个你自己签名的 App Group 来伪造 `Library/Caches` 符号链接。
- 系统版本 **iOS 27.3 beta 1 及以下**（beta 2 修补了 `container_query` 的沙盒问题）。
- 喜马拉雅已安装，且至少登录过一次，否则没有数据容器可读。

---

## 离线辅助：scan_ipa.py

如果你能拿到**自己设备的解密 IPA**（App Store 下载的是 FairPlay 加密的，需要越狱机 dump 或
`ipatool` + 解密），可以用：

```bash
python3 tools/scan_ipa.py Ximalaya.ipa --out report.txt
```

它会打印 bundle id、版本、构建 SDK、是否加密，并把二进制里的候选 key、类名、符号按高/中/低列出来。
加密包会明确提示「结果是壳，不可信」。

---

## 目录结构

```
XMGlass/
├── project.yml                 XcodeGen 配置
├── XMGlass.entitlements        App Group 能力
├── Sources/
│   ├── worse_query.{h,m}       沙盒扩展（GPL-3.0，原样引用，未修改）
│   ├── XMSandbox.{h,m}         容器定位（LSApplicationProxy → container_query → inode 反查）+ 遍历
│   ├── XMScan.{h,m}            plist/JSON 扁平化、二进制字符串抽取、关键词分级、报告
│   ├── XMPatch.{h,m}           备份 / 改键 / 写原始字节 / 回读校验 / 还原
│   ├── AppModel.swift          状态与业务逻辑
│   ├── ContentView.swift       诊断 / 扫描 / 开关 / 备份 四页
│   ├── App.swift
│   └── Bridge.h
├── tools/scan_ipa.py           离线 IPA 静态扫描
└── LICENSE                     GPL-3.0（因引用 worse_query）
```

---

## 状态与限制（重要）

- **已通过 GitHub Actions 的 Xcode 26.6 编译（Release，arm64），但还没有在真机上运行验证。**
  编译期问题（Swift 桥接、ObjC 类型）已经修完；运行期是否能在你的设备上拿到沙盒扩展，
  要看 iOS 版本和签名时保留的 App Group。
- **喜马拉雅是否有对应开关，目前没有任何证据。** 扫描结果会直接告诉你答案；工具不会为了「看起来能用」
  预置一个假 key。
- **只改已存在的键，不插入新键。** 如果某个开关只存在于服务端、本地压根没有这条记录，
  plist / JSON 这条路改不了；只能对二进制文件按偏移写原始字节（风险自负），或者放弃。
- 侧载工具会用自己的证书重签，App Group 会被改名，工程里已经按「优先找名字里带 xmglass 的组」处理。
- **Preferences 里的 plist 由 cfprefsd 托管**：直接改文件后，cfprefsd 可能用内存里的旧值覆盖回去。
  改 `Library/Preferences/` 下的文件后，建议重启设备再冷启动喜马拉雅，而不是只杀 App。
  `Application Support` / `Documents` 下的普通文件没有这个问题。
- 改第三方 App 的私有数据有风险：可能触发异常、丢配置、甚至账号风控。先备份，再动手。
- 这套东西依赖的漏洞随时会失效；失效后只能等新漏洞，或者等官方适配。

## 许可

GPL-3.0。`Sources/worse_query.{h,m}` 版权归 Taj C (forcequit)，原样引用未修改；其余代码为本工程新写。
