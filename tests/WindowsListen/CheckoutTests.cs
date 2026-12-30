using System.Net;
using System.Text.Json;
using DingPin.Windows.Meeting.Services;

internal static class CheckoutTests
{
    private const string Catalog = """{"product_id":"tally","offers":[{"offer_id":"bundle","plan_id":"tally_pro","channel":"epay","currency":"CNY","amount_minor":3800,"duration_days":30,"purchasable":true,"payment_methods":["wxpay","unused"]},{"offer_id":"single","plan_id":"meeting_pro","channel":"epay","currency":"CNY","amount_minor":2600,"duration_days":30,"purchasable":true,"payment_methods":["alipay"]},{"offer_id":"agent","plan_id":"agent_pro","channel":"epay","currency":"CNY","amount_minor":2200,"duration_days":30,"purchasable":true,"payment_methods":["alipay"]}]}""";
    private const string Quote = """{"offer_id":"bundle","channel":"epay","currency":"CNY","amount_minor":800,"duration_days":30,"upgrade_seconds":1296000,"source_id":"193fd639-dd9d-4918-a612-9b145ae39f91","upgrade_target_plan":"meeting_pro","ends_at":"2099-01-01T00:00:00.345678Z"}""";
    private const string Order = """{"order_id":"ord_6d250dcb9c554938a672dc114e322e99","product_id":"tally","offer_id":"bundle","plan_id":"tally_pro","channel":"epay","payment_method":"wxpay","currency":"CNY","amount_minor":800,"duration_days":30,"upgrade_from":"193fd639-dd9d-4918-a612-9b145ae39f91","upgrade_target_plan":"meeting_pro","status":"pending_payment","checkout_url":"https://checkout.example.test/pay"}""";
    private const string Single = """{"order_id":"ord_00000000000000000000000000000010","product_id":"tally","offer_id":"single","plan_id":"meeting_pro","channel":"epay","payment_method":"alipay","currency":"CNY","amount_minor":2600,"duration_days":30,"status":"pending_payment","checkout_url":"file:///not-a-web-checkout"}""";
    private static readonly Guid Key = Guid.NewGuid();

    public static async Task RunAsync()
    {
        var handler = new Handler();
        using var http = new HttpClient(handler);
        var client = new MeetingCheckout(http, "https://cloud.example.test", "fixture");
        var offers = await client.OffersAsync(default);
        Check(offers.Select(o => o.OfferId).SequenceEqual(["single", "bundle"]));
        var single = await client.SubmitAsync(offers[0], "alipay", await client.PriceAsync(offers[0], default), Key, default);
        Check(single.Checkout == null && single.QrPayload == null && single.AmountMinor == 2600);
        var bundle = offers[1];
        Check(bundle.Methods.SequenceEqual(["wxpay"]));
        var upgrade = await client.PriceAsync(bundle, default);
        var order = await client.SubmitAsync(bundle, "wxpay", upgrade, Key, default);
        Check(order.Checkout?.Host == "checkout.example.test" && order.AmountMinor == 800);
        Check(await client.CheckAsync(order, false, default) == "pending_payment");
        Check(await client.CheckAsync(order, true, default) == "paid");
        handler.Existing = true;
        var recovered = await client.SubmitAsync(bundle, "wxpay", upgrade, Key, default);
        Check(recovered.OrderId == order.OrderId && recovered.Checkout == null && recovered.QrPayload == "weixin://payment");
        handler.Existing = false;
        handler.Queue = (409, """{"code":"upgrade_not_eligible"}""");
        Check((await client.PriceAsync(bundle, default)).Ineligible);
        handler.Queue = (503, """{"code":"payment_provider_unconfigured"}""");
        await RejectAsync("unavailable", () => client.PriceAsync(bundle, default));
        handler.Queue = (200, Quote.Replace("2099", "2020"));
        await RejectAsync("changed", () => client.PriceAsync(bundle, default));
        handler.Queue = (201, Order.Replace("800", "3800"));
        await RejectAsync("invalid", () => client.SubmitAsync(bundle, "wxpay", upgrade, Key, default));
        handler.Queue = (200, Single);
        await RejectAsync("invalid", () => client.CheckAsync(order, false, default));
        handler.Queue = (200, """{"product_id":"tally","offers":[]}""");
        Check((await client.OffersAsync(default)).Length == 0);
        Console.WriteLine("Meeting checkout: single plan, upgrade, verification, price and channel checks passed.");
    }

    private static void Check(bool condition)
    {
        if (!condition) throw new Exception("Unexpected checkout contract");
    }

    private static async Task RejectAsync(string key, Func<Task> action)
    {
        try { await action(); throw new Exception("Invalid checkout accepted"); }
        catch (MeetingCheckout.Failure error) when (error.Key == key) { }
    }

    private sealed class Handler : HttpMessageHandler
    {
        public (int Code, string Body)? Queue;
        public bool Existing;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            const string root = "https://cloud.example.test/v1/products/tally/";
            var url = request.RequestUri!.AbsoluteUri;
            Check(url.StartsWith(root, StringComparison.Ordinal) && request.Headers.Authorization?.Parameter == "fixture");
            var path = url[root.Length..];
            if (Existing && path == "orders")
            {
                if (request.Method == HttpMethod.Post)
                    return new HttpResponseMessage(HttpStatusCode.Conflict) { Content = new StringContent("""{"code":"upgrade_already_ordered"}""") };
                var stored = Order.Replace("https://checkout.example.test/pay", "weixin://payment");
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("{\"orders\":[" + stored + "]}") };
            }
            if (Queue is { } response) return new HttpResponseMessage((HttpStatusCode)response.Code) { Content = new StringContent(response.Body) };
            var body = path switch
            {
                "offers?platform=windows&scope=meeting&channel=epay" => Catalog,
                "upgrade-quote" => Quote,
                "orders/ord_6d250dcb9c554938a672dc114e322e99" when request.Method == HttpMethod.Get => Order,
                "orders/ord_6d250dcb9c554938a672dc114e322e99/verify" when request.Method == HttpMethod.Post =>
                    "{\"order\":" + Order.Replace("pending_payment", "paid") + "}",
                "orders" when request.Method == HttpMethod.Post => await SubmitAsync(request, ct),
                _ => throw new Exception("Wrong checkout endpoint")
            };
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(body) };
        }

        private static async Task<string> SubmitAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Check(request.Headers.GetValues("Idempotency-Key").Single() == Key.ToString());
            using var result = JsonDocument.Parse(await request.Content!.ReadAsStringAsync(ct));
            var body = result.RootElement;
            if (body.GetProperty("offer_id").GetString() == "single")
            {
                Check(!body.TryGetProperty("expected_amount_minor", out _) && !body.TryGetProperty("upgrade_from", out _));
                return Single;
            }
            Check(body.GetProperty("upgrade_from").GetString() == "193fd639-dd9d-4918-a612-9b145ae39f91");
            Check(body.GetProperty("expected_amount_minor").GetInt32() == 800);
            Check(body.GetProperty("payment_method").GetString() == "wxpay");
            return Order;
        }
    }
}
