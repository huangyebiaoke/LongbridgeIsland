import Foundation

/// 一条可以交给 Swift Charts 的「单日价格曲线」。
///
/// 数据源：Longbridge `POST /v1/quote/intraday` + `trade_session: 100`
/// （全时段：盘前、盘中、盘后、夜盘）。实测返回从美东 20:00 到当前的
/// 每分钟一个点，包含平均价 avg_price。
///
/// 这里做三件事：按钟点换算交易轴坐标、同坐标去重、按有数据的时段收窄 X 轴。
enum ChartSeries {

    /// 一个绘图点。`id` 就是交易轴坐标，去重后唯一。
    struct Point: Identifiable, Equatable {
        let pos: Double
        let price: Double
        /// 接口给的均价（全时段都有）
        let avgPrice: Double?
        let session: Int

        var id: Double { pos }
    }

    struct Result: Equatable {
        let points: [Point]
        /// X 轴范围（交易轴分钟数，0 = 20:00 ET）
        let range: ClosedRange<Double>
        let daylightSaving: Bool

        static let empty = Result(points: [],
                                  range: 0...ChartAxis.totalMinutes,
                                  daylightSaving: false)
    }

    /// 把 API 全时段分时 + 实时价合成一条曲线。
    ///
    /// - `IntradayPoint.minuteOffset` 是北京时区当日分钟数，直接换算成交易轴坐标
    ///   （不要再重建 Date，跨北京午夜会差一天）。
    /// - 实时价总是最后一个点，与大字价格一致（同坐标覆盖旧点）。
    /// - 显示范围只覆盖真正有数据的时段：没数据的段不再留大片空白。
    static func build(quote: QuoteSnapshot, intraday: [IntradayPoint]) -> Result {
        let dst = MarketCalendar.eastern.isDaylightSavingTime(for: quote.timestamp)
        let limit = ChartAxis.visibleRange(now: quote.timestamp)
        var byPos: [Double: Point] = [:]

        func accept(_ x: Double) -> Bool {
            x >= limit.lowerBound && x <= limit.upperBound
        }

        for p in intraday {
            guard let x = ChartAxis.axisPosition(beijingMinute: Int(p.minuteOffset),
                                                 daylightSaving: dst),
                  accept(x) else { continue }
            byPos[x] = Point(pos: x, price: p.price,
                             avgPrice: p.avgPrice > 0 ? p.avgPrice : nil,
                             session: Int(p.session))
        }

        // 实时价作为末端（同坐标覆盖，保证曲线末端 = 大字价）
        if quote.last > 0, let x = ChartAxis.axisPosition(for: quote.timestamp), accept(x) {
            byPos[x] = Point(pos: x, price: quote.last, avgPrice: nil, session: quote.session)
        }

        let all = byPos.values.sorted { $0.pos < $1.pos }
        guard let first = all.first, let last = all.last else {
            return Result(points: [], range: limit, daylightSaving: dst)
        }
        let points = downsample(all, to: 180)

        // X 轴按「有数据覆盖的时段」收窄：
        // 只有盘中数据 → 810...1200（整张图都是盘中走势）；
        // 全时段数据 → 0...当前时段末。
        let lower = ChartAxis.segment(containing: first.pos)?.start ?? limit.lowerBound
        let upper = ChartAxis.segment(containing: last.pos)?.end ?? limit.upperBound
        let clampedUpper = min(upper, limit.upperBound)
        let range = lower <= clampedUpper ? lower...clampedUpper : limit
        return Result(points: points, range: range, daylightSaving: dst)
    }

    /// 均匀降采样（保留首尾）。全天 1440 分钟全塞给 Swift Charts 每次行情刷新
    /// 都会卡；180 点画 130pt/240pt 的图足够。
    static func downsample(_ points: [Point], to count: Int) -> [Point] {
        guard points.count > count, count > 2 else { return points }
        let step = Double(points.count - 1) / Double(count - 1)
        var result: [Point] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let idx = Int((Double(i) * step).rounded())
            result.append(points[min(idx, points.count - 1)])
        }
        return result
    }
}
