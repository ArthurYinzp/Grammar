import Foundation

/// The DeepSeek account balance (`GET {base}/user/balance`, api-docs.deepseek.com): whether the account can make
/// API calls and what is left per currency, topped up and granted. Shown in Settings › Models and the popover.
public struct DeepSeekBalance: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let currency: String
        public let total: Decimal
        public let granted: Decimal
        public let toppedUp: Decimal

        public init(currency: String, total: Decimal, granted: Decimal, toppedUp: Decimal) {
            self.currency = currency
            self.total = total
            self.granted = granted
            self.toppedUp = toppedUp
        }

        /// "¥110.00", "$3.50", or "12.00 EUR" for another currency.
        public var display: String { DeepSeekBalance.format(total, currency) }
    }

    /// The balance is enough for API calls.
    public let isAvailable: Bool
    public let entries: [Entry]

    public init(isAvailable: Bool, entries: [Entry]) {
        self.isAvailable = isAvailable
        self.entries = entries
    }

    /// Every currency's total, joined: "¥110.00 · $2.00". "0" when the account has no entry.
    public var display: String {
        entries.isEmpty ? "0" : entries.map(\.display).joined(separator: " · ")
    }

    static func format(_ amount: Decimal, _ currency: String) -> String {
        let n = NSDecimalNumber(decimal: amount).doubleValue
        let digits = String(format: "%.2f", n)
        switch currency.uppercased() {
        case "CNY": return "¥" + digits
        case "USD": return "$" + digits
        default: return "\(digits) \(currency)"
        }
    }

    /// Reads the reply body; nil when it isn't the balance shape. Amounts come as strings ("110.00").
    public static func parse(_ data: Data) -> DeepSeekBalance? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let infos = json["balance_infos"] as? [[String: Any]] else { return nil }
        func amount(_ v: Any?) -> Decimal {
            if let s = v as? String { return Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) ?? 0 }
            if let n = v as? NSNumber { return n.decimalValue }
            return 0
        }
        let entries = infos.compactMap { i -> Entry? in
            guard let c = i["currency"] as? String else { return nil }
            return Entry(currency: c, total: amount(i["total_balance"]), granted: amount(i["granted_balance"]),
                         toppedUp: amount(i["topped_up_balance"]))
        }
        return DeepSeekBalance(isAvailable: json["is_available"] as? Bool ?? false, entries: entries)
    }

    public static func request(apiKey: String) -> URLRequest {
        var req = URLRequest(url: CloudProvider.deepSeek.baseURL.appendingPathComponent("user/balance"))
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return req
    }

    /// Asks DeepSeek for the balance. A non-200 reply throws the same messages a check would (bad key, …).
    public static func fetch(apiKey: String, session: URLSession = .shared) async throws -> DeepSeekBalance {
        let (data, resp) = try await session.data(for: request(apiKey: apiKey))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw ChatCompletionsClient.failure(status: status, body: data, provider: .deepSeek) }
        guard let b = parse(data) else {
            throw LLMClient.Failure(message: String(localized: "DeepSeek sent a balance Grammar can't read"))
        }
        return b
    }
}
