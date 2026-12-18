import Foundation
import ActivityKit

/// Live Activity 的属性定义。
/// IslandQuote / IntradayPoint 定义在 Core/（App 与 Widget 都会编译到）。
struct StockWatchAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// 紧凑的行情快照（4KB 上限，勿放重对象）
        var quotes: [IslandQuote]
        /// 主标的的当日分时曲线（已降采样到 ~40 点）
        var intraday: [IntradayPoint]
        var updatedAt: Date
        var connected: Bool
    }

    /// 创建后不可变
    var title: String
}
