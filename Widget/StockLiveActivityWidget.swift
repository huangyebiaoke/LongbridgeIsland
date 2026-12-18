import SwiftUI
import WidgetKit
import ActivityKit

/// 灵动岛 + 锁屏实时行情
@main
struct LongbridgeIslandWidgetBundle: WidgetBundle {
    var body: some Widget {
        StockLiveActivityWidget()
    }
}

struct StockLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StockWatchAttributes.self) { context in
            LockScreenLiveView(state: context.state, title: context.attributes.title)
                .activityBackgroundTint(Color.black)
                .activitySystemActionForegroundColor(.white)

        } dynamicIsland: { context in
            let state = context.state
            let main = state.quotes.first

            return DynamicIsland {
                // 展开态：整块区域画曲线，代码/价格浮在曲线顶端。
                // （之前用 leading/trailing 区域占掉顶部，图表只剩 86pt，底部时间刻度
                //   又被灵动岛圆角裁掉 → 现在把顶部文字叠到图上，图表上移并用满高度。）
                DynamicIslandExpandedRegion(.bottom) {
                    ZStack(alignment: .top) {
                        if let q = main, state.intraday.count >= 2 {
                            IntradayChart(points: state.intraday, quote: q,
                                          showsAxes: true, topInset: 20)
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.white.opacity(0.05))
                                Text("暂无当日分时")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 20)
                        }

                        if let q = main {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(q.ticker)
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(.white)
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(state.connected ? Color.green : Color.orange)
                                            .frame(width: 4, height: 4)
                                        Text(q.sessionLabel)
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(q.priceText)
                                        .font(.system(size: 20, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                    Text(q.changeText)
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(q.tintColor)
                                }
                            }
                            .padding(.horizontal, 2)
                            .padding(.top, 2)
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(height: 96)
                    .padding(.horizontal, 10)
                }
            } compactLeading: {
                // 左边：股票代码
                if let q = main {
                    HStack(spacing: 3) {
                        Image(systemName: q.isUp ? "arrow.up.right" : "arrow.down.right")
                            .font(.system(size: 8, weight: .black))
                            .foregroundStyle(q.tintColor)
                        Text(q.ticker)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                } else {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                }
            } compactTrailing: {
                // 右边：实时价格
                if let q = main {
                    Text(q.priceText)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(q.tintColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            } minimal: {
                if let q = main {
                    Text(q.ticker)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(q.tintColor)
                        .minimumScaleFactor(0.5)
                } else {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                }
            }
            .keylineTint(.green)
        }
    }

    private func miniStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: 8)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity)
    }

    /// 数据新鲜度。
    /// 用 Text(_:style:.relative) 让**系统自己走字**，无需任何 update() 调用。
    /// 我原来手写 ageText 在 view 构建时算一次就固定了，永远不会变 —— 那是错的。
    private func ageStat(_ updatedAt: Date) -> some View {
        VStack(spacing: 1) {
            Text("更新").font(.system(size: 8)).foregroundStyle(.secondary)
            Text(updatedAt, style: .relative)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity)
    }

}

// MARK: - 当日分时曲线

/// 灵动岛展开态的迷你分时图。用 Path 直接画，避免 Swift Charts 的额外开销。
struct IntradayChart: View {
    let points: [IntradayPoint]
    let quote: IslandQuote
    /// 展开态：画北京时间横轴 + 价格纵轴刻度（锁屏/收起态不用）
    var showsAxes: Bool = false
    /// 顶部留出的空间（给浮在图上的代码/价格文字）
    var topInset: CGFloat = 0

    private var tint: Color { quote.tintColor }
    private var prevClose: Double { quote.changeBase }

    private var daylightSaving: Bool {
        MarketCalendar.eastern.isDaylightSavingTime(for: quote.timestamp)
    }

    /// 和 App 内 ChartSeries 用同一套交易轴坐标（0 = 美东 20:00 夜盘起点）。
    private var xDomain: ClosedRange<Double> {
        ChartAxis.visibleRange(now: quote.timestamp)
    }

    private func normalizedX(_ p: IntradayPoint) -> CGFloat? {
        guard let pos = ChartAxis.axisPosition(beijingMinute: Int(p.minuteOffset),
                                                daylightSaving: daylightSaving) else { return nil }
        let lo = xDomain.lowerBound
        let hi = xDomain.upperBound
        guard hi > lo, pos >= lo, pos <= hi else { return nil }
        return CGFloat((pos - lo) / (hi - lo))
    }

    private var priceRange: ClosedRange<Double> {
        var prices = points.map(\.price)
        if quote.high > 0 { prices.append(quote.high) }
        if quote.low > 0 { prices.append(quote.low) }
        if prevClose > 0 { prices.append(prevClose) }
        var lo = prices.min() ?? 0
        var hi = prices.max() ?? 1
        if hi - lo < 0.01 { hi = lo + 0.01 }
        let pad = (hi - lo) * 0.08
        return (lo - pad)...(hi + pad)
    }

    /// 纵轴价格刻度：只在实际行情的 high/low 范围内取「整」数，
    /// 不从 padding / changeBase 那一大段空白里取（否则最上面的标签会撞到标题文字）。
    private var yTicks: [Double] {
        var prices = points.map(\.price)
        if quote.high > 0 { prices.append(quote.high) }
        if quote.low > 0 { prices.append(quote.low) }
        guard let mn = prices.min(), let mx = prices.max(), mx > mn else { return [] }
        let rough = (mx - mn) / 3.0
        let mag = pow(10, floor(log10(rough)))
        let norm = rough / mag
        let step: Double = norm < 1.5 ? mag : (norm < 3 ? 2 * mag : (norm < 7 ? 5 * mag : 10 * mag))
        var v = (mn / step).rounded(.up) * step
        var out: [Double] = []
        while v <= mx + 1e-9 && out.count < 6 {
            out.append((v * 1000).rounded() / 1000)
            v += step
        }
        return out
    }

    /// 横轴北京时间刻度（交易轴分钟 → 北京 HH:mm）。
    private var xTicks: [Double] {
        let lo = xDomain.lowerBound
        let hi = xDomain.upperBound
        let span = hi - lo
        guard span > 0 else { return [] }
        let step: Double = span <= 480 ? 120 : (span <= 810 ? 180 : (span <= 1200 ? 240 : 360))
        var out: [Double] = []
        var v = lo
        while v <= hi + 0.01 {
            out.append(v)
            v += step
        }
        return out
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let rightPad: CGFloat = showsAxes ? 30 : 0
            let bottomPad: CGFloat = showsAxes ? 14 : 0
            let top: CGFloat = showsAxes ? topInset : 0
            let plotW = max(w - rightPad, 1)
            let plotH = max(h - top - bottomPad, 1)
            let range = priceRange

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.05))

                if showsAxes {
                    ForEach(yTicks, id: \.self) { v in
                        let y = yFor(v, top: top, h: plotH, range: range)
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: plotW, y: y))
                        }
                        .stroke(Color.white.opacity(0.06), lineWidth: 0.5)

                        Text(String(format: "%.2f", v))
                            .font(.system(size: 7.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .position(x: plotW + rightPad / 2,
                                      y: min(max(y, top + 6), top + plotH))
                    }

                    ForEach(xTicks, id: \.self) { pos in
                        let span = xDomain.upperBound - xDomain.lowerBound
                        let nx = span > 0 ? CGFloat((pos - xDomain.lowerBound) / span) : 0
                        Text(ChartAxis.beijingTime(forAxisPosition: pos, daylightSaving: daylightSaving))
                            .font(.system(size: 7.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .position(x: min(max(nx * plotW, 22), plotW - 22),
                                      y: top + plotH + bottomPad / 2)
                    }
                }

                // 涨跌基准虚线（延伸时段是该时段的参考价 changeBase）
                if prevClose > 0 {
                    let y = yFor(prevClose, top: top, h: plotH, range: range)
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: y))
                        p.addLine(to: CGPoint(x: plotW, y: y))
                    }
                    .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                }

                if points.count >= 2 {
                    let linePath = buildPath(w: plotW, top: top, h: plotH, range: range)

                    fillPath(linePath: linePath, bottomY: top + plotH)
                        .fill(LinearGradient(colors: [tint.opacity(0.3), tint.opacity(0)],
                                             startPoint: .top, endPoint: .bottom))

                    linePath
                        .strokedPath(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(tint)

                    if let last = points.last, let nx = normalizedX(last) {
                        Circle()
                            .fill(tint)
                            .frame(width: 4, height: 4)
                            .position(x: min(max(plotW * nx, 2), plotW - 2),
                                      y: yFor(last.price, top: top, h: plotH, range: range))
                    }
                }
            }
        }
    }

    private func yFor(_ price: Double, top: CGFloat, h: CGFloat, range: ClosedRange<Double>) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return top + h / 2 }
        let ratio = (price - range.lowerBound) / span
        return top + h - CGFloat(ratio) * h
    }

    private func buildPath(w: CGFloat, top: CGFloat, h: CGFloat, range: ClosedRange<Double>) -> Path {
        var path = Path()
        var started = false
        for pt in points {
            guard let nx = normalizedX(pt) else { continue }
            let x = w * nx
            let y = yFor(pt.price, top: top, h: h, range: range)
            if !started {
                path.move(to: CGPoint(x: x, y: y))
                started = true
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return path
    }

    private func fillPath(linePath: Path, bottomY: CGFloat) -> Path {
        var filled = linePath
        let bounds = linePath.boundingRect
        filled.addLine(to: CGPoint(x: bounds.maxX, y: bottomY))
        filled.addLine(to: CGPoint(x: bounds.minX, y: bottomY))
        filled.closeSubpath()
        return filled
    }
}

// MARK: - 锁屏视图

struct LockScreenLiveView: View {
    let state: StockWatchAttributes.ContentState
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 5) {
                    Circle()
                        .fill(state.connected ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(state.updatedAt, style: .time)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            if let main = state.quotes.first {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(main.ticker)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                    Text(main.priceText)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(main.changeText)
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(main.tintColor)
                    Spacer()
                }

                if state.intraday.count >= 2 {
                    IntradayChart(points: state.intraday, quote: main)
                    .frame(height: 50)
                }
            }

            HStack(spacing: 0) {
                ForEach(state.quotes.dropFirst().prefix(2)) { q in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(q.ticker).font(.system(size: 10)).foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Text(q.priceText)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                            Text(q.changeText)
                                .font(.system(size: 9, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(q.tintColor)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
    }
}
