# 小红书发布素材 · 长桥岛

## 配图

1. `cover-3x4.jpg`（封面，1080×1440，3:4）
2. `../screenshots/app-main.jpg`（App 主界面）
3. `../screenshots/quote-detail.jpg`（详情页：分时 + 逐笔明细）
4. `../screenshots/dynamic-island-compact.jpg`（灵动岛收起态）
5. `../screenshots/lock-screen.jpg`（锁屏实时活动）

> 建议按上面的顺序上传：封面 → 主界面 → 详情 → 灵动岛 → 锁屏。

## 标题（三选一，≤20 字）

- 自写了个美股盯盘 App，放上灵动岛了📈
- 把美股行情塞进灵动岛，盯盘太爽了
- 开源｜长桥岛：灵动岛看美股

## 正文

美股 23×5 之后，夜盘、盘前、盘后、盘中几乎 24 小时都在动。
以前想看一眼行情：解锁 → 点开券商 → 等加载 → 找分时。
上班通勤的时候，真的没这个耐心 🥲

于是我写了个 iOS App：长桥岛。
把长桥 OpenAPI 的实时行情，直接放上灵动岛和锁屏。

📱 能干嘛
• 灵动岛收起：代码 + 实时价，红涨绿跌
• 长按展开：当天全时段分时曲线（横轴北京时间、纵轴价格刻度）
• 夜盘→盘前→盘中→盘后，一条线看全，自动跟美东冬夏令时
• 锁屏实时活动：大字价格 + 分时，抬手就能看
• App 内：分时 + 均价线 + 右侧逐笔明细
• 自选多只，第一行钉到灵动岛，锁屏还能再看两只

🔧 踩过的坑（都是泪）
• 分时接口不传 trade_session=100 就只有盘中 390 点，夜盘「没有历史」
• 灵动岛 ContentState 上限 4KB，超了静默不显示 → 短字段 + 降采样
• 免费账号没有 APNs → 静音音频保活 + 轮询，长按后还得防音频中断
• 跨北京午夜画图、夏/冬令时、23×5 时段表… 全是坑

🧑‍💻 SwiftUI + ActivityKit + WidgetKit + Charts
手写 protobuf / WebSocket，无第三方依赖

📦 开源 MIT
GitHub 搜：huangyebiaoke/LongbridgeIsland
Release 里有编译好的 IPA（development 签名，想装得自己换 Team 编译，README 有步骤）

⚠️ 需要自己的长桥 OpenAPI 行情权限；免费签名 7 天要重签；
行情仅供参考，不构成投资建议。

觉得有用可以给个 Star ⭐ 评论区聊聊～

---

## 标签

#美股 #美股行情 #盯盘 #灵动岛 #iOS开发 #SwiftUI #开源项目 #独立开发 #程序员 #长桥证券 #实时活动 #股票 #苹果 #工具分享

## 评论区置顶（可选）

项目在 GitHub：huangyebiaoke/LongbridgeIsland
README 有截图和踩坑记录，Release v1.0.0 可以下载 IPA。
（外部链接放评论区，正文里只写 GitHub 搜索词，避免被平台限流）

## 发布小贴士

- 封面用 `cover-3x4.jpg`；图文顺序：封面 → 主界面 → 详情 → 灵动岛 → 锁屏
- 正文别直接贴 URL，用「GitHub 搜 LongbridgeIsland」，防限流
- 建议发布时间：工作日晚 20:00–22:00 或周末上午
- 合规：不要写收益承诺 / 荐股；正文里已带「不构成投资建议」
- 可用备用封面：`../screenshots/lock-screen.jpg`（锁屏 + 分时，视觉冲击强）
