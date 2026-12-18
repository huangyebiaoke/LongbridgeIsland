import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if !cond { print("FAIL: \(msg)"); failures += 1 } else { print("ok: \(msg)") }
}
let iso = ISO8601DateFormatter()
func date(_ s: String) -> Date { iso.date(from: s)! }

// --- 23×5 时段表（美东 20:00 起，连续 24h） ---
// 冬令时（EST, UTC-5）北京 = 美东 + 13h
check(ChartAxis.axisPosition(beijingMinute: 540, daylightSaving: false) == 0, "冬令时 北京09:00 = 美东20:00 → 夜盘 pos 0")
check(ChartAxis.axisPosition(beijingMinute: 1019, daylightSaving: false) == 479, "冬令时 北京16:59 = 美东03:59 → pos 479")
check(ChartAxis.axisPosition(beijingMinute: 1020, daylightSaving: false) == 480, "冬令时 北京17:00 = 美东04:00 → 盘前 480")
check(ChartAxis.axisPosition(beijingMinute: 1350, daylightSaving: false) == 810, "冬令时 北京22:30 = 美东09:30 → 常规 810")
check(ChartAxis.axisPosition(beijingMinute: 0, daylightSaving: false) == 900, "冬令时 北京00:00 = 美东11:00 → 900 (跨午夜)")
check(ChartAxis.axisPosition(beijingMinute: 300, daylightSaving: false) == 1200, "冬令时 北京05:00 = 美东16:00 → 盘后 1200")
check(ChartAxis.axisPosition(beijingMinute: 539, daylightSaving: false) == 1439, "冬令时 北京08:59(次日) = 美东19:59 → 1439")
check(ChartAxis.axisPosition(beijingMinute: 1200, daylightSaving: false) == 660, "冬令时 北京20:00 = 美东07:00 → 盘前 660")
check(ChartAxis.totalMinutes == 1440, "全天轴 1440 分钟（没有 1 小时维护）")
check(ChartAxis.allSegments.map(\.start) == [0, 480, 810, 1200], "段起点 0/480/810/1200")
check(ChartAxis.allSegments.map(\.end).last == 1440, "盘后到 1440")
check(ChartAxis.visibleRange(now: date("2026-12-18T07:20:00Z")) == 0...480, "夜盘（02:20 ET）→ 0...480")
check(ChartAxis.visibleRange(now: date("2026-12-18T11:00:00Z")) == 0...810, "盘前（06:00 ET）→ 0...810")
check(ChartAxis.visibleRange(now: date("2026-12-17T15:00:00Z")) == 0...1200, "常规（10:00 ET）→ 0...1200")
check(ChartAxis.visibleRange(now: date("2026-12-17T22:00:00Z")) == 0...1440, "盘后（17:00 ET）→ 0...1440")
check(ChartAxis.visibleRange(now: date("2026-12-19T15:00:00Z")) == 0...1440, "周六休市 → 全天")

// 夏令时（EDT, UTC-4）北京 = 美东 + 12h
check(ChartAxis.axisPosition(beijingMinute: 480, daylightSaving: true) == 0, "夏令时 北京08:00 = 美东20:00 → 0")
check(ChartAxis.axisPosition(beijingMinute: 1290, daylightSaving: true) == 810, "夏令时 北京21:30 = 美东09:30 → 810")
check(ChartAxis.beijingTime(forAxisPosition: 810, daylightSaving: false) == "22:30", "冬令时常规刻度 22:30")
check(ChartAxis.beijingTime(forAxisPosition: 810, daylightSaving: true) == "21:30", "夏令时常规刻度 21:30")
check(ChartAxis.beijingTime(forAxisPosition: 0, daylightSaving: false) == "09:00", "冬令时夜盘刻度 09:00")

let labels = ChartAxis.segmentLabels(range: 810...1200, daylightSaving: false)
check(labels.map(\.pos) == [810] && labels.first?.phase == "盘中", "收窄到常规后只留一个盘中标签")
check(ChartAxis.segmentLabels(range: 0...1440, daylightSaving: false).count == 4, "全天 4 个标签")

// --- 时段日历 ---
func phase(_ s: String) -> MarketCalendar.Phase { MarketCalendar.phase(at: date(s)) }
check(phase("2026-12-18T01:00:00Z") == .overnight, "美东 20:00（12-17）= 夜盘")
check(phase("2026-12-18T08:59:00Z") == .overnight, "美东 03:59 = 夜盘")
check(phase("2026-12-18T09:00:00Z") == .preMarket, "美东 04:00 = 盘前")
check(phase("2026-12-18T14:30:00Z") == .regular, "美东 09:30 = 常规")
check(phase("2026-12-18T21:00:00Z") == .postMarket, "美东 16:00 = 盘后")
check(phase("2026-12-19T01:00:00Z") == .weekend, "周五 20:00 之后 = 周末")
check(phase("2026-12-20T00:59:00Z") == .weekend, "周日 19:59 = 周末")
check(phase("2026-12-21T01:00:00Z") == .overnight, "周日 20:00 = 夜盘")

// --- ChartSeries：旧盘中数据（390 点） ---
let sessionStart = date("2026-12-17T14:30:00Z") // 09:30 ET
var regular: [IntradayPoint] = []
for i in 0..<390 {
    let ts = sessionStart.addingTimeInterval(Double(i) * 60)
    regular.append(IntradayPoint(price: 130 + Double(i) * 0.01, timestamp: ts, avgPrice: 131, session: 0))
}
regular.append(IntradayPoint(price: 139.9, timestamp: sessionStart.addingTimeInterval(5 * 60), avgPrice: 131, session: 0)) // 同分钟重复

let regularQuote = QuoteSnapshot(symbol: "NVDA.US", last: 140, prevClose: 123.28, open: 130,
                                 high: 141, low: 129, volume: 1,
                                 timestamp: date("2026-12-17T15:00:00Z"), // 10:00 ET
                                 session: 0, sessionRef: 123.28)
let r1 = ChartSeries.build(quote: regularQuote, intraday: regular)
check(r1.range == 810...1200, "只有盘中数据 → X 轴 810...1200: \(r1.range)")
check(r1.points.first?.pos == 810.0, "首个点 x=810（09:30 ET）")
check(r1.points.count == 180, "180 点降采样: \(r1.points.count)")
check(Set(r1.points.map(\.id)).count == r1.points.count, "去重后 id 唯一")
check(r1.points.contains(where: { $0.avgPrice == 131 }), "均价保留")

// --- ChartSeries：夜盘 20:00→02:00 全时段分时 ---
var night: [IntradayPoint] = []
let n0 = date("2026-12-18T01:00:00Z") // 12-17 20:00 ET
for i in 0..<361 { // 20:00 → 02:00 (360 分钟)
    let ts = n0.addingTimeInterval(Double(i) * 60)
    night.append(IntradayPoint(price: 133 + Double(i) * 0.001, timestamp: ts, avgPrice: 134, session: 3))
}
let nightQuote = QuoteSnapshot(symbol: "NVDA.US", last: 133.5, prevClose: 123.28, open: 130,
                               high: 135.57, low: 132.85, volume: 1,
                               timestamp: date("2026-12-18T07:00:00Z"), // 02:00 ET
                               session: 3, sessionRef: 137.77)
let n1 = ChartSeries.build(quote: nightQuote, intraday: night)
check(n1.range == 0...480, "夜盘 20:00 起 → X 轴 0...480: \(n1.range)")
check(n1.points.first?.pos == 0.0, "夜盘首个点 x=0 (20:00 ET)")
check(n1.points.last?.pos == 360.0, "02:00 ET → pos 360 (20:00→02:00 是 360 分钟)")
check(n1.points.last?.price == 133.5, "最后一点是实时价")
check(n1.points.count == 180, "夜盘点也降采样到 180")
check(n1.points.allSatisfy { $0.avgPrice == 134 || $0.price == 133.5 }, "夜盘 avg 保留")

// --- 全时段数据：20:00 → 当前 02:00 之后加盘前/常规 → 全天 0...1200 ---
var full: [IntradayPoint] = night
for i in 0..<390 { // 09:30–16:00 Dec 18 常规
    let ts = date("2026-12-18T14:30:00Z").addingTimeInterval(Double(i) * 60)
    full.append(IntradayPoint(price: 140 + Double(i) * 0.01, timestamp: ts, avgPrice: 138, session: 0))
}
let regQuote = QuoteSnapshot(symbol: "NVDA.US", last: 142, prevClose: 123.28, open: 130,
                             high: 141, low: 129, volume: 1,
                             timestamp: date("2026-12-18T15:00:00Z"), session: 0, sessionRef: 123.28)
let f1 = ChartSeries.build(quote: regQuote, intraday: full)
check(f1.range == 0...1200, "夜盘+盘前+常规全时段数据 → 0...1200: \(f1.range)")
check(f1.points.contains(where: { $0.session == 3 }) && f1.points.contains(where: { $0.session == 0 }), "跨时段都在曲线上")
check(f1.points.count == 180, "全天降采样到 180")

// --- 分时边界：16:00 ET 是常规/盘后分界 ---
check(ChartAxis.axisPosition(for: date("2026-12-17T21:00:00Z")) == 1200, "16:00 ET → pos 1200")
check(ChartAxis.axisPosition(for: date("2026-12-18T01:00:00Z")) == 0, "20:00 ET → pos 0（夜盘起点）")

if failures > 0 { print("\(failures) checks FAILED"); exit(1) }
print("ALL PASS")
