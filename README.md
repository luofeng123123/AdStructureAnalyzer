# AdStructureAnalyzer — 广告结构分析插件（只读）

一个运行在 **iOS 16.6 越狱 + TrollStore + TrollFools 原位注入** 环境下的裸 dylib 插件，用来 **看清一个 App 里广告到底长什么样**：谁弹的（SDK）、在哪个窗口/控制器/视图层级、按钮在哪、文本是什么、请求发给了哪些域名。

它是 [AdAutoClicker](../) 的姊妹项目，但 **完全独立**：

- **不自动点击**、**不隐藏任何视图**、**不修改 App 的任何界面行为**；
- 不 hook `UIApplication` / `UIScrollView` / 手势等核心路径；
- 唯一的运行时 hook 是可关闭的 `NSURLSession` / `NSURLConnection` 请求记录（只留 scheme / host / path，去掉 query）；
- 使用 **词边界匹配** 识别 SDK 类名，不会再把滴滴的 `DMKPinHeadView` 误认成 `adview` 广告类；
- 文件落盘在 **宿主 App 自己的沙盒** `Documents/AdStructureAnalyzer/`，卸载 App 即一并清除。

---

## 1. 它解决什么问题

| 你之前的困惑 | 本插件给出的答案 |
| --- | --- |
| 这个弹窗是哪个广告 SDK 弹的？ | 窗口 / 根控制器 / 弹出控制器的类名，加上已加载 SDK 镜像清单（`sdk.images`）与命中 SDK 类名清单（`sdk.classes`） |
| 广告层的视图层级是什么？ | 每个非系统窗口的完整节点树 `nodes[]`：类名、相对/绝对坐标、文本、是否可交互、手势、accessibilityIdentifier |
| “跳过 / 关闭”按钮长什么样、在哪？ | `skipHints[]`：按评分排序的候选（文本命中 / 倒计时 / 小按钮 / 角落 / 高层级窗口 + 命中理由） |
| 点到某个位置实际命中了什么？ | 菜单“点选界面元素（只读）”：从命中视图一路到窗口的 `chain[]` |
| 广告请求发到哪些域名？ | `network.hosts`（按次数排序）与 `network.recentRequests`（最近 150 条 method + host + path） |
| 为什么 AdAutoClicker 会乱点？ | 日志开头的 `selftest keyword-boundary:` 一行直接对比裸子串与词边界匹配结果 |

**它不做什么**：不帮你把广告去掉。它只负责把广告结构“拍下来”；后续是否做 SDK 展示入口拦截 / 网络层拦截，要基于这些报告另外评估，且仅限你有权测试的 App。

---

## 2. 构建

### GitHub Actions（推荐）

推送到 `main` 即自动在 `macos-15-intel` 上构建，产物：

- `AdStructureAnalyzer-dylib`（Actions artifact），包含：
  - `AdStructureAnalyzer.dylib`：arm64 + arm64e 通用（约 100 KB 以内）
  - `AdStructureAnalyzer-arm64.dylib`：单 arm64 精简版（第三方 App Store 应用只用这一份即可）

打 `v*` tag 时同时附加到 GitHub Release。

### 本地 macOS

```bash
bash scripts/build.sh
```

要求 Xcode 命令行工具（含 iPhoneOS SDK）。编译参数：`-miphoneos-version-min=14.0 -dynamiclib -fobjc-arc -Os -Wall`，install_name 为 `@rpath/AdStructureAnalyzer.dylib`，仅链接 `UIKit / Foundation / CoreGraphics / QuartzCore`（不依赖 Vision、不依赖第三方库）。

---

## 3. 注入

1. 用 **TrollFools** 选择目标 App → 注入 `AdStructureAnalyzer.dylib`（普通第三方 App 用 `-arm64` 版也行）；
2. 完全退出并重新打开目标 App；
3. 界面上出现蓝色圆形悬浮球 **“析”**（默认在右上区域，可拖动，位置记忆在 `NSUserDefaults` 的 `ASA.ball.x / ASA.ball.y`）；
4. 支持与 AdAutoClicker 同时注入：两者各自用不同图标（“AD” / “析”）与不同窗口层级。

> 若只想离线看结构、不想看到悬浮球：把 `Documents/AdStructureAnalyzer/config.json` 里 `showFloatingBall` 改为 `false` 重启 App。

---

## 4. 使用

点悬浮球 **“析”** 弹出菜单：

| 菜单项 | 行为 |
| --- | --- |
| 立即分析当前广告结构（完整报告） | 主线程抓取全部非系统窗口：节点树 + SDK 清单 + 网络快照，写 `reports/structure-<时间戳>.json` |
| 分析 SDK 与网络请求（不含界面树） | 不遍历节点树，只抓窗口概要 + SDK 清单 + 网络快照，报告很小、很快 |
| 自动捕获：开 / 关 | 切换并立即写回 `config.json`；开启后出现疑似广告层时自动生成完整报告（同签名只报一次） |
| 点选界面元素（只读） | 全屏半透明拾取层：点哪就记录哪里的命中视图及祖先链，写 `reports/pick-<时间戳>.json`；右上角“取消”退出 |
| 查看日志 | 应用内查看当天日志最近 400 行 |
| 分享最近报告 | 系统分享面板导出最近一份 `structure-*.json`（可隔空投送 / 存文件） |
| 生成广告域名规则并分享（Loon / 圈X） | 现抓一次 SDK + 网络快照，自动分类广告域名并写出 Loon / Quantumult X 可直接粘贴的规则片段，随后弹出分享面板 |
| 清除本 App 分析日志 | 删除 `logs/` 下所有 `.log` 与 `.log.old` |
| 取消 | 关闭菜单并恢复原来的 key window |

### 数据文件（宿主 App 沙盒 `Documents/AdStructureAnalyzer/`）

```
Documents/AdStructureAnalyzer/
├── config.json                     # 首次启动自动生成
├── pending-summary.txt             # 进入后台/终止时暂存的摘要，下次启动写入日志
├── reports/
│   ├── structure-20261222-114512-123.json
│   └── pick-20261222-114530-456.json
├── rules/                          # 每次带网络数据的报告自动生成
│   ├── loon-com.welove520.welove-20261222-130512-123.conf
│   ├── quanx-com.welove520.welove-20261222-130512-123.conf
│   └── domains-com.welove520.welove-20261222-130512-123.json
└── logs/
    └── 2026-12-22.log              # 2 MB 轮转为 .log.old
```

用 Filza / TrollFools 的“文件”入口 / `ios file provider` 等方式取出；或在插件内用“分享最近报告”/“生成广告域名规则并分享”直接导出。

---

## 5. 报告格式（`schema: 1`）

### 5.1 顶层

| 字段 | 说明 |
| --- | --- |
| `schema` | 固定 `1` |
| `tool` / `version` | `"AdStructureAnalyzer"` / `"0.2.0"` |
| `capturedAt` | ISO-8601（含小数秒） |
| `trigger` | `auto` / `manual` / `manual-sdk-network` |
| `app` | `bundleId, name, version, build` |
| `device` | `model, machine, systemName, systemVersion, screen`（如 `1170x2532@3`） |
| `nodeBudget` | 本次节点预算（`maxNodes`，夹取 300–8000） |
| `sdk` | 仅 `includeSDK` 时存在，见 5.3 |
| `network` | 仅 `includeNetwork` 时存在，见 5.4 |
| `windows[]` | 窗口数组，见 5.2（系统 chrome 窗口也列出但只带 `isSystem: true` 与跳过原因） |
| `note` | 只读声明 |

### 5.2 窗口对象 `windows[i]`

| 字段 | 说明 |
| --- | --- |
| `index` | 在 `UIApplication.windows` 中的原始下标 |
| `className` | 窗口类名（如 `UIWindow`、`GDTAdWindow`…） |
| `windowLevel` | 窗口层级（广告 SDK 常在 `2000+`，即 `UIWindowLevelAlert` 之上） |
| `frame` | `[x, y, w, h]` 屏幕坐标 pt |
| `hidden` / `alpha` / `tag` | 基础状态 |
| `isSystem` | 是否被识别为系统 chrome 窗口（键盘、文本效果、状态栏等，不分析） |
| `rootVC` / `presentedVC` | 根控制器 / 当前弹出的控制器类名 |
| `adContext` | 广告层判定上下文，见下表 |
| `nodes[]` | 仅完整报告：节点树数组（BFS 顺序，`p` 为父节点下标） |
| `skipHints[]` | 仅完整报告：疑似“跳过/关闭/倒计时”候选，最多 15 条 |

`adContext` 字段：

| 字段 | 说明 |
| --- | --- |
| `isAdLike` | 最终是否判为“疑似广告层”（只打标记，不做任何操作） |
| `hasAdClass` | 窗口 / 根 VC / 弹出 VC / 任一节点类名按词边界命中 `sdkKeywords` |
| `matchedKeywords` | 形如 `["adview@GDTAdView", "splash@SplashAdWindow"]`（关键词@示例类名） |
| `matchedClasses` | 命中关键词的类名列表（每窗口最多 40 个，全报告汇总最多 200 个） |
| `hasCTA` / `ctaCount` | 文本命中强 CTA 短语（“立即下载 / 立即安装 / 查看详情 / Install Now / Learn More”等）及次数 |
| `hasAdMark` | 文本含“广告”/`sponsored`/`advertisement`/独立的 `ad` |
| `hasSkipText` | 文本命中 `skipWords`（“跳过 / 关闭 / Skip / × / 我知道了 …”） |
| `hasCountdown` | 文本形如倒计时（“跳过 3”“3s 后跳过”“广告5s”） |
| `highLevelWindow` | `windowLevel > 0.5` |
| `focusClass` | 焦点视图类名（主窗口内模态弹出且面积 ≥ 60% 时取 `presented.view`，否则整窗） |
| `nodesVisited` / `maxDepthSeen` / `hiddenSubtreesSkipped` | 遍历统计 |

广告层启发式（仅用于打标记与分配 `skipHints`）：

```
isAdLike = hasAdClass
        || hasAdMark
        || (hasCTA && (highLevelWindow || hasSkipText || hasCountdown))
        || (highLevelWindow && hasSkipText && (hasCountdown || hasCTA))
```

### 5.2.1 节点 `nodes[j]`

| 字段 | 说明 |
| --- | --- |
| `d` | 深度（窗口为 0） |
| `p` | 父节点在 `nodes[]` 中的下标（-1 为根） |
| `c` | 类名 |
| `f` | 相对窗口的 `[x, y, w, h]`（0–1，四位小数） |
| `a` | 相对窗口的绝对 `[x, y, w, h]`（pt，一位小数） |
| `t` | 文本（UILabel / UIButton 标题 / UITextView / UITextField / attributedText / accessibilityLabel，≤100 字，仅在非空时出现） |
| `ui` / `ctl` / `en` | 可交互 / 是 UIControl / 控件可用 |
| `inf` | 是否位于焦点视图内 |
| `aid` | `accessibilityIdentifier`（≤60 字） |
| `g` | 手势摘要，如 `["UITapGestureRecognizer(en=1,st=0,tg=2)"]`（最多 4 个） |

> 隐藏子树（`hidden` 或 `alpha < 0.02`）直接跳过，计入 `hiddenSubtreesSkipped`，不占节点预算。
> 预算优先分给 `windowLevel > 0.5` 的非系统窗口，其次普通窗口，最后系统窗口。

### 5.2.2 `skipHints[]`

每条：`idx`（节点下标）、`cls`、`text`、`frame`（相对）、`score`、`reason`（如 `文本+精确+倒计时+高层级窗口+广告层+小按钮+角落`），可选 `ctl`、`gestures`。

评分规则（**只打分不点击**）：

| 信号 | 分值 |
| --- | --- |
| 文本命中 `skipWords` | +3 |
| 文本与某个 skip 词完全相等 | +1 |
| 倒计时文本 | +2 |
| 高层级窗口（`windowLevel > 0.5`） | +1 |
| 所在窗口 `isAdLike` | +3 |
| 无文本、可交互、在焦点内、尺寸 ≥16×16pt 的“结构候选” | 小按钮（面积 ≤6% 窗口）+1；位于角落（上/下 + 左右 30% 带）+1 |
| 面积 > 30% 的整屏容器 | -8 |
| 最终分 < 3 不入选 | — |

### 5.3 `sdk`（`includeSDK: true` 时）

| 字段 | 说明 |
| --- | --- |
| `keywords` | 当前生效的 `sdkKeywords` |
| `images[]` | 已加载镜像（`_dyld_image_count/_dyld_get_image_name`）中，**文件名或父目录名**（如 `Frameworks/GDTMobSDK.framework` 的 `GDTMobSDK`）按词边界命中关键词的项：`{image, keywords}`，最多 80 条；`/System/`、`/usr/lib/` 系统库（CoreImage、vImage、ImageIO…）不参与匹配 |
| `classes[]` | 运行时所有类（`objc_copyClassList`）中按词边界命中关键词的类名（先用关键词拼接串做粗筛，再精筛；`class_getImageName` 属于系统库的类直接跳过），最多 300 条，按字母排序 |
| `classMatchTotal` | 实际命中总数（截断前） |

类名结果缓存 20 秒 / 关键词变化即失效，避免每次抓取都全量扫描运行时类表。

### 5.4 `network`（`includeNetwork: true` 时）

| 字段 | 说明 |
| --- | --- |
| `recording` | 当前是否在记录（对应 `captureNetwork`） |
| `requestsCaptured` | 本次进程生命周期内累计记录数 |
| `uniqueHosts` / `hosts[]` | 去重域名及次数：`{host, count}`，按次数降序 |
| `recentRequests[]` | 最近 150 条：`{t, m, scheme, host, path, src}`（`t` 为 Unix 时间；`path` ≤160 字；`src` 如 `NSURLSession` / `NSURLSessionDownload` / `NSURLConnection`） |
| `note` | 范围声明 |

**不记录**：query string、body、header、cookie；**抓不到**：`WKWebView` 内请求（独立进程）、Socket / CFNetwork 直连、C++ 层网络库。

### 5.5 点选记录 `pick-*.json`

| 字段 | 说明 |
| --- | --- |
| `pickedAt` / `screenPoint` | 时间与屏幕点（pt） |
| `windowClass` / `windowLevel` | 被命中的窗口 |
| `hitClass` / `hitFrame` / `text` / `vcClass` | `hitTest` 命中的视图、其在窗口内的绝对 frame、提取文本、最近所属控制器类名 |
| `chain[]` | 从命中视图一路向上到窗口：`cls, frame(相对), abs(绝对), text?, ui, ctl, en, gestures?` |
| `error` | 该点没有任何可命中的 App 视图时出现 |

窗口挑选顺序：可见的非系统/非自身窗口按 `windowLevel` 降序，同层取 `UIApplication.windows` 中靠后的，逐个 `hitTest` 直到命中。

### 5.6 自动生成的规则文件 `rules/`

每次采集只要 `network` 段存在（`captureNetwork=true` 且有请求记录），后台自动落盘三份文件：

- `loon-<bundleId>-<时间戳>.conf`：Loon `[Rule]` 片段，可直接粘贴
- `quanx-<bundleId>-<时间戳>.conf`：Quantumult X `[filter_local]` 片段
- `domains-<bundleId>-<时间戳>.json`：分类明细（每个域名的分组、规则类型、次数、理由、样例路径），供核对/改规则

分类只看证据，不针对具体 App 写死：

| 分组 | 判定（按优先级） | 输出 |
| --- | --- | --- |
| `ad` | 1) 命中内置广告平台域名表（穿山甲 `pangolin-sdk-toutiao*.com` / `pglstatp-toutiao.com`、优量汇 `gdt.qq.com` / `gdtimg.com` / `ugdtimg.com`、快手精确域 `open.e.kuaishou.com` / `gdfp.gifshow.com`、Sigmob、Mintegral、AppLovin、Unity Ads、Vungle、InMobi、Chartboost、Tapjoy、Fyber、StartApp、AdColony、百度联盟、AdMob 等） | 平台自有域名输出 `DOMAIN-SUFFIX`（整域拦截）；共享平台子域输出精确 `DOMAIN` |
| `ad` | 2) 请求路径命中广告端点：`get_ads`、`/api/ad/`、`ad/union`、`mediation/exchange`、`material/check`、`ad-pattern`、`ads_svp_`、`gdt_mview`、`/splash`、`/interstitial`、`/rewarded`、`/creative` 等 | 未知平台只给精确 `DOMAIN`（不擅自扩成后缀，避免误伤） |
| `ad` | 3) 主机名标签含广告 token：`ad/ads/adx/adserver/advert/pangle/pangolin/gdt/gdtimg/ugdtimg/pglstatp/sigmob/mintegral/applovin/...` | 精确 `DOMAIN` |
| `adTrack` | 广告 SDK 的上报/配置域（如 `sdk.e.qq.com`、`dp3.qq.com`） | 单列在「可选」注释下输出，可整段注释 |
| `tracking` | 普通统计/日志域：路径 `app_log`、`log_settings`、`/log`、`/event`、`/report`、`/stats`、`/monitor`、`/collect`，主机 token `log/mta/apm/toblog/tracer/...` | **不生成规则**，以 `#` 注释列出 |
| `other` | 其余（App 自身接口等） | 仅注释列出 |

同一规则域名自动合并计数与理由；文件头写明 App、生成时间与粘贴位置说明。

**用法**

1. 在目标 App 里让广告真实加载一次（开屏/插屏弹出时最佳，或正常用几分钟积累请求），点「析」→「生成广告域名规则并分享（Loon / 圈X）」；
2. 分享到微信/文件/隔空投送，把 `.conf` 发到电脑或手机直接打开；
3. Loon：配置 → 当前配置 → 编辑 → 把 `DOMAIN...REJECT` 行粘到 `[Rule]` 段（`FINAL` 之前）→ 保存 → 关开 VPN → 杀掉目标 App 重开；
4. Quantumult X：设置 → 配置文件 → 编辑 → 把 `host-suffix / host` 行粘到 `[filter_local]` 段靠前位置 → 保存 → 重连 VPN → 杀掉目标 App 重开；
5. 规则基于本次观察到的域名：某广告平台这次没发请求就不会出现，多抓几次或手工补充；`domains-*.json` 的 `reasons` 与样例行可帮你判断加减。

微爱（`com.welove520.welove` 6.4.7）实测过一次：分类得到 8 条 `ad` + 2 条 `adTrack`，拦截后开屏/视频广告消失：

```
DOMAIN-SUFFIX,pangolin-sdk-toutiao.com,REJECT
DOMAIN-SUFFIX,ugdtimg.com,REJECT
DOMAIN-SUFFIX,pangolin-sdk-toutiao-b.com,REJECT
DOMAIN-SUFFIX,pangolin-sdk-toutiao1.com,REJECT
DOMAIN-SUFFIX,gdt.qq.com,REJECT
DOMAIN-SUFFIX,pglstatp-toutiao.com,REJECT
DOMAIN,gdfp.gifshow.com,REJECT
DOMAIN,open.e.kuaishou.com,REJECT
# adTrack（可选）
DOMAIN,sdk.e.qq.com,REJECT
DOMAIN,dp3.qq.com,REJECT
```

---

## 6. 词边界匹配（为什么不误伤地图大头针）

`ASATokensForIdentifier` 在 **驼峰 / 连续大写缩写 / 非字母数字** 处切词并转小写：

| 标识符 | tokens |
| --- | --- |
| `DMKPinHeadView` | `dmk, pin, head, view` |
| `SplashAdView` | `splash, ad, view` |
| `GDTAdView` | `gdt, ad, view` |
| `GDTMobSDK.framework` | `gdt, mob, sdk, framework` |

`ASAIdentifierMatchesKeyword(identifier, keyword)` 的判定：

1. 关键词同样切词并拼接成 `compact`；
2. 标识符的 **连续 1–4 个 token** 拼接后与 `compact` 相等 → 命中（`GDTAdView` 的 `ad+view` = `adview` → 命中）；
3. 或关键词只有一个 token 且长度 ≥ 5，且标识符的某个 token 以它开头 → 命中（`splash` 命中 `SplashScreen`，`advert` 命中 `Advertisement`；长度 3–4 的关键词如 `ima`、`gdt` 只做整 token 相等匹配，不再把 `UIImageView` 误判为 `ima`）；
4. 裸子串不再参与判定。

插件启动日志会写一行自检，直接可在日志里核对：

```
selftest keyword-boundary: DMKPinHeadView~adview=0 GDTAdView~adview=1 SplashAdView~splash=1 SplashAdView~appopen=0
```

（对照 AdAutoClicker v0.5.6 及以前：`adview` 是 `DMKPinHeadView` 的裸子串，导致滴滴地图大头针被当成广告控件。）

---

## 7. 自动捕获流程

```
App 启动 / 回到前台 / 非自身窗口变为可见
        │
        ▼
延迟 1.2s（前台）或 0.5s（新窗口）→ 轻量探查
  captureWithConfig: includeTrees=NO includeSDK=NO includeNetwork=NO
  （每窗最多 800 节点、深度 ≤14，不生成报告）
        │
        ├─ 没有任何非系统窗口 isAdLike → 结束（零开销）
        ▼
计算签名 signatureForCapture:
  className|windowLevel|rootVC|presentedVC|ad/no  以 ";" 连接
        │
        ├─ 与上一次自动捕获签名相同 → 跳过（同一广告层不重复写）
        ▼
全量抓取：includeTrees=YES includeSDK=YES includeNetwork=YES，trigger="auto"
  → 主线程采集（一次 BFS）→ 后台队列写 JSON → 回主线程提示并记日志
```

- 自动捕获可通过菜单或 `config.json` 的 `autoCapture` 关闭；关闭后仅手动分析；
- 点选/菜单打开期间不自动探查；
- 正在分析时再次触发会延后 0.8s 重试。

---

## 8. 配置 `config.json`

首次启动自动生成，缺省值：

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `configVersion` | `1` | 配置版本号 |
| `enabled` | `true` | `false` 时插件完全不启动（不建悬浮球、不装 hook、不捕获），仅写日志 |
| `showFloatingBall` | `true` | 是否显示悬浮球“析”；`false` 时窗口仍在但完全穿透、不接收触摸 |
| `autoCapture` | `true` | 出现疑似广告层时自动生成完整报告 |
| `captureNetwork` | `true` | 记录进程内 `NSURLSession` / `NSURLConnection` 的 host/path（`false` 时不安装任何 hook） |
| `maxNodes` | `3000` | 单份完整报告的节点总预算（夹取 300–8000；约 3000 节点 ≈ 报告 1–3 MB） |
| `maxDepth` | `25` | 节点树最大深度（夹取 3–40） |
| `ballAutoHideSeconds` | `0` | `>0` 时悬浮球在若干秒后降到 32% 透明度（仍可点，点一下恢复） |
| `sdkKeywords` | 34 个（见下） | 词边界匹配的广告 SDK 关键词 |
| `skipWords` | 15 个 | 仅用于 `skipHints` 评分的跳过/关闭文本线索 |

默认 `sdkKeywords`：
`splash, interstitial, rewarded, appopen, appopenad, gdt, csj, buad, ksad, pangle, applovin, unityads, vungle, mintegral, sigmob, baidumob, mobads, admob, adview, advert, admanager, adcontroller, adpresenter, adwindow, adpopup, adalert, ima, adcolony, chartboost, inmobi, ironsource, tapjoy, fyber, startapp`

默认 `skipWords`：
`跳过, 关闭, Skip, Close, ×, ✕, ✖, ╳, 跳过广告, 关闭广告, 我知道了, 以后再说, Not now, No thanks, No, thanks`

菜单切换 `autoCapture` 会立即写盘；其他键手工编辑后需重启 App 生效。

---

## 9. 日志速查（`[ASA]` 前缀 + `logs/YYYY-MM-DD.log`）

| 关键字 | 含义 |
| --- | --- |
| `AdStructureAnalyzer v0.2.0 starting: bundle=...` | 启动，带宿主 App 包名/版本 |
| `selftest keyword-boundary: ...` | 词边界匹配自检 |
| `network capture enabled` / `disabled` | 网络记录状态 |
| `network hooks installed ...` | 已完成 NSURLSession / NSURLConnection swizzle |
| `net: new host=... src=... path=...` | 首次出现的请求域名（DEBUG 级） |
| `overlay installed: ball=shown level=3010` | 悬浮球窗口已创建及层级 |
| `overlay level raised to ...` | 悬浮球层级被动态抬高以盖住新出现的广告窗口 |
| `menu action: full analysis` 等 | 菜单操作（full analysis / sdk+network analysis / toggle autoCapture / pick element / show logs / share latest report / generate ad-domain rules / clear logs） |
| `autoCapture set to 1` | 自动捕获已切换 |
| `[auto] ad-like window detected (reason=... ) — capturing full report; sig=...` | 自动探查命中并开始全量抓取 |
| `[summary] trigger=... windows=N(app=.. system=..) adLikes=.. nodesVisited=.. sdkImages=..[...] sdkClasses=.. hosts=.. requests=..` | 每次分析的摘要头 |
| `window[i] 类名 level=.. adLike=.. signals{adClass=..[kw@类名] cta=.. mark=.. skip=.. countdown=..} vc=root->presented focus=.. nodes=.. hints=[类 "文本" score=.. \| ...]` | 每个非系统窗口一行（hints 最多 3 条） |
| `[analysis] trigger=.. trees=.. sdk=.. network=.. windows=.. elapsedMs=..` | 采集耗时 |
| `[report] saved path=... bytes=...` | 报告写入成功（含绝对路径与字节数） |
| `rules capture: sdkImages=.. sdkClasses=..` | 手动生成规则前的 SDK 线索快照 |
| `[rules] ad=N adTrack=M tracking=K other=O loon=... quanx=...` | 规则文件已生成（每次带网络数据的报告自动生成，或菜单手动生成） |
| `[rules] DOMAIN-SUFFIX,域名 xN reasons=...` | 单条规则的命中次数与依据（`known-ad-domain` / `ad-path` / `ad-host-token` / `known-ad-host` 等） |
| `[pick] point=(x,y) window=.. hit=.. vc=.. text=".."` / `[pick] chain(hit->window, N): A <- B <- C` | 点选结果 |
| `[pick] saved path=...` | 点选记录写入成功 |
| `picker shown: ...` / `picker picked point=...` / `picker cancelled` | 拾取层状态 |
| `share: presenting report ...` / `share: no report available yet` | 分享 |
| `[previous-session] ...` | 上次退出前暂存的摘要（`pending-summary.txt`） |

---

## 10. 模块结构（`src/`）

| 文件 | 职责 |
| --- | --- |
| `ASAEntry.m` | `__attribute__((constructor))`：主队列异步调用 `ASAManager start` |
| `ASAManager.{h,m}` | 生命周期、通知监听、自动探查与去重、手动分析、点选处理、分享定位、pending summary |
| `ASAOverlay.{h,m}` | 悬浮球“析”（可拖动、位置记忆、动态置顶、穿透式窗口）、ActionSheet 菜单、Toast、只读拾取层、日志查看器、分享面板 |
| `ASASnapshot.{h,m}` | 只读采集引擎：窗口清单、BFS 节点树、广告层启发式、`skipHints` 评分、SDK 清单、报告/点选落盘、`pickInfoAtScreenPoint:` |
| `ASARuleGenerator.{h,m}` | 广告域名分类器 + 规则渲染：广告平台域名表/精确表、广告端点路径正则、主机 token、统计域排除；生成 Loon / Quantumult X 规则片段与 `domains-*.json` |
| `ASANetwork.{h,m}` | 可选的 NSURLSession / NSURLConnection 记录器（host/path 环形缓冲 300 条、新 host 日志） |
| `ASAConfig.{h,m}` | `config.json` 读写与默认值 |
| `ASALogger.{h,m}` | 串行队列日志（NSLog + os_log + 文件，2 MB 轮转） |
| `ASAUtil.{h,m}` | 词边界分词/匹配、文本提取、坐标换算、系统 chrome 窗口识别、自身窗口识别、倒计时识别、时间格式 |

产物与配置标签：窗口 tag `0x41534101`（悬浮球）/ `0x41534102`（拾取层）；`ASAIsOwnOverlayWindow` 让报告与点选自动忽略自身窗口；`ASAIsSystemChromeWindow` 忽略键盘、文本效果、状态栏、`UISceneUIWindow` 等系统窗口。

---

## 11. 限制与注意事项

- **只读**：它不会让广告消失；它只写出 Loon / 圈X 的域名拦截规则，由你确认后自行配置到代理 App 里（真正让广告消失的是代理规则，不是本插件）。
- **自动规则只覆盖抓到的域名**：规则生成基于本次会话实际出现过的请求；没有拉起的广告平台不会出现在规则里。`tracking/other` 分组默认不生成拦截行，未知平台的广告域名先用精确 `DOMAIN`，确认后可自行改为后缀规则。
- **网络覆盖有限**：只看到进程内 `NSURLSession` / `NSURLConnection`；WKWebView、Socket、C++ 私有网络库、系统守护进程流量都看不到。仅记录 host 与 path，已去掉 query，不记录明文参数。
- **类名启发式会漏也会误**：自研广告位通常不叫 `AdView`，会被归为“非广告层”，但只要有强 CTA / 倒计时 / 高层级窗口仍可能被判为 `isAdLike`；`sdkKeywords` 可自行增补。
- **`skipHints` 只是候选**：它复用 AdAutoClicker 的评分直觉（文本+倒计时+高层级+小按钮+角落-整屏），分值高低不代表一定能关掉广告。
- **性能**：完整报告在主线程做一次 BFS（约 3000 节点通常 < 100 ms），写入在后台队列；`objc_copyClassList` 在后台预热并缓存 20 秒。低端机可把 `maxNodes` 降到 1200。
- **隐私**：报告含界面文本与请求域名/路径，导出分享前请自行评估。
- **系统版本**：最低 iOS 14.0；仅在 arm64 / arm64e 上构建，未做 armv7。
- **合规**：仅用于你拥有或获授权的 App 的调试分析；请勿用于绕过第三方服务的付费/激励广告或其它违规用途。

---

## 12. 与 AdAutoClicker 的关系

| | AdAutoClicker | AdStructureAnalyzer |
| --- | --- | --- |
| 目的 | 自动点掉广告跳过/关闭按钮 | 只读记录广告结构与线索 |
| 对界面 | 点击、识别、重试 | 不点击、不隐藏、不改动 |
| 类名匹配 | v0.5.6 及以前为裸子串 | 词边界 token 匹配 |
| 产物 | `Documents/AdAutoClicker/`（日志、config、rules、learn） | `Documents/AdStructureAnalyzer/`（日志、config、reports） |
| 悬浮球 | 深色 “AD” | 蓝色 “析” |
| 注入 | `AdAutoClicker.dylib` | `AdStructureAnalyzer.dylib` |

两者可同时注入同一 App，互不写对方目录、窗口层级各自动态避让。
