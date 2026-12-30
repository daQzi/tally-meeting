#if TALLY_OFFICIAL
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DingPin.Windows.Meeting.Services;

internal sealed class MeetingCheckout(HttpClient http, string cloud, string token)
{
    internal sealed class Failure(string key) : Exception(key)
    {
        public string Key { get; } = key;
    }

    internal sealed record Offer(string OfferId, string PlanId, string Currency, string Channel, int DurationDays,
        int AmountMinor, bool Purchasable, string[]? PaymentMethods)
    {
        public bool Bundle => PlanId == "tally_pro";
        public string[] Methods => (PaymentMethods ?? []).Where(s => s is "alipay" or "wxpay" or "qqpay").Distinct().ToArray();
        public bool Valid => (Bundle || PlanId == "meeting_pro") && Channel == "epay" && Purchasable &&
            !string.IsNullOrWhiteSpace(OfferId) && Currency == "CNY" && DurationDays > 0 && AmountMinor > 0 && Methods.Length > 0;
    }

    internal sealed record Quote(string OfferId, string Channel, string Currency, string UpgradeTargetPlan,
        Guid SourceId, int DurationDays, int AmountMinor, int UpgradeSeconds, DateTimeOffset EndsAt)
    {
        public void Check(Offer offer)
        {
            if (!offer.Bundle || OfferId != offer.OfferId || Channel != offer.Channel || Currency != offer.Currency ||
                UpgradeTargetPlan is not ("agent_pro" or "meeting_pro") || SourceId == Guid.Empty || DurationDays != offer.DurationDays ||
                AmountMinor <= 0 || AmountMinor >= offer.AmountMinor || UpgradeSeconds <= 0 || EndsAt <= DateTimeOffset.UtcNow)
                throw new Failure("changed");
        }
    }

    internal sealed record Price(bool Ineligible = false, Quote? Upgrade = null);

    internal sealed record Order(string OrderId, string OfferId, string ProductId, string PlanId, string Channel,
        string Currency, string Status, int AmountMinor, int DurationDays, string? PaymentMethod, string? CheckoutUrl,
        string? QrCodeUrl, string? UpgradeTargetPlan, Guid? UpgradeFrom)
    {
        public Uri? Checkout => Uri.TryCreate(CheckoutUrl, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps &&
            uri.Host.Length > 0 && uri.UserInfo.Length == 0 ? uri : null;
        public string? QrPayload
        {
            get
            {
                if (!string.IsNullOrWhiteSpace(QrCodeUrl) && Encoding.UTF8.GetByteCount(QrCodeUrl) <= 2000) return QrCodeUrl;
                if (!Uri.TryCreate(CheckoutUrl, UriKind.Absolute, out var uri) || Encoding.UTF8.GetByteCount(CheckoutUrl) > 2000) return null;
                return (PaymentMethod, uri.Scheme) switch
                {
                    ("wxpay", "weixin") or ("alipay", "alipays" or "alipay") or ("qqpay", "mqqapi") => CheckoutUrl,
                    _ => null,
                };
            }
        }
        public bool Valid => OrderId is { Length: 36 } && OrderId.StartsWith("ord_", StringComparison.Ordinal) &&
            Guid.TryParseExact(OrderId[4..], "N", out _) && ProductId == "tally" && Channel == "epay";
        public void Check(Offer offer, string method, Quote? quote)
        {
            if (!Valid || OfferId != offer.OfferId || PlanId != offer.PlanId || Currency != offer.Currency ||
                PaymentMethod != method || DurationDays != offer.DurationDays || AmountMinor != (quote?.AmountMinor ?? offer.AmountMinor) ||
                UpgradeFrom != quote?.SourceId || UpgradeTargetPlan != quote?.UpgradeTargetPlan) throw new Failure("invalid");
        }
    }

    private sealed record Catalog(string ProductId, Offer[] Offers);
    private sealed record Verification(Order Order);
    private sealed record History(Order[] Orders);
    private sealed record ErrorBody(string? Code);
    private sealed class NotEligible : Exception { }
    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    private async Task<T> RequestAsync<T>(string path, CancellationToken ct, object? body = null, Guid? key = null) where T : class
    {
        if (!MeetingCloudApi.ValidOrigin(cloud) || string.IsNullOrWhiteSpace(token)) throw new Failure("session");
        using var req = new HttpRequestMessage(body == null ? HttpMethod.Get : HttpMethod.Post,
            cloud.TrimEnd('/') + "/v1/products/tally/" + path);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        if (body != null) req.Content = new StringContent(JsonSerializer.Serialize(body, Json), Encoding.UTF8, "application/json");
        if (key != null) req.Headers.Add("Idempotency-Key", key.ToString());
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(15));
        using var resp = await http.SendAsync(req, timeout.Token).ConfigureAwait(false);
        var bytes = await resp.Content.ReadAsByteArrayAsync(timeout.Token).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        if (resp.IsSuccessStatusCode) return JsonSerializer.Deserialize<T>(bytes, Json) ?? throw new Failure("invalid");
        if ((int)resp.StatusCode == 401) throw new Failure("session");
        var error = JsonSerializer.Deserialize<ErrorBody>(bytes, Json);
        switch (error?.Code)
        {
            case "upgrade_not_eligible" or "membership_overlap" when path == "upgrade-quote" && (int)resp.StatusCode == 409:
                throw new NotEligible();
            case "upgrade_not_eligible" or "membership_overlap" or "upgrade_quote_changed" or "offer_not_found": throw new Failure("changed");
            case "payment_provider_unconfigured" or "orders_temporarily_paused" or "payment_method_not_supported": throw new Failure("unavailable");
            case "upgrade_already_ordered": throw new Failure("existing");
            default: throw new Failure("failed");
        }
    }

    public async Task<Offer[]> OffersAsync(CancellationToken ct)
    {
        var result = await RequestAsync<Catalog>("offers?platform=windows&scope=meeting&channel=epay", ct);
        var offers = result.Offers.Where(o => o.Valid).OrderBy(o => o.Bundle).ToArray();
        if (result.ProductId != "tally" || offers.Select(o => o.OfferId).Distinct().Count() != offers.Length) throw new Failure("invalid");
        return offers;
    }

    public async Task<Price> PriceAsync(Offer offer, CancellationToken ct)
    {
        if (!offer.Valid) throw new Failure("invalid");
        if (!offer.Bundle) return new Price();
        try
        {
            var quote = await RequestAsync<Quote>("upgrade-quote", ct, new { offer.OfferId, offer.Channel });
            quote.Check(offer);
            return new Price(Upgrade: quote);
        }
        catch (NotEligible) { return new Price(Ineligible: true); }
    }

    public async Task<Order> SubmitAsync(Offer offer, string method, Price price, Guid key, CancellationToken ct)
    {
        var quote = price.Upgrade;
        if (!offer.Valid || !offer.Methods.Contains(method) || offer.Bundle != (price.Ineligible || quote != null))
            throw new Failure("invalid");
        quote?.Check(offer);
        var body = new { offer.OfferId, offer.Channel, payment_method = method, device = "pc",
            upgrade_from = quote?.SourceId, expected_amount_minor = quote?.AmountMinor };
        Order order;
        try { order = await RequestAsync<Order>("orders", ct, body, key); }
        catch (Failure error) when (error.Key == "existing" && quote != null)
        {
            var history = await RequestAsync<History>("orders", ct);
            var pending = history.Orders.FirstOrDefault(o => o.Status == "pending_payment" && o.UpgradeFrom == quote.SourceId);
            if (pending == null || pending.OfferId != offer.OfferId || pending.PaymentMethod != method) throw;
            order = pending;
        }
        order.Check(offer, method, quote);
        return order;
    }

    public async Task<string> CheckAsync(Order order, bool verify, CancellationToken ct)
    {
        if (!order.Valid) throw new Failure("invalid");
        var path = "orders/" + order.OrderId;
        var result = verify ? (await RequestAsync<Verification>(path + "/verify", ct, new {})).Order : await RequestAsync<Order>(path, ct);
        if (!result.Valid || result.OrderId != order.OrderId || result.OfferId != order.OfferId || result.PlanId != order.PlanId ||
            result.AmountMinor != order.AmountMinor || result.Currency != order.Currency || result.DurationDays != order.DurationDays ||
            result.PaymentMethod != order.PaymentMethod || result.UpgradeFrom != order.UpgradeFrom || result.UpgradeTargetPlan != order.UpgradeTargetPlan)
            throw new Failure("invalid");
        return result.Status;
    }
}
#endif
