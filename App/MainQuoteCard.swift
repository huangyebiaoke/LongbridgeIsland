import SwiftUI
import Charts

/// 主标的卡片：大字价格 + 当日分时曲线 + 关键数据
struct MainQuoteCard: View {
    let quote: QuoteSnapshot
    let intraday: [IntradayPoint]

    var body: some View {
        let series = self.series
        let domain = priceDomain(series)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(quote.ticker)
                            .font(.system(size: 16, weight: .bold))
                        Text(quote.symbol)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        if quote.session != 0 {
                            Text(quote.sessionLabel)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.25), in: RoundedRectangle(cornerRadius: 3))
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(quote.priceText)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    HStack(spacing: 6) {
                        Text(String(format: "%+.2f", quote.change))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                        Text(quote.changeText)
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(QuoteColor.forChange(quote.change))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    statRow("今开", String(format: "%.2f", quote.open))
                    // 延伸时段接口的 high/low 可能仍是盘中值，低于现价会显得矛盾，
                    // 这里取「实际区间」与现价的最大/最小，保证自洽
                    statRow("最高", String(format: "%.2f", Swift.max(quote.high, quote.last)))
                    statRow("最低", String(format: "%.2f", Swift.min(quote.low, quote.last)))
                    statRow(quote.tradeSession == .regular ? "昨收" : "基准", String(format: "%.2f", quote.changeBase))
                }
            }

            if series.points.count >= 2 {
                Chart {
                    // 段间虚线分隔（夜盘|盘前|盘中|盘后）
                    ForEach(ChartAxis.dividers(range: series.range), id: \.self) { x in
                        RuleMark(x: .value("时段分界", x))
                            .foregroundStyle(Color.white.opacity(0.22))
                            .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                    }

                    RuleMark(y: .value("基准", quote.changeBase))
                        .foregroundStyle(Color.white.opacity(0.2))
                        .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                    ForEach(series.points) { item in
                        AreaMark(
                            x: .value("时段", item.pos),
                            yStart: .value("底", domain.lowerBound),
                            yEnd: .value("价", item.price)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [QuoteColor.forChange(quote.change).opacity(0.3), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("时段", item.pos),
                            y: .value("价", item.price)
                        )
                        .foregroundStyle(QuoteColor.forChange(quote.change))
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                    }
                }
                .chartYScale(domain: domain)
                .chartXScale(domain: series.range)
                .chartXAxis {
                    // 每段起点一个标签（时段名 + 北京时刻），最多 4 个，不会重叠
                    let labels = ChartAxis.segmentLabels(
                        range: series.range,
                        daylightSaving: series.daylightSaving
                    )
                    AxisMarks(values: labels.map(\.pos)) { value in
                        AxisGridLine().foregroundStyle(Color.clear)
                        AxisValueLabel {
                            if let pos = value.as(Double.self),
                               let item = labels.first(where: { abs($0.pos - pos) < 0.5 }) {
                                VStack(spacing: 0) {
                                    Text(item.phase)
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(item.time)
                                        .font(.system(size: 7))
                                        .foregroundStyle(.secondary.opacity(0.7))
                                }
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                        AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                        AxisValueLabel()
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 130)

                // 横轴说明
                Text("横轴：当前交易日 · 北京时间")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04))
                    VStack(spacing: 4) {
                        Text(series.points.isEmpty ? "该时段暂无分时数据" : "正在采样，稍后成线…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if series.points.count < 2 {
                            Text("延伸时段（夜盘/盘前/盘后）长桥不提供历史分时，需 App 运行中持续采样")
                                .font(.system(size: 8))
                                .foregroundStyle(.secondary.opacity(0.7))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                        }
                    }
                }
                .frame(height: 130)
            }

            // 实时成交
            HStack(spacing: 0) {
                volumeStat("成交量", formatVolume(quote.volume))
                volumeStat("成交额", "—")
                volumeStat("更新", MarketCalendar.beijingText(quote.timestamp))
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
    }

    /// 当前交易日的完整曲线：API 全时段分时（trade_session=100）+ 实时价。
    /// 坐标换算 / 去重 / X 轴收窄都在 ChartSeries 里做（纯函数，可单测）。
    private var series: ChartSeries.Result {
        ChartSeries.build(quote: quote, intraday: intraday)
    }

    /// Y 轴范围。必须基于**实际绘制的点**算，不能只用 intraday ——
    /// 延伸时段（夜盘/盘前/盘后）画的是采样点，价格可能远高于盘中区间
    /// （如盘中最高 124、盘前 128.6）。若用盘中区间定 Y 轴，
    /// 曲线会被画到图表外面，看起来"没有曲线"。
    private func priceDomain(_ series: ChartSeries.Result) -> ClosedRange<Double> {
        var prices = series.points.map(\.price)
        prices.append(quote.changeBase)
        if quote.last > 0 { prices.append(quote.last) }
        guard let lo = prices.min(), let hi0 = prices.max() else { return 0...1 }
        var hi = hi0
        if hi - lo < 0.01 { hi = lo + 0.01 }
        let pad = (hi - lo) * 0.1
        return (lo - pad)...(hi + pad)
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit()
        }
    }

    private func volumeStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }

    private func formatVolume(_ v: Int64) -> String {
        if v >= 100_000_000 { return String(format: "%.2f亿", Double(v) / 100_000_000) }
        if v >= 10_000 { return String(format: "%.1f万", Double(v) / 10_000) }
        return "\(v)"
    }
}
