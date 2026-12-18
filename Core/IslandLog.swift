import Foundation
import os

/// 后台刷新诊断日志。
/// 只记关键事件（进/出后台、每次 update、保活启停），
/// 便于在真机上用 devicectl --console 观察灵动岛到底有没有在刷新。
///
/// 用法：真机启动后把 App 切到后台/锁屏，观察日志里
/// `tick` 是否持续出现 —— 停止出现即证明进程被挂起。
enum IslandLog {
    private static let logger = Logger(subsystem: "com.dylan.longbridgeisland",
                                       category: "island")

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func info(_ msg: String) {
        let line = "[\(formatter.string(from: Date()))] \(msg)"
        logger.info("\(line, privacy: .public)")
        print("[ISLAND] \(line)")
        appendFile(line)
    }

    static func error(_ msg: String) {
        let line = "[\(formatter.string(from: Date()))] \(msg)"
        logger.error("\(line, privacy: .public)")
        print("[ISLAND-ERR] \(line)")
        appendFile("ERR " + line)
    }

    // MARK: - 落盘诊断日志（真机 os_log 抓不到时的备份）

    /// 同时追加到 Documents/island.log，最多保留 ~400KB。
    /// 取回：xcrun devicectl device copy from --device <id> \
    ///   --domain-type appDataContainer --domain-identifier com.dylan.longbridgeisland \
    ///   --source Documents/island.log --destination /tmp/island.log
    private static let fileURL: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("island.log")
    }()
    private static let fileQueue = DispatchQueue(label: "com.dylan.longbridgeisland.islandlog")
    /// 只在 fileQueue 里读写
    private static var fileWrites = 0

    private static func appendFile(_ line: String) {
        let data = (line + "\n").data(using: .utf8) ?? Data()
        fileQueue.async {
            if let h = try? FileHandle(forWritingTo: fileURL) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL, options: .atomic)
            }
            fileWrites += 1
            if fileWrites % 200 == 0, let d = try? Data(contentsOf: fileURL), d.count > 400_000 {
                try? d.suffix(200_000).write(to: fileURL, options: .atomic)
            }
        }
    }
}
