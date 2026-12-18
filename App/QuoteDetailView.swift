import SwiftUI
import Charts

/// 单个标的详情：大图分时（全时段）+ 右侧逐笔明细 + 详细数据
struct QuoteDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let symbol: String

    @State private var loading = true
    @State private var ticks: [TradeTick] = []

    private var quote: QuoteSnapshot? { model.quotes[symbol] }

    /// 与主卡片同一套曲线逻辑（API 全时段分时 + 实时价）。
    private var series: ChartSeries.Result {
        guard let q = quote else { return .empty }
        return ChartSeries.build(quote: q, intraday: model.intraday[symbol] ?? [])
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        if let q = quote {
                            header(q)
                            chartSection(q)
                            statsGrid(q)
                        } else {
                            ProgressView().padding(.top, 60)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(symbol)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await keepFresh() }
            .task { await tickLoop() }
        }
    }

    private func header(_ q: QuoteSnapshot) -> some View {
        VStack(spacing: 6) {
            Text(q.priceText)
                .font(.system(size: 42, weight: .bold, design: .rounded))
                .monospacedDigit()
            HStack(spacing: 8) {
                Text(String(format: "%+.2f", q.change))
                Text(q.changeText)
            }
            .font(.system(size: 14, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(QuoteColor.forChange(q.change))

            HStack(spacing: 6) {
                Circle().fill(model.isConnected ? Color.green : Color.orange).frame(width: 5, height: 5)
                Text("\(q.sessionLabel) · \(MarketCalendar.dualTimeText(q.timestamp))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func chartSection(_ q: QuoteSnapshot) -> some View {
        let series = self.series
        let labels = ChartAxis.segmentLabels(
            range: series.range,
            daylightSaving: series.daylightSaving
        )
        let hasAvg = series.points.contains { $0.avgPrice != nil }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("当日分时")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("逐笔明细")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if series.points.count >= 2 {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        Chart {
                            RuleMark(y: .value("基准", q.changeBase))
                                .foregroundStyle(Color.white.opacity(0.22))
                                .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                            // 必须显式给 series：否则价格线和均价线会被 Swift Charts
                            // 当成同一条折线（来回连线 + 全用红色），看起来像多了几条线。
                            ForEach(series.points) { p in
                                LineMark(x: .value("时段", p.pos), y: .value("价", p.price),
                                         series: .value("系列", "价格"))
                                    .foregroundStyle(QuoteColor.forChange(q.change))
                                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                    .interpolationMethod(.monotone)
                            }

                            // 全时段接口都有 avg_price（每分钟的均价）
                            ForEach(series.points.filter { $0.avgPrice != nil }) { p in
                                LineMark(x: .value("时段", p.pos), y: .value("均价", p.avgPrice ?? p.price),
                                         series: .value("系列", "均价"))
                                    .foregroundStyle(Color.orange.opacity(0.7))
                                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 2]))
                            }
                        }
                        .chartYScale(domain: domain(q, series))
                        .chartXScale(domain: series.range)
                        .chartXAxis {
                            // 北京时间刻度，随美国夏令时自动平移 1 小时
                            AxisMarks(values: labels.map(\.pos)) { value in
                                AxisGridLine().foregroundStyle(Color.white.opacity(0.05))
                                AxisValueLabel {
                                    if let pos = value.as(Double.self),
                                       let item = labels.first(where: { abs($0.pos - pos) < 0.5 }) {
                                        VStack(spacing: 0) {
                                            Text(item.phase)
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                            Text(item.time)
                                                .font(.system(size: 8))
                                                .foregroundStyle(.secondary.opacity(0.7))
                                        }
                                    }
                                }
                            }
                        }
                        .chartYAxis {
                            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                                AxisGridLine().foregroundStyle(Color.white.opacity(0.05))
                                AxisValueLabel().font(.system(size: 8)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(height: 240)

                        HStack(spacing: 14) {
                            legend(color: QuoteColor.forChange(q.change), text: "价格")
                            if hasAvg {
                                legend(color: .orange, text: "均价")
                            }
                        }
                        .font(.caption2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // 右侧：逐笔明细（最新在上）
                    tickList
                        .frame(width: 122, height: 240, alignment: .top)
                }
            } else if loading {
                ProgressView().frame(maxWidth: .infinity).frame(height: 240)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04))
                    VStack(spacing: 4) {
                        Text("暂无分时数据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 240)
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - 逐笔明细

    private var tickList: some View {
        let rows = Array(ticks.reversed().prefix(16))
        return VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text("暂无逐笔")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                }
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, t in
                    tickRow(t)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func tickRow(_ t: TradeTick) -> some View {
        let color: Color = t.isUp ? QuoteColor.up : (t.isDown ? QuoteColor.down : Color.white.opacity(0.75))
        let arrow = t.isUp ? "▲" : (t.isDown ? "▼" : "")
        return HStack(spacing: 2) {
            Text(MarketCalendar.beijingClock(t.timestamp))
                .frame(width: 47, alignment: .leading)
            Text(tickPriceText(t.price))
                .frame(width: 42, alignment: .trailing)
            Text(formatVolume(t.volume) + arrow)
                .frame(width: 27, alignment: .trailing)
        }
        .font(.system(size: 8, weight: .medium, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(color)
        .frame(height: 13)
    }

    private func tickPriceText(_ price: Double) -> String {
        String(format: "%.3f", price)
    }

    private func statsGrid(_ q: QuoteSnapshot) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            statCell("今开", String(format: "%.2f", q.open))
            statCell(q.tradeSession == .regular ? "昨收" : "基准", String(format: "%.2f", q.changeBase))
            statCell("最高", String(format: "%.2f", Swift.max(q.high, q.last)))
            statCell("最低", String(format: "%.2f", Swift.min(q.low, q.last)))
            statCell("成交量", formatVolume(q.volume))
            statCell("涨跌幅", q.changeText)
        }
    }

    private func statCell(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).foregroundStyle(.secondary)
        }
    }

    private func domain(_ q: QuoteSnapshot, _ series: ChartSeries.Result) -> ClosedRange<Double> {
        var values = series.points.map(\.price)
        values.append(contentsOf: series.points.compactMap(\.avgPrice))
        values.append(q.changeBase)
        let lo = values.min() ?? 0
        let hi = values.max() ?? 1
        let pad = Swift.max((hi - lo) * 0.08, 0.01)
        return (lo - pad)...(hi + pad)
    }

    private func formatVolume(_ v: Int64) -> String {
        if v >= 100_000_000 { return String(format: "%.2f亿", Double(v) / 100_000_000) }
        if v >= 10_000 { return String(format: "%.1f万", Double(v) / 10_000) }
        return "\(v)"
    }

    /// 首次进来拉一次分时；详情页打开期间继续跟随（约每 60 秒补一次）。
    /// 实时价不需要这里轮询 —— quotes 是共享的，AppModel 每次行情回调
    /// 都会驱动界面重算 ChartSeries。
    private func keepFresh() async {
        loading = true
        await model.refreshIntraday(symbol: symbol, force: true)
        loading = false

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            if MarketCalendar.isTrading() {
                await model.refreshIntraday(symbol: symbol)
            }
        }
    }

    /// 逐笔明细：详情页打开期间每 5 秒拉一次（接口给最近 count 笔，全时段）。
    private func tickLoop() async {
        await loadTicks()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await loadTicks()
        }
    }

    private func loadTicks() async {
        if let list = try? await model.client.fetchTrades(symbol: symbol, count: 60) {
            ticks = list
        }
    }
}
