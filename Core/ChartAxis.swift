import Foundation

/// 图表 X 轴：23×5 交易日的时段分布。
///
/// 时段（美东，Longbridge 全时段行情实测）：
///   夜盘 20:00–04:00 (480 分钟) → 盘前 04:00–09:30 → 常规 09:30–16:00 → 盘后 16:00–20:00
/// 全天连续 24 小时，没有维护窗口；0 = 20:00 ET（交易日起点）。
///
/// 之前的错误假设：把夜盘当成 21:00 开始、20:00–21:00 留 1 小时维护。
/// 实际 `trade_session=100` 的分时从 20:00 就开始有成交，1 分钟线没有断档。
///
/// 重要设计约束：
/// 1. 只画单日。X 轴表示「当前交易日」从 20:00 ET 起的 24 小时；
///    显示范围随当前已开始的时段收缩。
/// 2. 四段之间画虚线分隔，刻度只在段起点放一个「时段名 + 北京时刻」。
/// 3. IntradayPoint 的 minuteOffset 是「北京时区当日分钟数」，直接换算，
///    不要重建 Date（跨北京午夜会差一天）。
enum ChartAxis {

    /// 一个交易时段在完整交易轴上的位置
    struct Segment {
        let phase: MarketCalendar.Phase
        let start: Double      // 起始分钟（0 = 夜盘开盘 20:00 ET）
        let length: Double     // 时长（分钟）
        var end: Double { start + length }
    }

    // 各时段真实时长（分钟），以美东时间为准
    private static let overnightLen = 8 * 60.0      // 20:00-04:00
    private static let preLen = 5.5 * 60.0          // 04:00-09:30
    private static let regularLen = 6.5 * 60.0      // 09:30-16:00
    private static let postLen = 4 * 60.0           // 16:00-20:00

    /// 完整交易轴总长 = 24 小时
    static var totalMinutes: Double {
        overnightLen + preLen + regularLen + postLen
    }

    /// 四个时段（顺序固定：夜盘→盘前→盘中→盘后）
    static var allSegments: [Segment] {
        var out: [Segment] = []
        var cursor = 0.0
        for (phase, len) in [(MarketCalendar.Phase.overnight, overnightLen),
                             (.preMarket, preLen),
                             (.regular, regularLen),
                             (.postMarket, postLen)] {
            out.append(Segment(phase: phase, start: cursor, length: len))
            cursor += len
        }
        return out
    }

    static var isDaylightSaving: Bool {
        MarketCalendar.eastern.isDaylightSavingTime(for: Date())
    }

    // MARK: - 可见范围（决定横轴显示哪几段）

    /// 当前已开始的时段范围（0 = 20:00 ET）。
    ///
    /// - 夜盘中 → 到夜盘结束（480）
    /// - 盘前中 → 到盘前结束（810）
    /// - 盘中   → 到常规结束（1200）
    /// - 盘后   → 全部（1440）
    /// - 周末 → 显示整天（上一交易日完整数据）
    static func visibleRange(now: Date = Date()) -> ClosedRange<Double> {
        switch MarketCalendar.phase(at: now) {
        case .overnight:
            return 0...allSegments[0].end
        case .preMarket:
            return 0...allSegments[1].end
        case .regular:
            return 0...allSegments[2].end
        case .postMarket:
            return 0...allSegments[3].end
        case .weekend:
            return 0...totalMinutes
        }
    }

    /// 可见的时段列表
    static func visibleSegments(now: Date = Date()) -> [Segment] {
        let upper = visibleRange(now: now).upperBound
        return allSegments.filter { $0.start < upper }
    }

    // MARK: - 坐标映射

    /// 时刻 → 交易轴位置（0 = 夜盘开盘 20:00 ET）。非交易时段返回 nil。
    static func axisPosition(for date: Date) -> Double? {
        guard MarketCalendar.phase(at: date).isTrading else { return nil }
        let cal = MarketCalendar.eastCalendarPublic
        let h = cal.component(.hour, from: date)
        let m = cal.component(.minute, from: date)
        return axisPosition(easternMinuteOfDay: h * 60 + m)
    }

    /// 美东当日分钟数 → 交易轴位置。20:00 是夜盘起点（0），20:00 之前是盘后。
    static func axisPosition(easternMinuteOfDay mins: Int) -> Double? {
        let m = ((mins % 1440) + 1440) % 1440
        switch m {
        case 20 * 60..<24 * 60:
            return Double(m - 20 * 60)
        case 0..<4 * 60:
            // 跨过午夜后接着数：0:00 → 240，4:00 → 480
            return Double(4 * 60 + m)
        case 4 * 60..<9 * 60 + 30:
            return overnightLen + Double(m - 4 * 60)
        case 9 * 60 + 30..<16 * 60:
            return overnightLen + preLen + Double(m - (9 * 60 + 30))
        case 16 * 60..<20 * 60:
            return overnightLen + preLen + regularLen + Double(m - 16 * 60)
        default:
            return nil
        }
    }

    /// IntradayPoint 的 minuteOffset 是「北京时区当日分钟数」。
    /// 直接按钟点换算，**不要**再用「北京日 0 点 + minuteOffset」重建 Date 去查表：
    /// 美股盘中跨北京午夜（22:30–05:00），重建出来的日期会差一天，
    /// 同一分钟会被折到同一个 x 上，曲线就成了一条竖线 / 干脆画不出来。
    ///
    /// - Parameters:
    ///   - minute: 北京时区当日分钟数（0..1439）
    ///   - daylightSaving: 这个交易日美东是否处于夏令时
    static func axisPosition(beijingMinute minute: Int, daylightSaving: Bool) -> Double? {
        // 北京 UTC+8，美东冬令时 UTC-5：差 13 小时；夏令时 UTC-4：差 12 小时。
        let diff = (daylightSaving ? 12 : 13) * 60
        return axisPosition(easternMinuteOfDay: minute - diff)
    }

    /// 交易轴位置所在的时段（左闭右开，末端 1440 归盘后）。
    static func segment(containing position: Double) -> Segment? {
        if let seg = allSegments.first(where: { position >= $0.start && position < $0.end }) {
            return seg
        }
        if abs(position - totalMinutes) < 0.001 { return allSegments.last }
        return nil
    }

    // MARK: - 刻度与分割线

    /// 北京时间钟点文案（pos 为交易轴分钟数）
    /// - Parameter daylightSaving: 用行情时间戳的 DST，不要用「现在」——
    ///   跨夏令时切换时两者可能不一致。
    static func beijingTime(forAxisPosition pos: Double,
                            daylightSaving: Bool = isDaylightSaving) -> String {
        // 0 = 20:00 ET：冬令时北京 09:00，夏令时北京 08:00
        let startHour = daylightSaving ? 8.0 : 9.0
        let total = startHour * 60 + pos
        let h = Int(total / 60) % 24
        let m = Int(total.truncatingRemainder(dividingBy: 60))
        return String(format: "%02d:%02d", h, m)
    }

    /// 每段起点一个标签（时段名 + 北京时间），最多 4 个，天然不重叠。
    /// 只有起点落在显示范围内的段才出标签 —— 收窄到「盘中」时不要在左侧
    /// 留一个已经被裁掉的夜盘刻度。
    static func segmentLabels(range: ClosedRange<Double>,
                              daylightSaving: Bool = isDaylightSaving)
        -> [(pos: Double, phase: String, time: String)] {
        allSegments
            .filter { $0.start >= range.lowerBound && $0.start < range.upperBound }
            .map { seg in
                (seg.start, seg.phase.rawValue,
                 beijingTime(forAxisPosition: seg.start, daylightSaving: daylightSaving))
            }
    }

    /// 段间虚线的位置（不含首个起点）
    static func dividers(range: ClosedRange<Double>) -> [Double] {
        allSegments
            .map(\.start)
            .filter { $0 > range.lowerBound && $0 < range.upperBound }
    }
}
