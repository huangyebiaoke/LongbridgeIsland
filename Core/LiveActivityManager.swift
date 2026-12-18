import Foundation
import ActivityKit

/// 管理灵动岛 Live Activity 的生命周期。
///
/// 三个必须守住的约束：
///  1. ContentState 序列化后必须 ≤ 4096 字节，否则 request 抛
///     "Payload maximum size exceeded"，灵动岛完全不出现。
///  2. 必须「可重入」：每次 start 前清掉所有残留实例。
///     旧的孤儿实例不再被持有、收不到 update，用户看到的可能正是它。
///  3. update 必须落在屏幕上那一个实例上。系统可能在某些情况下把
///     我们的实例丢弃（用户手动划掉、系统回收），所以要能从
///     Activity.activities 里重新认领，而不是死抱一个失效引用。
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    /// 状态包安全预算（字节）。超了就砍分时点数。
    private static let payloadBudget = 3800

    private var activity: Activity<StockWatchAttributes>?
    private var isStarting = false
    /// 串行化 update，避免并发请求被系统丢弃
    private var updateTask: Task<Void, Never>?
    private var lastUpdateAt: Date = .distantPast
    /// 实例失效后需重建
    private(set) var needsRestart = false
    /// 自上次成功 update 起累计的次数，用于诊断
    private(set) var updateCount = 0

    var isSupported: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    var isRunning: Bool { activity != nil || !Activity<StockWatchAttributes>.activities.isEmpty }
    var lastError: String?

    /// 由 AppModel 在发现「没有任何存活实例」时调用（例如被系统回收 / 用户划掉）。
    func markNeedsRestart() {
        needsRestart = true
    }

    /// 认领当前存活的实例。
    /// 优先返回自己持有的；若它已失效（被系统结束），回退到系统里还在的任意一个，
    /// 这样 update 不会打到空气里。
    private func claimActivity() -> Activity<StockWatchAttributes>? {
        if let a = activity,
           Activity<StockWatchAttributes>.activities.contains(where: { $0.id == a.id }) {
            return a
        }
        let alive = Activity<StockWatchAttributes>.activities
        if let first = alive.first {
            if activity != nil {
                IslandLog.info("持有的实例已失效，重新认领 id=\(first.id.prefix(12))")
            }
            activity = first
            return first
        }
        if activity != nil {
            IslandLog.error("灵动岛实例已不存在（被系统结束或被用户移除）")
        }
        activity = nil
        return nil
    }

    /// 复用系统里已存在的实例（若健康）。
    /// 重建 Activity 会生成新 id，用户正在看的那个立刻变孤儿、永远不刷新，
    /// 所以能复用就复用。返回 true 表示已认领到可用实例。
    @discardableResult
    func reuseExisting() -> Bool {
        let alive = Activity<StockWatchAttributes>.activities
        guard let first = alive.first else { return false }
        // 有多个残留（异常状态）→ 不冒险复用，交给 start 清理重建
        guard alive.count == 1 else {
            IslandLog.info("发现 \(alive.count) 个实例，不适合复用")
            return false
        }
        activity = first
        needsRestart = false
        let head = first.content.state.quotes.first
            .map { "\($0.ticker) \($0.priceText)" } ?? "-"
        IslandLog.info("复用来灵动岛实例 id=\(first.id.prefix(12)) 当前=\(head)")
        return true
    }

    /// 启动灵动岛。可重入：先清掉所有残留实例再建新的。
    func start(title: String, quotes: [QuoteSnapshot], intraday: [IntradayPoint], connected: Bool) async {
        guard isSupported, !quotes.isEmpty else { return }
        guard !isStarting else {
            IslandLog.info("start 被忽略：正在启动中")
            return
        }
        isStarting = true
        defer { isStarting = false }

        await endAll()

        let island = quotes.map(IslandQuote.init)
        let trimmed = fitPayload(quotes: island, intraday: intraday)

        let attrs = StockWatchAttributes(title: title)
        let state = StockWatchAttributes.ContentState(
            quotes: trimmed.quotes,
            intraday: trimmed.intraday,
            updatedAt: Date(),
            connected: connected
        )

        do {
            // staleDate 不能设太短：后台更新间隔可能被系统拉长，
            // 过短会让灵动岛被标记过期甚至隐藏，看起来就是「不刷新」。
            let content = ActivityContent(state: state,
                                          staleDate: Date().addingTimeInterval(600))
            let a = try Activity.request(attributes: attrs, content: content, pushType: nil)
            activity = a
            needsRestart = false
            lastError = nil
            let head = trimmed.quotes.first.map { "\($0.ticker) \($0.priceText)" } ?? "-"
            IslandLog.info("LiveActivity 已启动 id=\(a.id.prefix(12)) 主标的=\(head) "
                           + "只数=\(trimmed.quotes.count) 分时点=\(trimmed.intraday.count)")
        } catch {
            activity = nil
            lastError = error.localizedDescription
            IslandLog.error("LiveActivity 启动失败: \(error.localizedDescription)")
        }
    }

    func update(quotes: [QuoteSnapshot], intraday: [IntradayPoint], connected: Bool) {
        guard let target = claimActivity() else {
            IslandLog.error("update 被跳过：没有存活实例")
            // 之前这里只打日志不标记 → AppModel 永远不知道要重建，
            // 于是每 15 秒空转一次 "update 被跳过"，灵动岛再也不出现。
            needsRestart = true
            return
        }
        let island = quotes.map(IslandQuote.init)
        let trimmed = fitPayload(quotes: island, intraday: intraday)
        let state = StockWatchAttributes.ContentState(
            quotes: trimmed.quotes,
            intraday: trimmed.intraday,
            updatedAt: Date(),
            connected: connected
        )
        updateCount += 1
        let n = updateCount
        let head = trimmed.quotes.first.map { "\($0.ticker) \($0.priceText)" } ?? "-"
        let targetId = target.id

        // 必须串行 + 必须 await + 必须捕获错误。
        // 之前是 fire-and-forget，系统拒绝 update 时错误被完全吞掉，
        // 表现为「价格莫名其妙不刷新」。
        let previous = updateTask
        updateTask = Task { [weak self] in
            // 等上一次 update 完成，避免并发提交被判滥用
            await previous?.value

            // 系统限流时 update 会「成功返回但界面不刷新」，故设最小间隔
            guard let self else { return }
            let now = Date()
            if now.timeIntervalSince(self.lastUpdateAt) < 1.0 { return }
            self.lastUpdateAt = now

            let started = Date()
            IslandLog.info("update#\(n) 提交 \(head)")
            do {
                try await target.update(ActivityContent(
                    state: state,
                    staleDate: Date().addingTimeInterval(600)
                ))
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                IslandLog.info("update#\(n) ok id=\(targetId.prefix(12)) \(head) "
                               + "(\(trimmed.quotes.count) 只 / \(trimmed.intraday.count) 点) \(ms)ms")
                // 注意：不要用 activity.content 回读来验证。
                // 它是创建期的快照，不反映 update 后的新状态；
                // 真正何时重绘由 ActivityKit/WidgetKit 决定，App 侧无法查询。
            } catch {
                IslandLog.error("update#\(n) 失败 id=\(targetId.prefix(12)): "
                                + "\(error.localizedDescription)")
                // 实例可能已失效（长按/展开后系统回收等）→ 标记待重建
                self.activity = nil
                self.needsRestart = true
            }
        }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// 结束**所有**实例（不只是自己持有的那个）。
    func endAll() async {
        let all = Activity<StockWatchAttributes>.activities
        activity = nil
        guard !all.isEmpty else { return }
        IslandLog.info("清理 \(all.count) 个残留 LiveActivity 实例")
        for a in all {
            await a.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// 按真实 JSON 体积逐级裁剪分时点，直到落在预算内。
    /// 优先保留标的数量（左侧代码/右侧价格是核心诉求），再牺牲曲线精度。
    private func fitPayload(quotes: [IslandQuote], intraday: [IntradayPoint])
        -> (quotes: [IslandQuote], intraday: [IntradayPoint]) {

        let encoder = JSONEncoder()
        // 灵动岛最多显示 3 只，多的对渲染无用，直接截掉
        let capped = Array(quotes.prefix(3))

        // 灵动岛小图只画价格线，不需要均价。IntradayPoint 的 key 已经是短名
        // （p/m/s），avgPrice=0 时编码里不会再带 a —— 同样 4KB 能塞更多点。
        let compact = intraday.map {
            IntradayPoint(price: $0.price, minuteOffset: $0.minuteOffset,
                          avgPrice: 0, session: $0.session)
        }

        // 全时段分时（trade_session=100）之后一天最多 ~1440 点，按体积逐级试。
        // 之前只试 30/20/12 直接跳太狠，4KB 预算其实还能放更多点。
        for points in [compact, compact.downsample(to: 120), compact.downsample(to: 80),
                       compact.downsample(to: 60), compact.downsample(to: 40),
                       compact.downsample(to: 30), compact.downsample(to: 20),
                       compact.downsample(to: 12), []] {
            let probe = StockWatchAttributes.ContentState(
                quotes: capped, intraday: points, updatedAt: Date(), connected: true
            )
            if let data = try? encoder.encode(probe), data.count <= Self.payloadBudget {
                return (capped, points)
            }
        }
        return (capped, [])
    }
}
