import Foundation

/// 长桥 OpenAPI 客户端：负责 OAuth 登录、REST 行情、WebSocket 实时订阅。
@MainActor
final class LongbridgeClient: ObservableObject {
    @Published private(set) var credentials: LBCredentials?
    @Published private(set) var isConnected = false
    @Published private(set) var lastError: String?

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    /// 推送回调（已做增量合并，给出的是完整快照）
    var onQuote: ((QuoteSnapshot) -> Void)?
    /// 真的收到了 WS 推送才回调（REST 拉回来的不算）—— 用来判断 WS 推送是否还活着
    var onQuotePush: (() -> Void)?

    init() {
        credentials = CredentialStore.load()
        #if DEBUG
        // 仅调试构建：允许通过启动环境变量注入完整凭据（含 refresh token），
        // 便于在真机上验证完整链路（REST → WS → 灵动岛），不影响正式包。
        let env = ProcessInfo.processInfo.environment
        if let access = env["LB_DEBUG_ACCESS_TOKEN"], !access.isEmpty {
            let refresh = env["LB_DEBUG_REFRESH_TOKEN"]
            let expires = Double(env["LB_DEBUG_EXPIRES"] ?? "") ?? 0
            let creds = LBCredentials(
                accessToken: access,
                refreshToken: (refresh?.isEmpty == false) ? refresh : nil,
                expiresAt: expires > 0
                    ? Date(timeIntervalSince1970: expires)
                    : Date().addingTimeInterval(3600 * 12)
            )
            credentials = creds
            CredentialStore.save(creds)
        }
        #endif
    }

    var isLoggedIn: Bool { credentials != nil }

    // MARK: - OAuth Device Flow

    /// 第一步：申请 device code
    func requestDeviceCode() async throws -> DeviceAuthSession {
        var req = URLRequest(url: URL(string: LBConfig.httpHost + LBConfig.deviceAuthorizePath)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "client_id": LBConfig.clientID,
            "scope": LBConfig.scope,
        ]
        req.httpBody = Self.formEncode(body)

        let (data, resp) = try await session.data(for: req)
        try Self.checkHTTP(resp, data)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deviceCode = json["device_code"] as? String,
              let userCode = json["user_code"] as? String,
              let uri = json["verification_uri"] as? String else {
            throw LBError.oauth("device authorize 返回格式异常")
        }
        let complete = (json["verification_uri_complete"] as? String) ?? "\(uri)?user_code=\(userCode)"
        let expiresIn = (json["expires_in"] as? Double) ?? 300
        let interval = (json["interval"] as? Double) ?? 5

        let session = DeviceAuthSession(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: complete,
            expiresAt: Date().addingTimeInterval(expiresIn),
            interval: Int(interval)
        )
        return session
    }

    /// 第二步：轮询换取 token，直到用户完成授权
    func pollForToken(_ auth: DeviceAuthSession) async throws -> LBCredentials {
        while Date() < auth.expiresAt {
            try Task.checkCancellation()

            var req = URLRequest(url: URL(string: LBConfig.httpHost + LBConfig.tokenPath)!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Self.formEncode([
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                "device_code": auth.deviceCode,
                "client_id": LBConfig.clientID,
            ])

            let (data, _) = try await session.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw LBError.oauth("token 返回格式异常")
            }

            if let err = json["error"] as? String {
                if err == "authorization_pending" || err == "slow_down" {
                    try await Task.sleep(nanoseconds: UInt64(auth.interval + 1) * 1_000_000_000)
                    continue
                }
                let desc = (json["error_description"] as? String) ?? err
                throw LBError.oauth(desc)
            }

            guard let access = json["access_token"] as? String else {
                throw LBError.oauth("token 响应缺少 access_token")
            }
            let refresh = json["refresh_token"] as? String
            let expiresIn = (json["expires_in"] as? Double) ?? 3600
            let creds = LBCredentials(
                accessToken: access,
                refreshToken: refresh,
                expiresAt: Date().addingTimeInterval(expiresIn)
            )
            credentials = creds
            CredentialStore.save(creds)
            return creds
        }
        throw LBError.oauth("授权超时，请重新发起登录")
    }

    func logout() {
        CredentialStore.clear()
        credentials = nil
        disconnect()
    }

    // MARK: - 刷新 token

    /// 确保 access token 有效；过期则用 refresh token 换新
    func validAccessToken() async throws -> String {
        guard let creds = credentials else { throw LBError.notLoggedIn }
        if !creds.isExpired { return creds.accessToken }
        guard let refresh = creds.refreshToken else { throw LBError.notLoggedIn }

        var req = URLRequest(url: URL(string: LBConfig.httpHost + LBConfig.tokenPath)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncode([
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": LBConfig.clientID,
        ])

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            throw LBError.notLoggedIn
        }
        let newCreds = LBCredentials(
            accessToken: access,
            refreshToken: (json["refresh_token"] as? String) ?? refresh,
            expiresAt: Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
        )
        credentials = newCreds
        CredentialStore.save(newCreds)
        return access
    }

    // MARK: - REST 快照

    /// 一次性拉取多只标的的最新价（用于启动时立刻有数，不等 WS 首推）
    func fetchQuotes(symbols: [String]) async throws -> [QuoteSnapshot] {
        guard !symbols.isEmpty else { return [] }
        let token = try await validAccessToken()

        var req = URLRequest(url: URL(string: LBConfig.httpHost + "/v1/quote/quotes")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["symbol": symbols])

        let (data, resp) = try await session.data(for: req)
        try Self.checkHTTP(resp, data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let list = payload["secu_quote"] as? [[String: Any]] else {
            throw LBError.protocolError("quotes 响应格式异常")
        }

        return list.compactMap { Self.parseQuoteJSON($0) }
    }

    /// 拉当日全时段分时曲线（盘前/盘中/盘后/夜盘）。
    ///
    /// 关键：请求体要带 `trade_session: 100`。默认值 0 只返回盘中 09:30–16:00
    /// 的 390 点 → 夜盘期间曲线只有旧的盘中数据（"历史没有"）。
    /// 带 100 后实测返回从美东 20:00 到当前的每分钟一个点（含 avg_price）。
    /// 文档：open.longbridge.com/zh-CN/docs/api/get_intraday
    func fetchIntraday(symbol: String, liveSnapshot: QuoteSnapshot? = nil) async throws -> [IntradayPoint] {
        let token = try await validAccessToken()

        var req = URLRequest(url: URL(string: LBConfig.httpHost + "/v1/quote/intraday")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        // trade_session=100 = 全时段（盘前、盘中、盘后、夜盘）。默认 0 只返回盘中 390 点，
        // 夜盘期间曲线只剩旧的盘中数据 —— 看文档才发现还有这个参数。
        req.httpBody = try JSONSerialization.data(withJSONObject: ["symbol": symbol,
                                                                     "trade_session": 100])

        let (data, resp) = try await session.data(for: req)
        try Self.checkHTTP(resp, data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let lines = payload["lines"] as? [[String: Any]] else {
            return []
        }

        let points: [IntradayPoint] = lines.compactMap { line in
            guard let priceStr = line["price"] as? String, let price = Double(priceStr),
                  let tsStr = line["timestamp"] as? String, let ts = TimeInterval(tsStr) else {
                return nil
            }
            let avg = Double(line["avg_price"] as? String ?? "") ?? price
            let date = Date(timeIntervalSince1970: ts)
            return IntradayPoint(price: price,
                                 timestamp: date,
                                 avgPrice: avg,
                                 session: MarketCalendar.tradeSession(at: date).rawValue)
        }

        // 延伸时段的实时价由图表层（ChartAxis）补成末端点，
        // 这里只返回分时接口的原始数据。
        return points
    }

    /// 逐笔明细：近 count 笔成交（最大 1000），含盘前/盘中/盘后/夜盘。
    /// 文档：open.longbridge.com/zh-CN/docs/api/list_trades
    /// 实测返回按时间正序；`count` 是必填的。
    func fetchTrades(symbol: String, count: Int = 60) async throws -> [TradeTick] {
        let token = try await validAccessToken()
        let safeCount = max(1, min(count, 1000))

        var req = URLRequest(url: URL(string: LBConfig.httpHost + "/v1/quote/trades")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["symbol": symbol,
                                                                     "count": safeCount])

        let (data, resp) = try await session.data(for: req)
        try Self.checkHTTP(resp, data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let list = payload["trades"] as? [[String: Any]] else {
            return []
        }

        var out: [TradeTick] = []
        out.reserveCapacity(list.count)
        for item in list {
            guard let priceStr = item["price"] as? String, let price = Double(priceStr),
                  let tsStr = item["timestamp"] as? String, let ts = TimeInterval(tsStr)
            else { continue }

            let volume: Int64
            if let s = item["volume"] as? String {
                volume = Int64(s) ?? 0
            } else if let n = item["volume"] as? NSNumber {
                volume = n.int64Value
            } else {
                volume = 0
            }
            let direction = (item["direction"] as? NSNumber)?.intValue ?? 0
            let session = (item["trade_session"] as? NSNumber)?.intValue ?? 0
            out.append(TradeTick(
                price: price,
                volume: volume,
                timestamp: Date(timeIntervalSince1970: ts),
                tradeType: item["trade_type"] as? String ?? "",
                direction: direction,
                session: session
            ))
        }
        return out
    }

    // MARK: - 获取 WS 连接用的 OTP

    private func fetchSocketToken() async throws -> String {
        let token = try await validAccessToken()
        var req = URLRequest(url: URL(string: LBConfig.httpHost + "/v1/socket/token")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let (data, resp) = try await session.data(for: req)
        try Self.checkHTTP(resp, data)

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any],
              let otp = payload["otp"] as? String else {
            throw LBError.protocolError("socket token 响应缺少 otp")
        }
        return otp
    }

    // MARK: - WebSocket 实时订阅

    private var wsTask: URLSessionWebSocketTask?
    private var wsDelegate: WSDelegate?
    private var subscribedSymbols: [String] = []
    private var shouldReconnect = true
    private var requestID: UInt32 = 1
    private var lastQuotes: [String: QuoteSnapshot] = [:]
    /// 每次建连的代号：旧连接的回调/心跳不能干扰新连接
    private var wsGeneration = UUID()
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0

    func subscribe(symbols: [String]) {
        subscribedSymbols = symbols
        shouldReconnect = true
        connectWebSocket()
    }

    func disconnect() {
        shouldReconnect = false
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        wsDelegate?.stop()
        wsDelegate = nil
        isConnected = false
    }

    private func connectWebSocket() {
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        let generation = UUID()
        wsGeneration = generation

        Task { [weak self] in
            guard let self else { return }
            do {
                let otp = try await self.fetchSocketToken()
                guard self.wsGeneration == generation else { return }
                let url = URL(string: LBConfig.quoteWSHost + "?version=1&codec=1&platform=9")!
                let delegate = WSDelegate(
                    onData: { [weak self] data in
                        Task { @MainActor in
                            self?.handleWSData(data, generation: generation)
                        }
                    },
                    onClose: { [weak self] error in
                        Task { @MainActor in
                            self?.handleWSClose(error, generation: generation)
                        }
                    }
                )
                let task = URLSession.shared.webSocketTask(with: url)
                task.delegate = delegate
                self.wsDelegate = delegate
                self.wsTask = task
                task.resume()
                delegate.startReceiving(task)

                // 首包必须是 auth（cmd 2）
                try await self.sendPacket(cmd: 2, body: Self.authBody(otp: otp))
                self.startHeartbeat(generation: generation)
            } catch {
                guard self.wsGeneration == generation else { return }
                self.lastError = error.localizedDescription
                self.scheduleReconnect()
            }
        }
    }

    private func handleWSClose(_ error: Error?, generation: UUID) {
        guard generation == wsGeneration else { return }
        isConnected = false
        if let error { lastError = error.localizedDescription }
        scheduleReconnect()
    }

    /// 失败后的重连等待做指数退避（3→6→12→24→48→60 秒）。
    /// 之前固定 3 秒：拿不到 OTP（限流/网络异常）时一天能打上万次，
    /// 既费电又把自己越限越死。
    private func scheduleReconnect() {
        guard shouldReconnect else { return }
        reconnectTask?.cancel()
        let attempt = reconnectAttempt
        reconnectAttempt = min(reconnectAttempt + 1, 5)
        let delay = min(60, 3 * pow(2, Double(attempt)))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.shouldReconnect else { return }
            self.connectWebSocket()
        }
    }

    private func startHeartbeat(generation: UUID) {
        Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, self.wsTask != nil, self.wsGeneration == generation else { return }
                var w = ProtoWriter()
                w.int(1, UInt64(Date().timeIntervalSince1970))
                await self.sendHeartbeat(w.data)
            }
        }
    }

    private func sendHeartbeat(_ body: Data) async {
        try? await sendPacket(cmd: 1, body: body)
    }

    private func sendPacket(cmd: UInt8, body: Data, timeoutMS: UInt16 = 10000) async throws {
        guard let task = wsTask else { return }
        let id = nextRequestID()
        var packet = Data()
        packet.append(0x01)                 // type=request, verify=0, gzip=0
        packet.append(cmd)
        packet.append(contentsOf: withUnsafeBytes(of: id.bigEndian) { Array($0) })
        packet.append(contentsOf: withUnsafeBytes(of: timeoutMS.bigEndian) { Array($0) })
        let len = body.count
        packet.append(UInt8((len >> 16) & 0xff))
        packet.append(UInt8((len >> 8) & 0xff))
        packet.append(UInt8(len & 0xff))
        packet.append(body)
        try await task.send(.data(packet))
    }

    private func nextRequestID() -> UInt32 {
        requestID &+= 1
        if requestID == 0 { requestID = 1 }
        return requestID
    }

    private func handleWSData(_ data: Data, generation: UUID) {
        guard generation == wsGeneration else { return }
        guard let packet = LBPacket(data) else { return }

        switch packet.type {
        case 2: // response
            if packet.cmd == 2 {
                // auth 成功 → 订阅行情
                // 注意：不再通过 WS cmd 18 拉分时。实测 cmd 18 + trade_session=100 返回的是
                // 「上一个完整交易日 04:00–20:00」的 960 点（不含当前夜盘），会覆盖掉
                // HTTP trade_session=100 拿到的 20:00→当前 全时段数据。
                // 分时统一走 HTTP；WS 只负责 quote 推送。
                isConnected = true
                lastError = nil
                reconnectAttempt = 0
                sendSubscribe()
            } else if packet.cmd == 6, packet.status != 0 {
                lastError = "订阅失败（status \(packet.status ?? 255)），请检查行情权限"
            }
        case 3: // push
            if packet.cmd == 101 {
                applyQuotePush(packet.body)
            }
        default:
            break
        }
    }

    private func sendSubscribe() {
        guard !subscribedSymbols.isEmpty else { return }
        var w = ProtoWriter()
        for s in subscribedSymbols { w.string(1, s) }
        w.int(2, 1)          // SubType.Quote
        w.bool(3, true)      // is_first_push
        let body = w.data
        Task { [weak self] in
            try? await self?.sendPacket(cmd: 6, body: body)
        }
    }

    /// 推送是增量字段，需要与缓存合并。
    ///
    /// 三个必须遵守的规则（都是实测踩出来的）：
    /// 1. WS 只推送盘中/盘后数据，**夜盘不走 WS**，夜盘价只能靠 REST 轮询。
    /// 2. field 15 是该「交易时段」的参考价，不是真昨收；真昨收来自 REST。
    /// 3. 如果缓存里已经是更新时段的价（如夜盘 127.5），而推送来的是旧时段
    ///    （盘后 124.79），**必须丢弃**，否则价格会从 127.5 跳回 124.79。
    private func applyQuotePush(_ body: Data) {
        let msg = ProtoValue(body)
        guard let symbol = msg.string(1) else { return }

        let pushSession = msg.int(11) ?? 0
        let pushTs = msg.long(7).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        var snap = lastQuotes[symbol] ?? .empty(symbol: symbol)

        // 规则 3：推送时段比缓存的旧 → 丢弃整条推送
        if snap.last > 0, pushSession < snap.session {
            return
        }
        // 推送时间戳早于缓存 → 也是过期数据
        if let pts = pushTs, snap.last > 0, pts < snap.timestamp {
            return
        }

        let hasRestPrev = snap.prevClose > 0
        if let v = msg.double(3) { snap.last = v }
        if let v = msg.double(4) { snap.open = v }
        if let v = msg.double(5) { snap.high = v }
        if let v = msg.double(6) { snap.low = v }
        if let v = msg.long(7) { snap.timestamp = Date(timeIntervalSince1970: TimeInterval(v)) }
        if let v = msg.long(8) { snap.volume = v }
        snap.session = pushSession
        // 规则 2：只有还没拿到 REST 真昨收时才用推送的时段参考价兜底
        if !hasRestPrev, let v = msg.double(15) {
            snap.prevClose = v
            snap.sessionRef = v
        }

        onQuotePush?()
        if lastQuotes[symbol] == snap { return }
        lastQuotes[symbol] = snap
        onQuote?(snap)
    }

    /// 用 REST 结果修正缓存（REST 是昨收与延伸时段的权威来源）。
    /// 灵动岛在夜盘完全依赖这条路径更新。
    func mergeRest(_ snapshot: QuoteSnapshot) {
        guard snapshot.last > 0 else { return }
        if var cached = lastQuotes[snapshot.symbol] {
            // REST 时段更新更晚 → 采用 REST（夜盘价就是这样进来的）
            if snapshot.timestamp >= cached.timestamp {
                cached = snapshot
            } else {
                // REST 更旧，只补权威昨收
                cached.prevClose = snapshot.prevClose
                if cached.sessionRef <= 0 { cached.sessionRef = snapshot.sessionRef }
            }
            // 数据没变就别回调：onQuote 会让整个 SwiftUI 重绘 + 计算签名，
            // 后台每轮询一次都白干一遍。之前没这行 → 每 5 秒全量刷一遍界面。
            if cached == lastQuotes[snapshot.symbol] { return }
            lastQuotes[snapshot.symbol] = cached
            onQuote?(cached)
        } else {
            lastQuotes[snapshot.symbol] = snapshot
            onQuote?(snapshot)
        }
    }

    // MARK: - 工具

    private static func authBody(otp: String) -> Data {
        var w = ProtoWriter()
        w.string(1, otp)
        return w.data
    }

    private static func formEncode(_ dict: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let pairs = dict.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    private static func checkHTTP(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw LBError.http(http.statusCode, String(text.prefix(200)))
        }
    }

    private static func parseQuoteJSON(_ dict: [String: Any]) -> QuoteSnapshot? {
        guard let symbol = dict["symbol"] as? String else { return nil }
        func d(_ key: String) -> Double {
            if let s = dict[key] as? String { return Double(s) ?? 0 }
            if let n = dict[key] as? Double { return n }
            return 0
        }
        func i64(_ key: String) -> Int64 {
            if let s = dict[key] as? String { return Int64(s) ?? 0 }
            if let n = dict[key] as? Int64 { return n }
            if let n = dict[key] as? Double { return Int64(n) }
            return 0
        }

        var snap = QuoteSnapshot(
            symbol: symbol,
            last: d("last_done"),
            prevClose: d("prev_close"),
            open: d("open"),
            high: d("high"),
            low: d("low"),
            volume: i64("volume"),
            timestamp: Date(timeIntervalSince1970: TimeInterval(i64("timestamp"))),
            session: 0,
            sessionRef: d("prev_close")
        )

        // 选择「当前真正生效」的时段：比较各延伸时段的时间戳，取最新的一个。
        // 注意：盘中 last_done 在夜盘期间是静止的旧价，不能无条件使用。
        struct Seg {
            let session: TradeSession
            let last: Double
            let ts: Int64
            let prevClose: Double
            let open: Double
            let high: Double
            let low: Double
            let volume: Int64
        }

        var best = Seg(session: .regular,
                       last: snap.last,
                       ts: i64("timestamp"),
                       prevClose: d("prev_close"),
                       open: snap.open, high: snap.high, low: snap.low,
                       volume: snap.volume)

        let segments: [(String, TradeSession)] = [
            ("pre_market_quote", .pre),
            ("post_market_quote", .post),
            ("over_night_quote", .overnight),
        ]
        for (key, sess) in segments {
            guard let sub = dict[key] as? [String: Any],
                  let lastStr = sub["last_done"] as? String,
                  let v = Double(lastStr), v > 0 else { continue }
            let ts = Int64(sub["timestamp"] as? String ?? "") ?? 0
            // 同时间戳时，越晚的时段优先（夜盘 > 盘后 > 盘前）
            if ts > best.ts {
                // 延伸时段有自己独立的 high/low（实测 overnight 的区间和盘中不同）。
                // 旧代码抄的是盘中的 high/low → 夜盘价一高就出现「最高 < 现价」的矛盾。
                let subHigh = Double(sub["high"] as? String ?? "")
                let subLow = Double(sub["low"] as? String ?? "")
                let subOpen = Double(sub["open"] as? String ?? "")
                best = Seg(
                    session: sess,
                    last: v,
                    ts: ts,
                    prevClose: Double(sub["prev_close"] as? String ?? "") ?? snap.prevClose,
                    open: (subOpen ?? 0) > 0 ? subOpen! : snap.open,
                    high: (subHigh ?? 0) > 0 ? subHigh! : snap.high,
                    low: (subLow ?? 0) > 0 ? subLow! : snap.low,
                    volume: Int64(sub["volume"] as? String ?? "") ?? snap.volume
                )
            }
        }

        // 只有延伸时段明显更新时才覆盖盘中数据
        if best.session != .regular {
            snap.last = best.last
            snap.session = best.session.rawValue
            snap.timestamp = Date(timeIntervalSince1970: TimeInterval(best.ts))
            snap.sessionRef = best.prevClose > 0 ? best.prevClose : snap.prevClose
            snap.high = best.high
            snap.low = best.low
            if best.volume > 0 { snap.volume = best.volume }
        }
        return snap
    }
}

// MARK: - WebSocket 帧解析

/// 长桥 v1 二进制包头
struct LBPacket {
    let type: Int
    let cmd: UInt8
    let status: UInt8?
    /// 已解压的 body（若原包 gzip 压缩则自动解压）
    let body: Data
    let wasGzipped: Bool

    init?(_ data: Data) {
        guard data.count >= 5 else { return nil }
        let bytes = [UInt8](data)
        type = Int(bytes[0] & 0x0f)
        let gzipBit = (bytes[0] >> 5) & 0x01
        guard type == 1 || type == 2 || type == 3 else { return nil }

        var i = 1
        cmd = bytes[i]; i += 1

        if type == 1 || type == 2 {
            guard bytes.count >= i + 4 else { return nil }
            i += 4  // request_id
        }
        var st: UInt8?
        if type == 1 {
            guard bytes.count >= i + 2 else { return nil }
            i += 2  // timeout
        } else if type == 2 {
            guard bytes.count >= i + 1 else { return nil }
            st = bytes[i]; i += 1
        }
        status = st

        guard bytes.count >= i + 3 else { return nil }
        let len = (Int(bytes[i]) << 16) | (Int(bytes[i + 1]) << 8) | Int(bytes[i + 2])
        i += 3
        guard bytes.count >= i + len else { return nil }
        let raw = data.subdata(in: i..<(i + len))

        wasGzipped = gzipBit == 1
        if wasGzipped {
            // 压缩包不处理会导致「有数据但解析为空」→ 行情看起来卡住不动
            guard let inflated = Gzip.decompress(raw) else { return nil }
            body = inflated
        } else {
            body = raw
        }
    }
}

// MARK: - URLSession WebSocket 回调

/// 长桥的行情推送是持续流，URLSessionWebSocketTask 每次只能 `receive()` 一条，
/// 因此由代理自己持有接收循环，收到一条后立刻挂上下一条。
final class WSDelegate: NSObject, URLSessionWebSocketDelegate {
    private let onData: (Data) -> Void
    private let onClose: (Error?) -> Void
    private let lock = NSLock()
    private var isRunning = true

    init(onData: @escaping (Data) -> Void, onClose: @escaping (Error?) -> Void) {
        self.onData = onData
        self.onClose = onClose
    }

    func stop() {
        lock.lock()
        isRunning = false
        lock.unlock()
    }

    func startReceiving(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.lock.lock()
            let running = self.isRunning
            self.lock.unlock()
            guard running else { return }

            switch result {
            case .success(let message):
                switch message {
                case .data(let d): self.onData(d)
                case .string(let s): self.onData(Data(s.utf8))
                @unknown default: break
                }
                self.startReceiving(task)
            case .failure(let error):
                self.onClose(error)
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        onClose(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onClose(error)
    }
}
