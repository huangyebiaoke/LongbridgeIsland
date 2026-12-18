import Foundation

/// 灵动岛专用的紧凑快照。
/// Live Activity 的 ContentState 有 4096 字节硬上限，所以只装显示必需的字段，
/// 且用短属性名以压低 JSON 体积（Codable 的 key 会原样序列化）。
struct IslandQuote: Codable, Hashable, Identifiable {
    var s: String      // 代码，如 NVDA.US
    var l: Double      // 最新价
    var p: Double      // 昨收
    var o: Double      // 今开
    var h: Double      // 最高
    var lo: Double     // 最低
    var v: Int64       // 成交量
    var t: Int64       // 更新时间戳（秒）
    var se: Int8       // 交易时段 0盘中 1盘前 2盘后 3夜盘
    var sr: Double     // 当前时段的参考价（延伸时段算涨跌幅用）

    var id: String { s }

    var ticker: String {
        s.split(separator: ".").first.map(String.init) ?? s
    }

    var last: Double { l }
    var prevClose: Double { p }
    var open: Double { o }
    var high: Double { h }
    var low: Double { lo }
    var volume: Int64 { v }
    var timestamp: Date { Date(timeIntervalSince1970: TimeInterval(t)) }
    var session: Int { Int(se) }
    var sessionRef: Double { sr }

    var tradeSession: TradeSession { TradeSession(rawValue: Int(se)) ?? .regular }

    /// 涨跌幅基准：盘中用昨收，延伸时段用该时段自己的参考价
    var changeBase: Double {
        if tradeSession != .regular, sr > 0 { return sr }
        return p
    }

    var change: Double { l - changeBase }
    var changePct: Double { changeBase > 0 ? (l - changeBase) / changeBase * 100 : 0 }
    var isUp: Bool { change > 0 }

    var priceText: String { String(format: "%.2f", l) }
    var changeText: String {
        let sign = change > 0 ? "+" : ""
        return String(format: "%@%.2f%%", sign, changePct)
    }

    var sessionLabel: String { tradeSession.label }

    init(s: String, l: Double, p: Double, o: Double, h: Double, lo: Double,
         v: Int64, t: Int64, se: Int8, sr: Double) {
        self.s = s; self.l = l; self.p = p; self.o = o; self.h = h
        self.lo = lo; self.v = v; self.t = t; self.se = se; self.sr = sr
    }

    init(_ q: QuoteSnapshot) {
        self.init(s: q.symbol, l: q.last, p: q.prevClose, o: q.open, h: q.high,
                  lo: q.low, v: q.volume, t: Int64(q.timestamp.timeIntervalSince1970),
                  se: Int8(clamping: q.session), sr: q.sessionRef)
    }
}
