# 长桥岛 · LongbridgeIsland

把长桥 OpenAPI 的美股实时行情直接显示在 iPhone 灵动岛 / 锁屏上的 iOS 应用。

**适用场景：股票盯盘** —— 开会、通勤、走在路上，不用反复打开 App：
长按灵动岛（或扫一眼锁屏）就能看到主标的的实时价、涨跌幅和当日全时段分时走势；
点进 App 还能看大图、均价线和逐笔明细。

<p align="center">
  <img src="docs/screenshots/app-main.jpg" width="23%" alt="主界面">
  <img src="docs/screenshots/quote-detail.jpg" width="23%" alt="详情页">
  <img src="docs/screenshots/dynamic-island-compact.jpg" width="23%" alt="灵动岛收起态">
  <img src="docs/screenshots/lock-screen.jpg" width="23%" alt="锁屏实时活动">
</p>

## 功能

- **灵动岛（收起态）**：左侧股票代码 + 右侧最新价（红涨绿跌）
- **灵动岛（展开态）**：代码 / 涨跌幅浮在曲线上；横轴北京时间、纵轴价格刻度；下面是当日全时段分时
- **锁屏 / 通知中心**：主标的大字价格 + 分时曲线 + 另外两只概要
- **App 主界面**：主标的卡片（大字价格 + 全时段分时 + 成交量）+ 自选列表（可拖动排序）
- **详情页**：价格线 + 均价线 + 右侧逐笔明细（北京时间 / 价格 / 成交量 + 涨跌箭头），
  下方今开 / 基准 / 最高 / 最低 / 成交量 / 涨跌幅
- **23×5 全时段**：夜盘（20:00–04:00 ET）、盘前、盘中、盘后连续 24 小时的分钟分时
  （`trade_session=100`）；时段标签、涨跌基准按美东日历自动切换
- **后台刷新**：没有 APNs 权限时用静音音频保活 + REST 轮询在后台继续 `update()`；
  只在内容变化时推送节流

> 四张截图均来自 iPhone 17（2026-12-18 夜盘）。开发中模拟器验证图（曲线对齐 / 坐标轴 probe）在 `docs/` 下。

## 下载

- [最新 Release](https://github.com/huangyebiaoke/LongbridgeIsland/releases/latest) 提供 `LongbridgeIsland.ipa`（v1.0.0）
- ⚠️ 附带的 IPA 是 **development 签名**（个人开发证书，有效期至 2026-12-24），
  只能装在签名描述文件里已注册的设备上。其他设备请按下面「构建与安装」用自己的 Team 编译。

## 环境要求

- Xcode 26 / iOS 17+（真机需 iOS 16.1+ 才有灵动岛，实际以 iPhone 14 Pro 及以上为准）
- 长桥账户已开通 **OpenAPI 行情权限**（长桥 App → 我的 → 行情商店；美股 LV1 通常随账户免费）
- 网络能访问 `openapi.longbridge.cn`（大陆直连可用；海外可改 `.com`）

## 构建与安装

```bash
xcodegen generate
xcodebuild -project LongbridgeIsland.xcodeproj -scheme LongbridgeIsland \
  -sdk iphoneos -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath ./build -allowProvisioningUpdates DEVELOPMENT_TEAM=<你的TeamID> build

xcrun devicectl device install app --device <设备UDID> \
  build/Build/Products/Debug-iphoneos/LongbridgeIsland.app
```

在 `project.yml` 里把 `DEVELOPMENT_TEAM` 和 bundle id 前缀改成你自己的。

### 图表坐标逻辑的回归测试（macOS 命令行）

`MarketCalendar` / `ChartAxis` / `ChartSeries` 都是纯逻辑，不依赖 UIKit。改完可以这样跑：

```bash
swiftc -swift-version 5 -o /tmp/charttests \
  Core/MarketCalendar.swift Core/ChartAxis.swift Core/QuoteSnapshot.swift \
  Core/IslandQuote.swift Core/ChartSeries.swift \
  Tests/ChartLogic/main.swift && /tmp/charttests
```

覆盖：23×5 四段边界 / 20:00 夜盘起点、跨北京午夜换算、夏令时/冬令时、重复点去重、
X 轴收窄、全时段曲线范围。

## 登录

App 内点「获取验证码」→ 自动跳到长桥授权页 → 输入显示的验证码 → 完成授权后 App 自动开始订阅。
实现用的是 OAuth 2.0 Device Flow：

```
POST /oauth2/device/authorize   → device_code + user_code
POST /oauth2/token              → 轮询换 access_token / refresh_token
```

client_id 已硬编码在 `Core/LBConfig.swift`（公开客户端，无 secret）。换成自己的需先调 `POST /oauth2/register` 动态注册。

## 技术要点（踩过的坑）

### 0. 灵动岛「有时不刷新」：App 进后台被挂起

这是最容易被误判成「偶发 bug」的问题。根因是机制而非代码：

- Live Activity 的**实时刷新只有两条路**：APNs push-to-update（需推送证书，免费账号无法申请）、
  或 App 在后台保持运行继续 `update()`
- iOS 在 App 进后台几十秒后挂起进程 → 轮询停止 → 灵动岛停在旧价
- `staleDate` 若设得短（如 120 秒），还会被系统标记为过期甚至隐藏

修复（免费账号唯一可行路径）：
1. `BackgroundKeepAlive` 用 `Info.plist` 已声明的 `audio` 后台模式，循环播放 1 秒静音 WAV 挂住进程
   （`.mixWithOthers` 不打断用户音乐；做成开关，会额外耗电）
2. `staleDate` 放宽到 600 秒，避免被误判过期
3. 推送节流按内容指纹判断：没变不 update（`Text(date, style: .relative)` 自己走字）；
   变了按 `islandUpdateInterval` 节流（详见 0.1）
4. `handleScenePhase` 进后台启保活、回前台停并立刻补拉一次

真机验证（切到「设置」App 模拟进后台）：

```
15:20:24.812 进入后台 (保活=true 灵动岛=true)
15:20:24.866 后台保活已启动（静音循环播放）
15:20:25.978 轮询 tick      ← 后台仍在刷新
...
15:23:07.657 轮询 tick      ← 2分43秒后仍在继续，27 次无中断
```

前台日志里用 `[ISLAND]` 前缀可观察每次 `update`，`devicectl --console` 直接可见。

### 0.1 后台耗电：5 秒一轮的全量轮询（已修）

旧版的后台循环是「每 5 秒：拉报价 + 拉 390 点分时 + 可能写盘 + 到点 force update」，
24 小时不停（夜盘/维护/周末照拉）。一天 1.7 万次报价 + 1.7 万次分时，外加每轮一次
整份采样 JSON 序列化写盘 —— 这是后台耗电的大头，也把 ActivityKit 的更新预算耗光。

现在的调度（`AppModel.nextPollDelay` / `pollOnce`）：

| 时段 | 网络行为 |
|---|---|
| 夜盘 / 盘前（WS 不推送） | 按用户选的刷新间隔轮询（默认 15s） |
| 盘中 / 盘后 + WS 推送正常 | REST 每 60 秒兜底一次（主通道是 WS 推送） |
| 盘中 / 盘后 + WS 停推或断开 | 回退到按刷新间隔轮询 |
| 周末 | 不请求，睡到下一个时段切换（周末 6h 醒一次兜底） |

一起改的：
- **分时不再每轮都拉**：统一 ≥45s 一次（全时段分时每分钟才变一点）
- **Live Activity 只在内容变化时 `update`**：用「内容指纹」（报价字段 + 分时 hash，
  **不含时间戳**）比较，没变不推。Widget 里 `Text(date, style: .relative)` 自己走字，
  不需要靠定时 update 维持；价格变了仍按 `islandUpdateInterval` 节流
- **REST 数据没变不回调 `onQuote`**：不再每轮让整个 SwiftUI 重绘、重算签名
- **WS 重连指数退避**：3→6→12→24→48→60s，不再固定 3 秒重试（碰到 429 会越打越死）
- 「后台持续刷新」开关持久化到 UserDefaults，重启不再被重置成开启

剩余成本：没有 APNs 就必须靠静音音频挂住进程（8kHz 单声道 WAV loop）。这是免费账号
路径下躲不掉的代价，界面里保留了开关。

### 0.2 长按展开灵动岛后价格不刷新：保活被音频中断后的恢复

长按灵动岛会打断音频会话（AVAudioSession interruption）。之前的看护有两个坑：

- 只看 `isActive == false` 才重试；但系统可能把 AVAudioPlayer 悄悄暂停却不发
  `.began` → `isActive` 仍是 true → 永远不重试 → app 被挂起。
  现在看护每 5 秒还会检查 `player.isPlaying`；不播了就强制重启保活。
- 连续 6 次（约 30 秒）失败就 `onUnrecoverable` → 结束灵动岛；而长按造成的
  音频中断本身就要 20~30 秒，容易误触发 → 岛停在旧价。
  现在连续失败只打日志（`保活仍被占用…继续重试`），不再结束灵动岛，
  只要用户还开着后台刷新就一直试。

**诊断**：`IslandLog` 现在同时把日志追加到 `Documents/island.log`（≤400KB），
真机 os_log 抓不到时可用
`xcrun devicectl device copy from --domain-type appDataContainer --domain-identifier com.dylan.longbridgeisland --source Documents/island.log --destination /tmp/island.log`
取回。另外 `liveActivityWanted` 也持久化了：远程 launch 时 `Activity.request` 可能报
"Target is not foreground" → 回前台会自动重试启动。

此外：音频中断/看护发现掉线时会用 `UIApplication.beginBackgroundTask` 申请约 30 秒
后台宽限时间 —— 音频一断系统可能立刻挂起 app，watchdog 的 Task 就没机会跑；
宽限时间正好覆盖 20~30 秒的中断窗口。看护恢复成功就立刻结束这个后台任务。
另外日志会记录「场景 inactive」的转换以及每次 update 的「提交 / ok Nms」耗时，方便排查。

### 0.3 展开态灵动岛：去掉数据行，加横纵坐标轴

长按灵动岛的展开态现在只留分时图：

- 去掉下方「今开/最高/最低/昨收/更新」整排
- 横轴：北京时间 HH:mm（按范围每 2~6 小时一个刻度，如 09:00 / 11:00 / 13:00 …）
- 纵轴：价格刻度（nice tick，如 134.00 / 136.00 / 138.00）
- **标题/价格浮在曲线顶端**（不再用 leading/trailing 区域占掉顶部那一行），
  展开态整块区域都给曲线 + 坐标轴
- 实测：系统还有 ~40pt 的顶部偏移 + ~24pt 的底部预留；展开态内容 frame 128 / 116
  都还是会被底部裁到（时间刻度在小岛底边以下）。最后把内容 frame 收到 **96pt**、
  topInset 20、底部留 14pt（plotH 62）才真正留出时间刻度的位置。
- 锁屏 / 折叠态仍是原来的无轴迷你图

截图：`docs/sim-expanded-axes-probe.png`（378pt 宽、圆角 44 的模拟容器）。

### 1. 全时段分时：`trade_session` 默认 0 只给盘中（「历史没有」的根因）

`POST /v1/quote/intraday` 的请求体还有一个可选 `trade_session`：
`0`（默认）只返回盘中 09:30–16:00 的 390 点；`100` 才是全时段
（盘前、盘中、盘后、夜盘）。之前没传 → 夜盘时曲线只有旧的盘中数据，
无论怎么补点都补不出 20:00 到现在的「历史」。

- 文档：<https://open.longbridge.com/zh-CN/docs/api/get_intraday>
  （`/docs/quote/pull/intraday`；HTTP `POST /v1/quote/intraday`）
- 实测 `trade_session: 100`：返回从**美东 20:00** 到当前、每分钟一个点（02:45 ET 时 406 点），
  **连续无空档**；`avg_price` 也在（全时段都有）。
- 同一个参数在 `/v1/quote/candlesticks` 也有（`trade_session: 100`）。
- 修正时段：夜盘 **20:00–04:00 ET**（不是 21:00–04:00），**没有** 20:00–21:00 维护窗口；
  20:00→20:00 连续 24 小时。`MarketCalendar` / `ChartAxis` 都已按这个改
  （`ChartAxis` 总长 1440，段起点 0/480/810/1200）。
- 分时统一走 HTTP、约 45 秒刷一次。WS cmd 18 即使带 `trade_session=100`，实测返回的
  是**上一个完整交易日 04:00–20:00** 的 960 点（不含当前夜盘），会把 HTTP 拿到的
  20:00→当前 的曲线覆盖回旧数据 → 所以不再用 WS 拉分时。
- 顺带修正：protobuf `Line.avg_price = 5`（不是 4，4 是 turnover）；
  旧解析把成交额当均价 → 详情页均价线会把 Y 轴拉爆。

另外：夜盘实时价在 REST `/v1/quote/quotes` 的 `over_night_quote`，WS 订阅（cmd 6 → push 101）
的推送里**没有夜盘**（实测只有 trade_session=2 盘后、从不出现 3 夜盘）。所以
`parseQuoteJSON` 按时间戳比较各时段取最新的，夜盘价靠 REST 轮询（按用户刷新间隔，默认 15s）；
WS 推送若比缓存时段旧则整条丢弃，避免被盘后价覆盖回去。

### 1.1 逐笔明细（右侧列表）

`POST /v1/quote/trades`，body `{ symbol, count }`（count 必填，≤1000），返回近 count 笔成交，
含 `price / volume / timestamp / direction(0 neutral,1 down,2 up) / trade_session / trade_type`，
全时段（盘前/盘中/盘后/夜盘）都有。文档：
<https://open.longbridge.com/zh-CN/docs/api/list_trades>。
`QuoteDetailView` 的图表右边按「时间(北京) / 价格(3位小数) / 量+方向箭头」显示最新 16 笔，
详情页打开期间每 5 秒刷一次；方向 2 红(涨) / 1 绿(跌) / 0 灰。

### 1. 灵动岛不出现的根因：payload 4KB 上限

`ActivityContent` 的 `ContentState` 序列化后**不得超过 4096 字节**，超了会抛：

```
ActivityPayloadError Code=0 "Payload maximum size exceeded." 4,319 B exceeded 4,096 B
```

而且失败是静默的 —— `Activity.request` 抛异常，灵动岛什么都不显示。实测体积：

| 分时点数 | payload | 结果 |
|---|---|---|
| 40 | 2655 B | ✅ |
| 60 | 3788 B | ✅ |
| 80 | 4923 B | ❌ 超限 |
| 120 | 7124 B | ❌ 超限 |

对策：
- 独立出 `IslandQuote`（短字段名 `s/l/p/o/h/lo/v/t/se/sr`），只装显示必需字段
- `IntradayPoint` 用「相对基准日的分钟偏移 Int16」代替 `Date`
- `LiveActivityManager.fitPayload` 按真实 JSON 体积逐级降采样（240→120→80→60→40→30→20→12→0），保证永不超限

### 2. WS 响应可能 gzip 压缩，不解压会静默丢数据

包头 bit5 是 gzip 标志。实测 `cmd 18`（分时）的响应体 gzip=1，不解压 protobuf 解析结果是**空**——
表现为「连上了但拿不到数据」。`Core/Gzip.swift` 用系统 Compression 框架解压
（注意 `COMPRESSION_ZLIB` 在这个 API 里指 RFC1951 raw deflate，即 gzip 去掉头尾后的载荷）。

### 3. 分时曲线画不出来：X 轴映射的坑

最终方案（`ChartAxis` + `ChartSeries`）：`IntradayPoint` 存「北京时区当日分钟数」，
画图时直接换算成美东钟点，再映射到 24 小时交易轴（0 = 20:00 ET）。
踩过的坑：

- **不能**用「北京日 0 点 + minuteOffset」重建 Date 再问它是哪个时段：美股盘中跨北京
  午夜（22:30–05:00），重建出的日期会差一天，不同时刻被折到同一个 x 上 ——
  曲线成一条竖线，甚或整个画不出来（截图里就是「只剩坐标轴」）
- 同一分钟可能有多个点 → `ForEach(id: \.pos)` 撞 id，同样画不出来。
  现在 `ChartSeries` 按坐标去重，同坐标后到的覆盖前一个
- X 轴按「有数据的时段」收窄：只有盘中数据 → 810...1200（整张图是盘中走势）；
  有夜盘/盘前等前面的时段 → 从最早那段开始（全时段数据 → 0...1200 / 1440）
- 详情页必须共用同一套 `ChartSeries`（之前它自己用旧 Date 重建，也不跟实时价更新）
- 详情页画两条线（价格 + 均价）必须给 `LineMark` 显式 `series:`，否则 Swift Charts
  会把两组点当成同一条折线来回连（看起来像多画了线）

> 之前以为「延伸时段没有历史分时」而写的 `SessionSampler` 已经删掉 ——
> `trade_session=100` 直接给了全时段历史（见上面「1」）。

### 3.1 灵动岛小图看着「对不上」的三个原因

- **横向比例**：小图原来按点的 index 均匀铺满整张图；App 主卡片用的是真实交易轴
  （0 = 20:00 ET，数据到当前就停，右边留空）。同一份数据横比不同 → 形状看着不一样。
  现在 `IntradayChart` 也用 `ChartAxis.axisPosition(beijingMinute:)` +
  `ChartAxis.visibleRange(now:)`，和主卡片同一个 X 坐标系。
- **只有 40 个点**：4KB payload 预算下，240 点的全时段序列只能塞 40 点，细节被抹平。
  现在 `IntradayPoint` 用短 CodingKeys（`p/m/s`），并且给小图的数据把 `avgPrice` 清零
  （小图不画均价线）→ 同样预算能放 120 点（实测 3660B）。
- **末端不是最新价**：曲线末尾原来只到上一次 HTTP 分时的点（最多 45 秒前）。
  现在 `AppModel.activityIntraday` 在推送前用 `quote.last` 补上末端点
  （同 App 内 `ChartSeries` 的做法）；`IntradayChart` 的 Y 轴也把 quote 的 high/low 纳入。
- 顺带：夜盘时涨跌% 和虚线基准用的是 `sessionRef`（如 137.77），不是 root 的
  `prev_close`（123.28）。**延伸时段把 UI 的「昨收」改成「基准」并显示 changeBase**，
  这样涨跌幅 / 虚线 / 基准三个数字就一致了。

### 4. WS 推送的 field 15 不是昨收

长桥 WS 行情推送（cmd 101）里 `field 15` 是**当前交易时段**的参考价 —— 盘后时段它等于盘中收盘价，
不是真昨收。真昨收只有 REST 的 `prev_close` 权威。延伸时段的涨跌幅应当相对**该时段自己的参考价**
计算（`QuoteSnapshot.sessionRef`），而不是相对昨收。

### 5. 长桥二进制协议要自己实现

没有 Swift SDK。协议是 BigEndian + protobuf：

```
包头 1 字节: type(4) | verify(1) | gzip(1) | reserve(2)
  request  = 1 → cmd(1) + req_id(4) + timeout(2) + body_len(3) + body
  response = 2 → cmd(1) + req_id(4) + status(1) + body_len(3) + body
  push     = 3 → cmd(1) + body_len(3) + body
```

连接流程：`wss://openapi-quote.longbridge.cn?version=1&codec=1&platform=9`
→ auth(cmd 2) → subscribe(cmd 6) → 收 push 101。
分时走 HTTP（`trade_session=100`）；WS cmd 18 虽存在，但全时段返回的是上一交易日数据（见「1」），已不再使用。

`Core/Protobuf.swift` 是手写的极简 protobuf 编解码器，不引第三方依赖。

### 4. 增量推送要合并

推送只带变化字段（`only the fields that have changed will be filled`），必须与缓存合并，否则 open/high/low 会变成 0。

### 6. 第二天突然不更新：`expires_in` 比 JWT exp 短

OAuth 响应里的 `expires_in` 是 24h，而 JWT 的 `exp` 还有 14 天。旧代码只信
`expiresAt = Date() + expires_in`；第二天一到就 `isExpired` → 设备流没有 refresh_token
→ 直接抛 `notLoggedIn` → 行情停更，曲线也不动了。
现在 `LBCredentials.isExpired` 用 JWT 的 `exp`（解不出来才回退 expiresAt）。

## 目录结构

```
App/
  LongbridgeIslandApp.swift   入口
  AppModel.swift              状态中枢：REST + WS + 灵动岛编排
  ContentView.swift           主界面
  MainQuoteCard.swift         主标的卡片（分时曲线）
  QuoteDetailView.swift       标的详情（大图 + 均价线 + 右侧逐笔明细）
  LoginView.swift             Device Flow 登录
Core/
  LongbridgeClient.swift      OAuth + REST + WebSocket + 协议实现
  Protobuf.swift              极简 protobuf 编解码
  LBConfig.swift              端点与 client_id
  QuoteSnapshot.swift         完整行情快照 + IntradayPoint
  IslandQuote.swift           灵动岛用的紧凑快照（控 payload 体积）
  LiveActivityManager.swift   灵动岛生命周期 + payload 裁剪
  CredentialStore.swift       Keychain 存储
  WatchlistStore.swift        自选列表
  ChartAxis.swift             交易轴坐标 / 时段标签
  ChartSeries.swift           单日曲线合成（全时段 API 分时 + 实时价，去重 + 收窄 X 轴）
  TradeTick.swift             逐笔成交模型
  MarketCalendar.swift        23×5 交易时段日历（夜盘 20:00–04:00 ET 起）
  BackgroundKeepAlive.swift   后台静音保活
Shared/
  StockWatchAttributes.swift  ActivityAttributes 定义
Widget/
  StockLiveActivityWidget.swift  灵动岛 / 锁屏布局 + 分时曲线绘制
```

## 已知限制

### 无法绕过的平台限制
- **免费 Apple 账号签名 7 天**，到期需重签
- **无 APNs 推送能力**：免费账号的 profile 没有 `aps-environment` entitlement
  （`security cms -D` 已核实），灵动岛只能靠 App 在后台继续 update()
- **灵动岛重绘时机由系统决定**：`update()` 只是把新状态交给 Widget 建快照，
  何时重绘、以及累计更新预算都由 ActivityKit/WidgetKit 控制，App 侧查不到也控制不了
- **灵动岛最多展示 3 只标的**（4KB payload 上限 + 布局限制）

### 数据源限制（已实测确认）
- **WS 分时（cmd 18）的 `trade_session=100` 给的是上一完整交易日**：960 点、04:00–20:00，
  不含当前夜盘；所以分时只走 HTTP（`trade_session=100`，每 45 秒一次）
- **夜盘不走 WS 推送**：实测订阅 70 秒只收到 `trade_session=2`（盘后），
  从不出现 `3`（夜盘）。夜盘价只能靠 REST 轮询（按用户刷新间隔，默认 15 秒）
- **逐笔只给最近 ≤1000 笔**，不能翻历史全部成交

### 代码层面的已知缺陷
- **回前台不重建灵动岛**（有意为之）：为避免换 id 产生孤儿实例，
  `handleScenePhase(.active)` 只补数据不重建。若实例已被系统杀死，
  要靠轮询里的 `needsRestart` 逻辑重建
- **休市仍保持静音保活**：休市时已经不再轮询，但音频会话还在（否则会被挂起，
  下一个时段开盘就接不上）。想彻底省电可关「后台持续刷新」/ 关灵动岛

已修（上一版遗留）：`QuoteDetailView` 未接全时段数据；`keepAliveEnabled` 未持久化；
延伸时段 high/low 误用盘中值（现在 `parseQuoteJSON` 读 `pre/post/overnight_quote`
自己的 high/low）。

已修（2026-12-18 晚）：全时段分时（`trade_session=100` + 20:00 ET 时段表）、
详情页右侧逐笔明细、WS `Line.avg_price` 字段号 5。


## 免责声明

本项目与长桥证券（Longbridge）官方无关，只是一个调用长桥 OpenAPI 的个人开源客户端。
行情数据仅供参考，不构成任何投资建议；据此交易的风险由使用者自行承担。
使用前请确认你拥有长桥 OpenAPI 行情权限，并遵守长桥 OpenAPI 的使用条款与频率限制。
本项目不包含任何 API 密钥 / 账号凭据。

## 许可

[MIT](LICENSE)
