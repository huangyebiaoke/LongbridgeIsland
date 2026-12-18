import Foundation

/// 与 Live Activity（灵动岛）共享的行情模型。
/// 只依赖 Foundation，便于在测试/命令行环境中复用。

/// 交易时段
enum TradeSession: Int, Codable {
    case regular = 0    // 盘中
    case pre = 1        // 盘前
    case post = 2       // 盘后
    case overnight = 3  // 夜盘

    var label: String {
        switch self {
        case .regular: return "盘中"
        case .pre: return "盘前"
        case .post: return "盘后"
        case .overnight: return "夜盘"
        }
    }

    /// 延伸时段（非盘中）
    var isExtended: Bool { self != .regular }
}

struct QuoteSnapshot: Codable, Hashable, Identifiable {
    var symbol: String        // 例如 TSLA.US
    var last: Double          // 当前时段最新价
    var prevClose: Double     // 昨收（盘中涨跌幅基准）
    var open: Double
    var high: Double
    var low: Double
    var volume: Int64
    var timestamp: Date
    var session: Int          // 见 TradeSession
    /// 当前时段自己的参考价（延伸时段用它算涨跌幅）
    var sessionRef: Double

    var id: String { symbol }

    /// 去掉市场后缀的短代码，灵动岛空间有限
    var ticker: String {
        symbol.split(separator: ".").first.map(String.init) ?? symbol
    }

    var tradeSession: TradeSession { TradeSession(rawValue: session) ?? .regular }

    /// 涨跌幅基准：盘中用昨收，延伸时段用该时段自己的参考价
    var changeBase: Double {
        if tradeSession != .regular, sessionRef > 0 { return sessionRef }
        return prevClose
    }

    var change: Double { last - changeBase }

    var changePct: Double {
        changeBase > 0 ? (last - changeBase) / changeBase * 100 : 0
    }

    var sessionLabel: String { tradeSession.label }

    var isUp: Bool { change > 0 }
    var isDown: Bool { change < 0 }

    var priceText: String { String(format: "%.2f", last) }

    var changeText: String {
        let sign = change > 0 ? "+" : ""
        return String(format: "%@%.2f%%", sign, changePct)
    }

    /// 带符号的绝对涨跌额
    var changeAmountText: String {
        let sign = change > 0 ? "+" : ""
        return String(format: "%@%.2f", sign, change)
    }

    static func empty(symbol: String) -> QuoteSnapshot {
        QuoteSnapshot(symbol: symbol, last: 0, prevClose: 0, open: 0, high: 0, low: 0,
                      volume: 0, timestamp: Date(), session: 0, sessionRef: 0)
    }
}

// MARK: - 当日分时曲线

/// 分时点。
/// 注意：Live Activity 的 ContentState 有 4096 字节硬上限，
/// 所以 timestamp 用相对「当日 0 点」的分钟数（Int16 足够）代替 Date。
struct IntradayPoint: Codable, Hashable, Identifiable {
    var price: Double
    /// 相对**北京时区**当日 0 点的分钟偏移。
    /// 用东八区做基准是因为图表 X 轴按北京时间展示，
    /// 美股跨夜时用美东日界会让曲线跨日错位。
    var minuteOffset: Int16
    var avgPrice: Double
    /// 所属时段（0 盘中 / 1 盘前 / 2 盘后 / 3 夜盘），用于分段着色
    var session: Int8

    var id: Int16 { minuteOffset }

    /// 进 Live Activity 的 ContentState 是 JSON 序列化后 4KB 上限的。
    /// 用短 key（p/m/a/s）能多塞好几个点 —— 从 40 点提到 120 点。
    private enum CodingKeys: String, CodingKey {
        case price = "p"
        case minuteOffset = "m"
        case avgPrice = "a"
        case session = "s"
    }

    /// 还原成绝对时间（仅用于展示，绘制 X 轴请用 minuteOffset）
    func date(on day: Date) -> Date {
        let start = Self.dayStart(for: day)
        return start.addingTimeInterval(TimeInterval(minuteOffset) * 60)
    }

    /// 计算「基准日 0 点」——固定用**北京时区**。
    /// 美股时段横跨北京时间的凌晨与深夜，用北京日界切片后，
    /// 同一交易日的夜盘(10:00~17:00)与盘中(22:30~05:00)会被分到相邻两天，
    /// 所以图表另有「交易时段轴」做归并（见 ChartAxis）。
    static func dayStart(for date: Date) -> Date {
        MarketCalendar.beijingCalendar.startOfDay(for: date)
    }

    init(price: Double, minuteOffset: Int16, avgPrice: Double, session: Int8 = 0) {
        self.price = price
        self.minuteOffset = minuteOffset
        self.avgPrice = avgPrice
        self.session = session
    }

    init(price: Double, timestamp: Date, avgPrice: Double, session: Int = 0) {
        let start = Self.dayStart(for: timestamp)
        let mins = Int(timestamp.timeIntervalSince(start) / 60)
        self.price = price
        self.minuteOffset = Int16(clamping: mins)
        self.avgPrice = avgPrice
        self.session = Int8(clamping: session)
    }

    var tradeSession: TradeSession { TradeSession(rawValue: Int(session)) ?? .regular }

    // MARK: - 更省字节的 Codable（Live Activity 4KB 上限）
    // 有 avgPrice 才编码 a；灵动岛小图只画价格线，compress 时会把它清零。

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(price, forKey: .price)
        try c.encode(minuteOffset, forKey: .minuteOffset)
        try c.encode(session, forKey: .session)
        if avgPrice > 0 { try c.encode(avgPrice, forKey: .avgPrice) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        price = try c.decode(Double.self, forKey: .price)
        minuteOffset = try c.decode(Int16.self, forKey: .minuteOffset)
        avgPrice = try c.decodeIfPresent(Double.self, forKey: .avgPrice) ?? 0
        session = try c.decodeIfPresent(Int8.self, forKey: .session) ?? 0
    }
}

// MARK: - 涨跌配色（含 SwiftUI 依赖，App 与 Widget 共用）

#if canImport(SwiftUI)
import SwiftUI

/// 中国市场习惯：红涨绿跌。
enum QuoteColor {
    static let up = Color(red: 1.0, green: 0.29, blue: 0.33)     // 红
    static let down = Color(red: 0.09, green: 0.79, blue: 0.42)  // 绿
    static let flat = Color(white: 0.72)

    static func forChange(_ change: Double) -> Color {
        if change > 0 { return up }
        if change < 0 { return down }
        return flat
    }
}

extension QuoteSnapshot {
    var tintColor: Color { QuoteColor.forChange(change) }
}

extension IslandQuote {
    var tintColor: Color { QuoteColor.forChange(change) }
}
#endif

extension Array where Element == IntradayPoint {
    /// 把延伸时段的实时价补成曲线末点（供图表使用）。
    ///
    /// 关键：不要再玩「分钟偏移顺延」——那套是基于钟表时间轴的旧方案。
    /// 现在图表用 ChartAxis 按美东时刻映射，所以只要把实时价作为一个
    /// 带真实时刻的点返回即可，位置由 axisPosition 算准。
    ///
    /// 返回 (轴位置, 价格)。若实时价对应的时段不在交易轴上（如维护窗口）则返回 nil。
    func liveAxisPoint(_ live: QuoteSnapshot) -> (pos: Double, price: Double)? {
        guard live.tradeSession.isExtended, live.last > 0 else { return nil }
        guard let pos = ChartAxis.axisPosition(for: live.timestamp) else { return nil }
        return (pos, live.last)
    }

    /// 降采样到指定点数（保首尾）。
    /// Live Activity 状态包只有 4KB，曲线点数控制在 40 以内比较安全。
    func downsample(to count: Int) -> [IntradayPoint] {
        guard self.count > count, count > 2 else { return self }
        let step = Double(self.count - 1) / Double(count - 1)
        var result: [IntradayPoint] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let idx = Int((Double(i) * step).rounded())
            result.append(self[Swift.min(idx, self.count - 1)])
        }
        return result
    }
}
