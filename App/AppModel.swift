import SwiftUI
import ActivityKit

/// 应用状态中枢：串起长桥客户端、自选列表、灵动岛三块
@MainActor
final class AppModel: ObservableObject {
    @Published var quotes: [String: QuoteSnapshot] = [:]
    @Published var intraday: [String: [IntradayPoint]] = [:]
    @Published var showingLogin = false
    @Published var toast: String?
    @Published var liveActivityOn = false
    @Published var bootstrapping = true
    /// 用户是否想要灵动岛（持久化）。远程 launch 时如果碰巧系统还不允许
    /// Activity.request（"Target is not foreground"），回前台要能自动补起。
    @Published var liveActivityWanted = true

    let client = LongbridgeClient()
    let watchlist = WatchlistStore()

    private var lastActivityPush: Date = .distantPast
    private var lastPushedSignature = ""
    private var pollTask: Task<Void, Never>?
    /// 最近一次收到 **WS 推送** 的时间：用来判断推送是否真的还活着
    /// （REST 拉回来的不算，不然自己拉一次就会误以为 WS 正常）
    private var lastPushAt: Date = .distantPast
    private var lastIntradayFetchAt: [String: Date] = [:]
    private var lastRestartAttempt: Date = .distantPast
    private var inBackground = false

    /// 后台保活开关（默认开启：灵动岛的价值就在锁屏/切走时看）。
    /// 持久化 —— 之前用户关掉后重启 App 又恢复成开启。
    @Published var keepAliveEnabled: Bool {
        didSet { UserDefaults.standard.set(keepAliveEnabled, forKey: Self.keepAliveKey) }
    }

    init() {
        let saved = UserDefaults.standard.double(forKey: Self.intervalKey)
        islandUpdateInterval = saved > 0 ? saved : 15
        keepAliveEnabled = UserDefaults.standard.object(forKey: Self.keepAliveKey) as? Bool ?? true
        liveActivityWanted = UserDefaults.standard.object(forKey: Self.liveActivityWantedKey) as? Bool ?? true

        client.onQuote = { [weak self] snapshot in
            guard let self else { return }
            self.quotes[snapshot.symbol] = snapshot
            self.pushToLiveActivity()
        }
        client.onQuotePush = { [weak self] in
            self?.lastPushAt = Date()
        }
        // 保活彻底失效时：结束灵动岛并提示。
        // 宁可明确告诉用户「已中断」，也不要留一个停住的假数据让人以为还能看。
        BackgroundKeepAlive.shared.onUnrecoverable = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                IslandLog.error("保活失效，结束灵动岛以免显示过期数据")
                self.stopLiveActivity()
                self.toast = "后台刷新被 iOS 中断，请回到 App 重开灵动岛"
            }
        }
    }

    /// 灵动岛展示的主标的 —— 永远是自选列表第一行。
    /// 用户可通过「编辑」拖动排序来改变它。
    var primarySymbol: String? { watchlist.symbols.first }

    var primaryQuote: QuoteSnapshot? {
        primarySymbol.flatMap { quotes[$0] }
    }

    /// 灵动岛能展示的标的数上限（受 4KB payload 与布局限制）
    static let islandMaxSymbols = 3

    /// 灵动岛展示用的有序快照（第一只即主标的）。
    /// 与 LiveActivityManager.fitPayload 保持一致，最多 3 只，
    /// 避免日志/UI 说「4 只」而灵动岛只画 3 只。
    var orderedQuotes: [QuoteSnapshot] {
        watchlist.symbols
            .prefix(Self.islandMaxSymbols)
            .compactMap { quotes[$0] }
    }

    /// 主标的的当日分时
    var mainIntraday: [IntradayPoint] {
        guard let s = primarySymbol else { return [] }
        return intraday[s] ?? []
    }

    /// 给 Live Activity 的曲线：和 App 内 ChartSeries 保持一致，**末尾补上最新价**。
    /// 否则灵动岛曲线末端会停在上一次 HTTP 分时（最多 45 秒前）的点，
    /// 看起来跟大字价格对不上。
    var activityIntraday: [IntradayPoint] {
        var pts = mainIntraday
        guard let q = primaryQuote, q.last > 0 else { return pts }
        let live = IntradayPoint(price: q.last, timestamp: q.timestamp,
                                 avgPrice: 0, session: q.session)
        if let last = pts.last, last.minuteOffset == live.minuteOffset {
            pts[pts.count - 1] = live
        } else {
            pts.append(live)
        }
        return pts
    }

    var isConnected: Bool { client.isConnected }
    var isLoggedIn: Bool { client.isLoggedIn }

    // MARK: - 启动流程

    /// SwiftUI 的 `.task` 会在 App 回前台时再次触发 bootstrap。
    /// 之前重入会再跑一遍 startWatching → reuseExisting（Activity.activities
    /// 在场景切换的瞬间可能为空 → 返回 false）→ startLiveActivity →
    /// endAll + 新建 activity。长按灵动岛会触发 inactive→active 场景变化，
    /// 正好踩中这个重建：灵动岛换了一个新 id，屏幕上的那个就停在旧价。
    private var hasStartedWatching = false

    func bootstrap() async {
        defer { bootstrapping = false }
        guard client.isLoggedIn else {
            showingLogin = true
            return
        }
        if hasStartedWatching {
            IslandLog.info("bootstrap 重入 → 只补数据，不重复 startWatching")
            await refreshSnapshot()
            await refreshIntraday(force: true)
            pushToLiveActivity(force: true)
            return
        }
        await startWatching()
    }

    func startWatching() async {
        guard client.isLoggedIn else {
            showingLogin = true
            return
        }
        hasStartedWatching = true

        // 1) REST 先拿快照 + 分时，界面立刻有数
        await refreshSnapshot()
        await refreshIntraday(force: true)

        // 2) 挂 WS 实时推送（盘中/盘后走推送；夜盘不走 WS，靠 4) 轮询）
        lastPushAt = .distantPast
        client.subscribe(symbols: watchlist.symbols)

        // 3) 等 auth 完成 → 开灵动岛。
        //    若系统里已有存活实例，就复用它而不是重建 ——
        //    重建会换 id，屏幕上那个立刻变孤儿、永远不刷新。
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if liveActivityWanted, !orderedQuotes.isEmpty {
            if LiveActivityManager.shared.reuseExisting() {
                IslandLog.info("复用已有灵动岛实例（避免重建换 id）")
                await MainActor.run { self.liveActivityOn = true }
                pushToLiveActivity(force: true)
            } else {
                await startLiveActivity()
            }
        }

        // 4) 轮询调度：盘中/盘后有 WS 时只低频兜底，夜盘/盘前按用户节奏轮询，
        //    休市/维护不请求。
        startPolling()
    }

    /// App 生命周期变化时调用。
    /// 灵动岛不刷新的头号原因是 App 进后台被挂起、轮询停了 ——
    /// 所以进后台时启动静音保活，回前台时停掉省电。
    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            inBackground = true
            IslandLog.info("进入后台 (保活=\(keepAliveEnabled) 灵动岛=\(liveActivityOn))")
            guard keepAliveEnabled, liveActivityOn else { return }
            BackgroundKeepAlive.shared.start()
        case .active:
            inBackground = false
            IslandLog.info("回到前台")
            BackgroundKeepAlive.shared.stop()
            // 回前台只补数据，**绝不重建 Activity**：
            // 重建会生成新 id，屏幕上那个（用户正在看的）就变成孤儿永远不动了。
            Task {
                await refreshSnapshot()
                await refreshIntraday(force: true)
                pushToLiveActivity(force: true)
                // 之前 startLiveActivity 可能因为 "Target is not foreground" 失败
                // （比如远程 launch / 锁屏时）→ 回前台补一次
                if liveActivityWanted, !liveActivityOn {
                    IslandLog.info("回前台：灵动岛未在运行但用户想开 → 重试启动")
                    await startLiveActivity()
                }
            }
        default:
            if phase == .inactive { IslandLog.info("场景 inactive") }
        }
    }

    // MARK: - 轮询调度（省电核心）

    /// 下一轮轮询前要睡多久。
    ///
    /// 之前是写死的 5 秒一轮、24 小时不停：每轮 1 次报价 + 1 次 390 点的分时，
    /// 也就是每天 ~17,000 次 HTTP，外加每轮一次整份采样 JSON 落盘。
    /// 现在的策略：
    ///  - 休市/维护：**不请求**，睡到下一个时段切换（最多 30 分钟醒一次兜底）
    ///  - 盘中/盘后且 WS 推送正常：REST 只每 60 秒兜一次底（推送是主通道）
    ///  - 夜盘/盘前（WS 不推送）或 WS 断了：按用户选的刷新间隔轮询
    private func nextPollDelay() -> Double {
        let now = Date()
        let phase = MarketCalendar.phase(at: now)
        if !phase.isTrading {
            if phase == .weekend {
                // 周末很长，别每 30 分钟空醒一次
                return 6 * 3600
            }
            if let next = MarketCalendar.nextTransition(from: now) {
                return max(5, min(next.at.timeIntervalSince(now) + 1, 30 * 60))
            }
            return 30 * 60
        }

        let base = max(3, islandUpdateInterval)
        if phase == .regular || phase == .postMarket,
           client.isConnected,
           now.timeIntervalSince(lastPushAt) < base * 3 {
            return 60
        }
        return base
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = self.nextPollDelay()
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self.pollOnce()
            }
        }
    }

    private func pollOnce() async {
        let phase = MarketCalendar.phase()
        if phase.isTrading {
            IslandLog.info("轮询 tick phase=\(phase.rawValue) ws=\(client.isConnected)")
            await refreshSnapshot()
            await refreshIntraday()
            // 分时刷新也可能让内容变（曲线长了/均价变了）→ 由签名判断要不要 update
            pushToLiveActivity()
        }

        // 实例失效（update 报错/被系统回收）→ 重建灵动岛，别让它死在旧价上
        if LiveActivityManager.shared.needsRestart {
            if liveActivityOn, Date().timeIntervalSince(lastRestartAttempt) >= 30 {
                lastRestartAttempt = Date()
                IslandLog.info("检测到实例失效，重建灵动岛")
                await startLiveActivity()
            }
        } else if liveActivityOn, !LiveActivityManager.shared.isRunning {
            LiveActivityManager.shared.markNeedsRestart()
        }

        // 保活可能被中断（长按灵动岛/来电）→ 确保仍在跑
        if keepAliveEnabled, liveActivityOn, inBackground {
            BackgroundKeepAlive.shared.restartIfNeeded()
        }
    }

    /// 灵动岛界面推送间隔（秒）—— 用户可配置。
    ///
    /// 依据 Apple 文档：`update()` 只是把新状态交给 Widget 构建新的界面快照，
    /// **何时重绘由 ActivityKit/WidgetKit 决定，App 侧既查不到也控制不了**。
    /// 所以这个值是「提交节奏」，不是屏幕刷新节奏。
    /// 推得越密：越接近实时，但耗电与系统限流风险上升。
    @Published var islandUpdateInterval: Double {
        didSet {
            UserDefaults.standard.set(islandUpdateInterval, forKey: Self.intervalKey)
        }
    }

    private static let intervalKey = "island.updateInterval"
    private static let keepAliveKey = "island.keepAlive"
    private static let liveActivityWantedKey = "island.liveActivityWanted"

    /// 可选的推送间隔档位
    static let intervalChoices: [(label: String, seconds: Double)] = [
        ("3 秒（最快，最耗电）", 3),
        ("5 秒", 5),
        ("10 秒", 10),
        ("15 秒（推荐）", 15),
        ("30 秒", 30),
        ("60 秒（最省电）", 60),
    ]

    /// 修改推送频率。改完立即生效：重置节流计时器并立刻推一次，
    /// 否则用户从 60 秒调到 3 秒还要干等一分钟才看到变化。
    func setUpdateInterval(_ seconds: Double) {
        guard seconds > 0 else { return }
        islandUpdateInterval = seconds
        lastActivityPush = .distantPast
        IslandLog.info("推送频率已改为 \(Int(seconds)) 秒")
        if liveActivityOn {
            Task {
                await refreshSnapshot()
                await refreshIntraday(force: true)
                pushToLiveActivity(force: true)
            }
        }
    }

    /// 后台持续刷新开关（持久化 + 即时生效）
    func setKeepAliveEnabled(_ on: Bool) {
        keepAliveEnabled = on
        if !on {
            BackgroundKeepAlive.shared.stop()
        } else if inBackground, liveActivityOn {
            BackgroundKeepAlive.shared.start()
        }
    }

    /// 拉 REST 快照并与 WS 缓存合并（mergeRest 负责防止旧时段覆盖新时段）
    private func refreshSnapshot() async {
        guard client.isLoggedIn else { return }
        if let list = try? await client.fetchQuotes(symbols: watchlist.symbols) {
            for snap in list {
                client.mergeRest(snap)
            }
        }
    }

    /// 刷新某个标的的当日曲线。
    ///
    /// 之前每次轮询 tick（5 秒）都拉一次 390 点的分时：一天 1.7 万次。
    /// 现在 trade_session=100 的全时段分时每分钟都会长一点 → 45 秒刷一次。
    func refreshIntraday(symbol: String? = nil, force: Bool = false) async {
        guard let sym = symbol ?? primarySymbol else { return }
        let now = Date()
        let phase = MarketCalendar.phase(at: now)
        if !force, !phase.isTrading { return }
        // trade_session=100 后全时段分时每分钟都会长一点，统一 45 秒刷一次。
        // （45 秒 < 盘中兜底轮询的 60 秒，免得每轮都差几十毫秒而跳过、变成 120 秒才拉一次）
        let minGap: TimeInterval = 45
        if !force, let last = lastIntradayFetchAt[sym], now.timeIntervalSince(last) < minGap {
            return
        }
        lastIntradayFetchAt[sym] = now
        if let points = try? await client.fetchIntraday(symbol: sym),
           !points.isEmpty {
            IslandLog.info("HTTP 分时 \(sym) 点数=\(points.count) 首=\(points.first?.minuteOffset ?? -1) 尾=\(points.last?.minuteOffset ?? -1)")
            intraday[sym] = points.downsample(to: 240)
            pushToLiveActivity()
        }
    }

    // MARK: - 灵动岛

    func startLiveActivity() async {
        guard !orderedQuotes.isEmpty else {
            toast = "还没有行情数据，先添加标的"
            return
        }
        guard LiveActivityManager.shared.isSupported else {
            toast = "此设备未开启实时活动（设置→长桥岛→实时活动）"
            return
        }

        lastRestartAttempt = Date()
        await LiveActivityManager.shared.start(
            title: "长桥实时行情",
            quotes: orderedQuotes,
            intraday: activityIntraday,
            connected: client.isConnected
        )
        liveActivityOn = LiveActivityManager.shared.isRunning
        if liveActivityOn {
            liveActivityWanted = true
            // 刚 start 的内容就是当前内容，别马上再 update 一遍
            lastActivityPush = Date()
            lastPushedSignature = Self.signature(
                quotes: orderedQuotes,
                intraday: activityIntraday,
                connected: client.isConnected
            )
        }
        ActivityDiagnostics.dumpAll("启动后")
        if !liveActivityOn {
            toast = LiveActivityManager.shared.lastError ?? "灵动岛启动失败，请检查系统设置"
        }
    }

    func stopLiveActivity() {
        Task { await LiveActivityManager.shared.endAll() }
        liveActivityOn = false
        liveActivityWanted = false
    }

    /// 灵动岛内容的指纹：**不含**时间戳（时间戳每次都变，不能当"内容变了"）。
    private static func signature(quotes: [QuoteSnapshot],
                                  intraday: [IntradayPoint],
                                  connected: Bool) -> String {
        var s = connected ? "c1|" : "c0|"
        for q in quotes {
            s += "\(q.symbol),\(q.last),\(q.session),\(q.sessionRef),\(q.open),\(q.high),\(q.low),\(q.prevClose);"
        }
        s += "|p\(intraday.count)"
        if let f = intraday.first { s += ",\(f.minuteOffset),\(f.price)" }
        if let l = intraday.last { s += ",\(l.minuteOffset),\(l.price)" }
        var h = Hasher()
        for p in intraday {
            h.combine(p.minuteOffset)
            h.combine(p.price)
        }
        s += "|\(h.finalize())"
        return s
    }

    /// 推送节流（按内容 + 最小间隔）。
    ///
    /// 旧版每 15 秒 `force: true` 硬推一次，价格没变、时间也没人看它也推：
    /// 既耗电，又把 ActivityKit 的更新预算烧光（之后 update 成功但界面不再刷新）。
    /// 现在：
    ///  - 内容指纹没变 → 不 update（Widget 里的 `Text(date, style: .relative)` 会自己走字）
    ///  - 内容变了 → 至少间隔 `islandUpdateInterval` 才推
    ///  - force 只用于用户主动改频率/切标的等场景
    private func pushToLiveActivity(force: Bool = false) {
        guard liveActivityOn else { return }
        let now = Date()
        let quotes = orderedQuotes
        let points = activityIntraday
        let signature = Self.signature(quotes: quotes, intraday: points, connected: client.isConnected)

        if force {
            guard now.timeIntervalSince(lastActivityPush) >= 1 else { return }
        } else {
            guard signature != lastPushedSignature else { return }
            guard now.timeIntervalSince(lastActivityPush) >= max(3, islandUpdateInterval) else { return }
        }

        lastActivityPush = now
        lastPushedSignature = signature
        LiveActivityManager.shared.update(
            quotes: quotes,
            intraday: points,
            connected: client.isConnected
        )
    }

    // MARK: - 自选管理

    func addSymbol(_ raw: String) {
        guard watchlist.add(raw) else {
            toast = "无法添加：代码无效或已存在（最多 5 只）"
            return
        }
        Task { await restartSubscription() }
    }

    func removeSymbol(_ symbol: String) {
        watchlist.remove(symbol)
        quotes.removeValue(forKey: symbol)
        intraday.removeValue(forKey: symbol)
        lastIntradayFetchAt.removeValue(forKey: symbol)
        Task { await restartSubscription() }
    }

    /// 拖动排序：第一行决定灵动岛显示哪只，所以排序后要立刻刷新曲线和灵动岛
    func moveSymbol(from source: IndexSet, to destination: Int) {
        watchlist.move(from: source, to: destination)
        Task {
            await refreshIntraday(force: true)
            pushToLiveActivity(force: true)
        }
    }

    func restartSubscription() async {
        guard client.isLoggedIn else { return }
        client.disconnect()
        lastPushAt = .distantPast
        await refreshSnapshot()
        client.subscribe(symbols: watchlist.symbols)
        try? await Task.sleep(nanoseconds: 900_000_000)
        await refreshIntraday(force: true)
        pushToLiveActivity(force: true)
    }

    func login() async {
        showingLogin = false
        await startWatching()
    }

    func logout() {
        hasStartedWatching = false
        stopLiveActivity()
        pollTask?.cancel()
        client.logout()
        quotes.removeAll()
        intraday.removeAll()
        lastIntradayFetchAt.removeAll()
        showingLogin = true
    }
}

/// 档位显示文案
func intervalLabel(_ seconds: Double) -> String {
    if seconds < 60 { return "\(Int(seconds)) 秒" }
    return "\(Int(seconds / 60)) 分钟"
}
