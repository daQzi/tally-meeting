#if TALLY_OFFICIAL
import Foundation
import Testing
import TallyMeetingCore

struct MeetingCheckoutTests {
    private static let catalog = #"{"product_id":"tally","offers":[{"offer_id":"bundle","plan_id":"tally_pro","channel":"epay","currency":"CNY","amount_minor":3800,"duration_days":30,"purchasable":true,"payment_methods":["wxpay","unused"]},{"offer_id":"single","plan_id":"meeting_pro","channel":"epay","currency":"CNY","amount_minor":2600,"duration_days":30,"purchasable":true,"payment_methods":["alipay"]},{"offer_id":"agent","plan_id":"agent_pro","channel":"epay","currency":"CNY","amount_minor":2200,"duration_days":30,"purchasable":true,"payment_methods":["alipay"]}]}"#
    private static let source = "193fd639-dd9d-4918-a612-9b145ae39f91"
    private static let quote = #"{"offer_id":"bundle","channel":"epay","currency":"CNY","amount_minor":800,"duration_days":30,"upgrade_seconds":1296000,"source_id":"193fd639-dd9d-4918-a612-9b145ae39f91","upgrade_target_plan":"meeting_pro","ends_at":"2099-01-01T00:00:00.345678Z"}"#
    private static let order = #"{"order_id":"ord_6d250dcb9c554938a672dc114e322e99","product_id":"tally","offer_id":"bundle","plan_id":"tally_pro","channel":"epay","payment_method":"wxpay","currency":"CNY","amount_minor":800,"duration_days":30,"upgrade_from":"193fd639-dd9d-4918-a612-9b145ae39f91","upgrade_target_plan":"meeting_pro","status":"pending_payment","checkout_url":"https://checkout.example.test/pay"}"#

    private func client(_ handler: @escaping @Sendable (String, URLRequest) throws -> (Int, String)) -> MeetingCheckout {
        MeetingCheckout(cloud: "https://cloud.example.test", token: "fixture") { request in
            let url = try #require(request.url)
            #expect(url.host == "cloud.example.test")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            let path = String(url.absoluteString.dropFirst("https://cloud.example.test/v1/products/tally/".count))
            let (code, body) = try handler(path, request)
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func cloudTimestampsIncludeDateAndZone() throws {
        let whole = try #require(MeetingCloudTimestamp.parse("2099-01-01T00:00:00Z"))
        let fraction = try #require(MeetingCloudTimestamp.parse("2099-01-01T08:00:00.345678+08:00"))
        #expect(abs(fraction.timeIntervalSince(whole) - 0.345678) < 0.001)
        #expect(MeetingCloudTimestamp.parse("00:00:00.345678Z") == nil)
        #expect(MeetingCloudTimestamp.parse("invalid") == nil)
    }

    @Test func meetingCatalogUpgradeAndVerification() async throws {
        let key = UUID()
        let api = client { path, req in
            switch path {
            case "offers?platform=macos&scope=meeting&channel=epay": return (200, Self.catalog)
            case "upgrade-quote": return (200, Self.quote)
            case "orders":
                #expect(req.value(forHTTPHeaderField: "Idempotency-Key") == key.uuidString)
                let body = try #require(try JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any])
                #expect((body["upgrade_from"] as? String)?.lowercased() == Self.source)
                #expect(body["expected_amount_minor"] as? Int == 800)
                #expect(body["payment_method"] as? String == "wxpay")
                return (201, Self.order)
            case "orders/ord_6d250dcb9c554938a672dc114e322e99":
                #expect(req.httpMethod == "GET")
                return (200, Self.order)
            case "orders/ord_6d250dcb9c554938a672dc114e322e99/verify":
                #expect(req.httpMethod == "POST")
                return (200, "{\"order\":" + Self.order.replacingOccurrences(of: "pending_payment", with: "paid") + "}")
            default: throw URLError(.badURL)
            }
        }
        let offers = try await api.offers()
        #expect(offers.map(\.id) == ["single", "bundle"])
        #expect(try await api.price(offers[0]) == .regular)
        let offer = offers[1]
        #expect(offer.methods == ["wxpay"])
        let price = try await api.price(offer)
        let result = try await api.submit(offer, method: "wxpay", price: price, key: key)
        #expect(result.checkoutURL?.host == "checkout.example.test")
        #expect(try await api.check(result, verify: false) == "pending_payment")
        #expect(try await api.check(result, verify: true) == "paid")
    }

    @Test func recoverReservedUpgrade() async throws {
        let api = client { path, request in
            if path == "upgrade-quote" { return (200, Self.quote) }
            if path != "orders" { return (200, Self.catalog) }
            if request.httpMethod == "POST" { return (409, #"{"code":"upgrade_already_ordered"}"#) }
            let stored = Self.order.replacingOccurrences(of: "https://checkout.example.test/pay", with: "weixin://payment")
            return (200, "{\"orders\":[" + stored + "]}")
        }
        let offer = try await api.offers()[1]
        let price = try await api.price(offer)
        let order = try await api.submit(offer, method: "wxpay", price: price, key: UUID())
        #expect(order.checkoutURL == nil)
        #expect(order.qrPayload == "weixin://payment")
    }

    @Test func errorsCannotAuthorizeFullPriceOrAnotherOrder() async throws {
        let api = client { _, _ in (200, Self.catalog) }
        let offers = try await api.offers()
        let offer = offers[1]
        let rejected = client { _, _ in (409, #"{"code":"upgrade_not_eligible"}"#) }
        #expect(try await rejected.price(offer) == .ineligible)
        let unconfigured = client { _, _ in (503, #"{"code":"payment_provider_unconfigured"}"#) }
        await #expect(throws: MeetingCheckout.Failure.unavailable) { try await unconfigured.price(offer) }
        let expired = client { _, _ in (200, Self.quote.replacingOccurrences(of: "2099", with: "2020")) }
        await #expect(throws: MeetingCheckout.Failure.changed) { try await expired.price(offer) }
        let invalid = client { path, _ in
            if path == "upgrade-quote" { return (200, Self.quote) }
            return (201, Self.order.replacingOccurrences(of: "800", with: "3800"))
        }
        let price = try await invalid.price(offer)
        await #expect(throws: MeetingCheckout.Failure.invalid) {
            try await invalid.submit(offer, method: "wxpay", price: price, key: UUID())
        }
        let noChannel = client { _, _ in (200, #"{"product_id":"tally","offers":[]}"#) }
        #expect(try await noChannel.offers().isEmpty)
    }
}
#endif
