#if TALLY_OFFICIAL
import Foundation

/// Uses Meeting's pinned session, independent of the shared desktop account's Agent catalog.
public struct MeetingCheckout: Sendable {
    public enum Failure: String, Error { case unavailable, changed, invalid, failed, existing, session }

    public struct Offer: Decodable, Identifiable, Equatable, Sendable {
        public let offer_id, plan_id, currency, channel: String
        public let duration_days, amount_minor: Int
        public let purchasable: Bool
        public let payment_methods: [String]?
        public var id: String { offer_id }
        public var bundle: Bool { plan_id == "tally_pro" }
        public var methods: [String] { (payment_methods ?? []).filter { ["alipay", "wxpay", "qqpay"].contains($0) } }
        var valid: Bool {
            (bundle || plan_id == "meeting_pro") && channel == "epay" && purchasable && !id.isEmpty &&
                currency == "CNY" && duration_days > 0 && amount_minor > 0 && !methods.isEmpty
        }
    }

    public struct Quote: Decodable, Equatable, Sendable {
        public let offer_id, channel, currency, upgrade_target_plan: String
        public let source_id: UUID
        public let duration_days, amount_minor, upgrade_seconds: Int
        public let ends_at: Date
        func check(_ offer: Offer) throws {
            guard offer.bundle, offer_id == offer.id, channel == offer.channel, currency == offer.currency,
                  ["agent_pro", "meeting_pro"].contains(upgrade_target_plan), duration_days == offer.duration_days,
                  amount_minor > 0, amount_minor < offer.amount_minor, upgrade_seconds > 0, ends_at > Date() else {
                throw Failure.changed
            }
        }
    }

    public enum Price: Equatable, Sendable {
        case regular, ineligible, upgrade(Quote)
        public var quote: Quote? { if case let .upgrade(q) = self { return q }; return nil }
    }

    public struct Order: Decodable, Identifiable, Sendable {
        public let order_id, offer_id, product_id, plan_id, channel, currency, status: String
        public let amount_minor, duration_days: Int
        public let payment_method, checkout_url, qr_code_url, upgrade_target_plan: String?
        public let upgrade_from: UUID?
        public var id: String { order_id }
        public var checkoutURL: URL? {
            guard let raw = checkout_url, let url = URL(string: raw), url.scheme?.lowercased() == "https",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
            return url
        }
        public var qrPayload: String? {
            // History retains the checkout link but not the gateway QR payload.
            if let text = qr_code_url, !text.isEmpty, text.utf8.count <= 2000 { return text }
            guard let text = checkout_url, text.utf8.count <= 2000,
                  let scheme = URL(string: text)?.scheme?.lowercased() else { return nil }
            switch (payment_method, scheme) {
            case ("wxpay", "weixin"), ("alipay", "alipays"), ("alipay", "alipay"), ("qqpay", "mqqapi"): return text
            default: return nil
            }
        }
        var valid: Bool {
            order_id.hasPrefix("ord_") && order_id.utf8.count == 36 && order_id.dropFirst(4).allSatisfy(\.isHexDigit) &&
                product_id == "tally" && channel == "epay"
        }
        func check(_ offer: Offer, method: String, quote: Quote?) throws {
            guard valid, offer_id == offer.id, plan_id == offer.plan_id, currency == offer.currency,
                  payment_method == method, duration_days == offer.duration_days,
                  amount_minor == (quote?.amount_minor ?? offer.amount_minor), upgrade_from == quote?.source_id,
                  upgrade_target_plan == quote?.upgrade_target_plan else { throw Failure.invalid }
        }
    }

    private let cloud: String
    private let token: String
    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(cloud: String, token: String, send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.cloud = cloud
        self.token = token
        self.send = send
    }

    private struct NotEligible: Error {}
    private struct ErrorBody: Decodable { let code: String }
    private struct Catalog: Decodable { let product_id: String; let offers: [Offer] }
    private struct Verification: Decodable { let order: Order }
    private struct History: Decodable { let orders: [Order] }
    private struct Purchase: Encodable {
        let offer_id: String
        let channel = "epay"
        let device = "pc"
        let payment_method: String?
        let upgrade_from: UUID?
        let expected_amount_minor: Int?
    }

    private func request<T: Decodable>(_ path: String, body: Data? = nil, key: UUID? = nil) async throws -> T {
        guard !token.isEmpty, cloud.hasPrefix("https://"), MeetingCloudEndpoint.origin(cloud) != nil,
              let url = URL(string: cloud + "/v1/products/tally/" + path) else { throw Failure.session }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let key { req.setValue(key.uuidString, forHTTPHeaderField: "Idempotency-Key") }
        let (data, response) = try await send(req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.failed }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true))) else {
                throw Failure.invalid
            }
            return date
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw Failure.session }
            let code = try? decoder.decode(ErrorBody.self, from: data).code
            switch code {
            case "upgrade_quote_changed", "offer_not_found": throw Failure.changed
            case "payment_provider_unconfigured", "orders_temporarily_paused", "payment_method_not_supported": throw Failure.unavailable
            case "upgrade_already_ordered": throw Failure.existing
            case "upgrade_not_eligible", "membership_overlap":
                if path == "upgrade-quote", http.statusCode == 409 { throw NotEligible() }
                throw Failure.changed
            default: throw Failure.failed
            }
        }
        return try decoder.decode(T.self, from: data)
    }

    public func offers() async throws -> [Offer] {
        let result: Catalog = try await request("offers?platform=macos&scope=meeting&channel=epay")
        let offers = result.offers.filter(\.valid)
        guard result.product_id == "tally", Set(offers.map(\.id)).count == offers.count else { throw Failure.invalid }
        return offers.sorted { !$0.bundle && $1.bundle }
    }

    public func price(_ offer: Offer) async throws -> Price {
        guard offer.valid else { throw Failure.invalid }
        guard offer.bundle else { return .regular }
        do {
            let quote: Quote = try await request("upgrade-quote", body: JSONEncoder().encode(["offer_id": offer.id, "channel": "epay"]))
            try quote.check(offer)
            return .upgrade(quote)
        } catch is NotEligible { return .ineligible }
    }

    public func submit(_ offer: Offer, method: String, price: Price, key: UUID) async throws -> Order {
        guard offer.valid, offer.methods.contains(method), offer.bundle == (price != .regular) else { throw Failure.invalid }
        let quote = price.quote
        try quote?.check(offer)
        let body = Purchase(offer_id: offer.id, payment_method: method, upgrade_from: quote?.source_id,
                            expected_amount_minor: quote?.amount_minor)
        let order: Order
        do {
            order = try await request("orders", body: JSONEncoder().encode(body), key: key)
        } catch Failure.existing {
            // A pending upgrade reserves this grant. Never replace it with a full-price order.
            guard let quote else { throw Failure.existing }
            let history: History = try await request("orders")
            guard let pending = history.orders.first(where: { $0.status == "pending_payment" && $0.upgrade_from == quote.source_id }),
                  pending.offer_id == offer.id, pending.payment_method == method else { throw Failure.existing }
            order = pending
        }
        try order.check(offer, method: method, quote: quote)
        return order
    }

    public func check(_ order: Order, verify: Bool) async throws -> String {
        guard order.valid else { throw Failure.invalid }
        let result: Order
        if verify {
            let verification: Verification = try await request("orders/" + order.id + "/verify", body: Data("{}".utf8))
            result = verification.order
        } else {
            result = try await request("orders/" + order.id)
        }
        guard result.valid, result.id == order.id, result.offer_id == order.offer_id, result.plan_id == order.plan_id,
              result.amount_minor == order.amount_minor, result.currency == order.currency, result.duration_days == order.duration_days,
              result.payment_method == order.payment_method, result.upgrade_from == order.upgrade_from,
              result.upgrade_target_plan == order.upgrade_target_plan else { throw Failure.invalid }
        return result.status
    }
}
#endif
