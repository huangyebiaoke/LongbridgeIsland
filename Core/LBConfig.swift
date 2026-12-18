import Foundation

/// 长桥 OpenAPI 配置。
/// 默认走 `.cn` 域名（大陆直连可用），海外可切 `.com`。
enum LBConfig {
    /// 动态注册拿到的 client_id（无 secret，纯公开客户端）
    static let clientID = "77c6a1cb-7d95-4cfd-97a5-0859099ce453"

    static let httpHost = "https://openapi.longbridge.cn"
    static let quoteWSHost = "wss://openapi-quote.longbridge.cn"

    /// device flow 端点
    static let deviceAuthorizePath = "/oauth2/device/authorize"
    static let tokenPath = "/oauth2/token"

    /// 申请到的 scope。4/6/10/11/12 是注册时服务端下发的默认集合（含行情）。
    static let scope = "4 6 10 11 12"
}

/// OAuth 令牌
struct LBCredentials: Codable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date

    /// JWT 里的 `exp` 才是 access token 的真实有效期。
    ///
    /// 踩坑：OAuth 响应里的 `expires_in` 给得比实际短得多（实测 24h，
    /// 而 JWT exp 是 14 天后）。旧代码按 expiresAt 判断，第二天就认为
    /// 「已过期」；设备流没给 refresh_token → 直接抛 notLoggedIn → 行情停更。
    /// 现在以 JWT exp 为准（解不出来才回退 expiresAt）。
    var jwtExpiry: Date? {
        let parts = accessToken.split(separator: ".")
        guard parts.count == 3,
              let data = Self.base64URLDecode(String(parts[1])),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let exp = (obj["exp"] as? Double) ?? (obj["exp"] as? NSNumber)?.doubleValue
        guard let exp, exp > 0 else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    var effectiveExpiry: Date { jwtExpiry ?? expiresAt }

    var isExpired: Bool { Date() >= effectiveExpiry.addingTimeInterval(-60) }

    private static func base64URLDecode(_ s: String) -> Data? {
        var str = s.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        str += String(repeating: "=", count: (4 - str.count % 4) % 4)
        return Data(base64Encoded: str)
    }
}

/// 长桥 API 错误
enum LBError: LocalizedError {
    case http(Int, String)
    case oauth(String)
    case protocolError(String)
    case notLoggedIn

    var errorDescription: String? {
        switch self {
        case .http(let code, let msg): return "HTTP \(code): \(msg)"
        case .oauth(let msg): return "登录失败：\(msg)"
        case .protocolError(let msg): return "协议错误：\(msg)"
        case .notLoggedIn: return "尚未登录长桥账号"
        }
    }
}

/// Device Flow 授权会话
struct DeviceAuthSession: Codable {
    var deviceCode: String
    var userCode: String
    var verificationURL: String
    var expiresAt: Date
    var interval: Int
}
