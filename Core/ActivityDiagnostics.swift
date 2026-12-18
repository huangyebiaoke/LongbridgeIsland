import Foundation
import ActivityKit

/// 灵动岛 Activity 实例诊断。
/// 关键风险：反复 start() 而不清理，会留下「孤儿 Activity」——
/// 它不再被 manager 持有，永远不会收到 update，用户看到的可能正是它。
enum ActivityDiagnostics {
    @MainActor
    static func dumpAll(_ tag: String) {
        let all = Activity<StockWatchAttributes>.activities
        IslandLog.info("[诊断:\(tag)] 当前 Activity 实例数 = \(all.count)")
        for (i, a) in all.enumerated() {
            let q = a.content.state.quotes
            let head = q.first.map { "\($0.ticker) \($0.priceText)" } ?? "-"
            IslandLog.info("  [\(i)] id=\(a.id.prefix(12)) 主标的=\(head) "
                           + "只数=\(q.count) 更新=\(a.content.state.updatedAt) "
                           + "isStale=\(a.content.staleDate.map { $0 < Date() } ?? false)")
        }
    }
}
