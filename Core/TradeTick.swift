import Foundation

/// 逐笔成交（Longbridge `POST /v1/quote/trades`，文档 open.longbridge.com/zh-CN/docs/api/list_trades）。
/// 实测近 1000 笔包含盘前、盘中、盘后、夜盘全时段。
struct TradeTick: Codable, Hashable {
    var price: Double
    var volume: Int64
    var timestamp: Date
    /// 交易类型，如 "I" = 碎股，"" = 自动对盘
    var tradeType: String
    /// 0 = neutral / 1 = down / 2 = up
    var direction: Int
    /// 0 盘中 / 1 盘前 / 2 盘后 / 3 夜盘
    var session: Int

    var isUp: Bool { direction == 2 }
    var isDown: Bool { direction == 1 }
    var sessionLabel: String { (TradeSession(rawValue: session) ?? .regular).label }
}
