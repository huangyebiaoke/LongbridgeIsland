import Foundation

/// 自选标的列表，持久化到 UserDefaults（供 App 与 Widget 共享体验一致）。
@MainActor
final class WatchlistStore: ObservableObject {
    @Published var symbols: [String] {
        didSet { persist() }
    }

    private static let key = "watchlist.symbols"
    static let defaultSymbols = ["NVDA.US", "TSLA.US", "AAPL.US"]

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.key), !saved.isEmpty {
            symbols = saved
        } else {
            symbols = Self.defaultSymbols
        }
    }

    private func persist() {
        UserDefaults.standard.set(symbols, forKey: Self.key)
    }

    /// 校验并规范化输入：`nvda` → `NVDA.US`，`700` → `700.HK`
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }

        let knownSuffixes = ["US", "HK", "SH", "SZ", "SG", "HAS"]
        if let dot = trimmed.lastIndex(of: ".") {
            let suffix = String(trimmed[trimmed.index(after: dot)...])
            guard knownSuffixes.contains(suffix) else { return nil }
            let code = String(trimmed[..<dot])
            return code.isEmpty ? nil : "\(code).\(suffix)"
        }

        // 纯数字：4-5 位当港股，6 位当 A 股，否则美股
        if trimmed.allSatisfy(\.isNumber) {
            if trimmed.count <= 5 { return "\(trimmed).HK" }
            return "\(trimmed).SH"
        }
        return "\(trimmed).US"
    }

    @discardableResult
    func add(_ raw: String) -> Bool {
        guard let sym = Self.normalize(raw) else { return false }
        guard !symbols.contains(sym) else { return false }
        guard symbols.count < 5 else { return false }   // 灵动岛最多展示 3-4 只
        symbols.append(sym)
        return true
    }

    func remove(_ symbol: String) {
        symbols.removeAll { $0 == symbol }
    }

    func move(from source: IndexSet, to destination: Int) {
        symbols.move(fromOffsets: source, toOffset: destination)
    }
}
