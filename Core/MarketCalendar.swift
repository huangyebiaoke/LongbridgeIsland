import Foundation

/// 美股 23×5 交易时段日历。
///
/// 2026-12-06 起实施 23/5 制度。时段边界以 Longbridge「全时段」行情实测为准
/// （`trade_session=100` 的分时从美东 20:00 开始，1 分钟线连续无空档）：
///
/// | 时段 | 美东 | 北京（冬令时 UTC-5） | 北京（夏令时 UTC-4） |
/// |---|---|---|---|
/// | 夜盘 Overnight | 20:00–04:00 | 09:00–17:00 | 08:00–16:00 |
/// | 盘前 Pre | 04:00–09:30 | 17:00–22:30 | 16:00–21:30 |
/// | 常规 Regular | 09:30–16:00 | 22:30–05:00 | 21:30–04:00 |
/// | 盘后 Post | 16:00–20:00 | 05:00–09:00 | 04:00–08:00 |
/// | 周末休市 | 周五 20:00 – 周日 20:00 | | |
///
/// 关键修正（之前踩过的坑）：
/// - 夜盘是 **20:00** 开始，不是 21:00；全时段日内是连续的 24 小时，
///   **没有** 20:00–21:00 的维护窗口。
/// - 21:00–24:00 的夜盘成交归属**次一交易日**。
/// - 交易日历以美东时间为准，所以东八区视觉上是「昨晚 22:30 → 今天 05:00」。
enum MarketCalendar {

    /// 美东时区（自动跟随夏令时）
    static var eastern: TimeZone {
        TimeZone(identifier: "America/New_York") ?? TimeZone(secondsFromGMT: -5)!
    }

    /// 北京时间（东八区，无夏令时）
    static var beijing: TimeZone {
        TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8)!
    }

    /// 美东日历
    private static var eastCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = eastern
        return c
    }

    /// 对外暴露的美东日历
    static var eastCalendarPublic: Calendar { eastCalendar }

    /// 北京日历（图表 X 轴用它，避免跨日错位）
    static var beijingCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = beijing
        return c
    }

    // MARK: - 时段判定

    enum Phase: String {
        case overnight = "夜盘"
        case preMarket = "盘前"
        case regular = "盘中"
        case postMarket = "盘后"
        case weekend = "休市"

        /// 该时段是否有实时行情
        var isTrading: Bool {
            switch self {
            case .overnight, .preMarket, .regular, .postMarket: return true
            case .weekend: return false
            }
        }
    }

    /// 给定时刻处于哪个阶段（按美东时间判断）
    static func phase(at date: Date = Date()) -> Phase {
        let cal = eastCalendar
        let comps = cal.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = comps.weekday, let hour = comps.hour, let minute = comps.minute else {
            return .weekend
        }
        let mins = hour * 60 + minute

        // 周六整天休市
        if weekday == 7 { return .weekend }
        // 周日 20:00 之前休市
        if weekday == 1 && mins < 20 * 60 { return .weekend }
        // 周五 20:00 之后休市
        if weekday == 6 && mins >= 20 * 60 { return .weekend }

        // 夜盘 20:00–04:00（跨美东日界）
        if mins >= 20 * 60 || mins < 4 * 60 { return .overnight }
        // 盘前 04:00–09:30
        if mins < 9 * 60 + 30 { return .preMarket }
        // 常规 09:30–16:00
        if mins < 16 * 60 { return .regular }
        // 盘后 16:00–20:00
        return .postMarket
    }

    /// 是否处于交易中（含夜盘/盘前/盘后）
    static func isTrading(at date: Date = Date()) -> Bool {
        phase(at: date).isTrading
    }

    /// 某时刻对应的行情 trade_session 值（0 盘中 / 1 盘前 / 2 盘后 / 3 夜盘）。
    /// 给分时线打标签用（`IntradayPoint.session`）。
    static func tradeSession(at date: Date) -> TradeSession {
        switch phase(at: date) {
        case .overnight: return .overnight
        case .preMarket: return .pre
        case .regular: return .regular
        case .postMarket: return .post
        case .weekend: return .regular
        }
    }

    // MARK: - 显示辅助

    /// 把一个时刻格式化成「美东 HH:mm · 北京 HH:mm」
    static func dualTimeText(_ date: Date) -> String {
        formatter(for: eastern).string(from: date) + " ET · "
            + formatter(for: beijing).string(from: date) + " 北京"
    }

    /// 仅北京时间 HH:mm
    static func beijingText(_ date: Date) -> String {
        formatter(for: beijing).string(from: date)
    }

    /// 北京时间 HH:mm:ss（逐笔明细用）
    static func beijingClock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    private static var formatterCache: [String: DateFormatter] = [:]
    private static func formatter(for tz: TimeZone) -> DateFormatter {
        let key = tz.identifier
        if let f = formatterCache[key] { return f }
        let f = DateFormatter()
        f.timeZone = tz
        f.dateFormat = "HH:mm"
        formatterCache[key] = f
        return f
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = beijing
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// 距下一个「状态切换」（开/收盘、时段切换）还有多久，用于 UI/轮询调度。
    static func nextTransition(from date: Date = Date()) -> (phase: Phase, at: Date)? {
        var probe = date
        // 逐分钟向前找，最多找 25 小时（能覆盖任何交易时段内的下一次切换）
        let current = phase(at: date)
        for _ in 0..<(25 * 60) {
            probe = probe.addingTimeInterval(60)
            let p = phase(at: probe)
            if p != current {
                return (p, probe)
            }
        }
        return nil
    }
}
