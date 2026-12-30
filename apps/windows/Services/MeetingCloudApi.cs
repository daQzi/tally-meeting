using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace DingPin.Windows.Meeting.Services;

// Display only. Consent and entitlement are checked again before enabling either service.
internal enum MeetingCloudOption { Unavailable, Upgrade, Exhausted, Available }

internal sealed record MeetingCredits(long Remaining, long Limit, bool DailyWarning,
    int RealtimeRate, int OfflineRate, int FastPrice, int ProPrice,
    bool SpeechConfigured, bool AiConfigured, string[] SpeechProviders, string[] AiProviders)
{
    internal bool CanUseLive => Remaining > 0 && RealtimeRate > 0;
    internal bool CanUseFile => Remaining > 0 && OfflineRate > 0;
    internal bool CanUseAi => Remaining > 0 && (FastPrice > 0 || ProPrice > 0);

    internal static MeetingCloudOption Option(bool speech, MeetingMembership? plan, MeetingCredits? credits)
    {
        if (plan == null || credits == null || !(speech ? credits.SpeechConfigured : credits.AiConfigured))
            return MeetingCloudOption.Unavailable;
        if (!plan.Active || !(speech ? plan.Stt : plan.Ai)) return MeetingCloudOption.Upgrade;
        if (credits.Remaining <= 0) return MeetingCloudOption.Exhausted;
        var usable = speech ? credits.CanUseLive || credits.CanUseFile : credits.CanUseAi;
        return usable ? MeetingCloudOption.Available : MeetingCloudOption.Unavailable;
    }

    public static MeetingCredits Parse(JsonElement root)
    {
        var credits = root.GetProperty("credits");
        var rates = new Dictionary<string, int>();
        var speechProviders = new SortedSet<string>(StringComparer.Ordinal);
        var aiProviders = new SortedSet<string>(StringComparer.Ordinal);
        bool speechConfigured = false, aiConfigured = false;
        foreach (var model in root.GetProperty("data").EnumerateArray())
        {
            var id = model.GetProperty("id").GetString();
            if (id == null) continue;
            var enabled = model.GetProperty("enabled").GetBoolean();
            var service = model.TryGetProperty("service_enabled", out var flag) ? flag.GetBoolean() : enabled;
            if (!service) continue;
            var stt = id.StartsWith("tally-stt-", StringComparison.Ordinal);
            if (stt) speechConfigured = true;
            else aiConfigured = true;
            if (!enabled || !credits.GetProperty(stt ? "can_stt" : "can_ai").GetBoolean()) continue;
            if (model.TryGetProperty("provider_label", out var provider) && provider.GetString() is { Length: > 0 } label)
                (stt ? speechProviders : aiProviders).Add(label);
            if (model.TryGetProperty(stt ? "credits_per_minute" : "base_credits", out var rate))
                rates[id] = rate.GetInt32();
        }
        return new(credits.GetProperty("monthly_remaining").GetInt64(), credits.GetProperty("monthly_limit").GetInt64(),
            credits.TryGetProperty("daily_warning", out var warning) && warning.ValueKind == JsonValueKind.True,
            rates.GetValueOrDefault("tally-stt-realtime"), rates.GetValueOrDefault("tally-stt-offline"),
            rates.GetValueOrDefault("tally-fast"), rates.GetValueOrDefault("tally-pro"),
            speechConfigured, aiConfigured, speechProviders.ToArray(), aiProviders.ToArray());
    }
}

// Keep each request and all its retries tied to the account and feature that authorized it.
internal sealed record RecentUsage(string Model, DateTimeOffset CreatedAt, int Credits, string Status);

internal sealed record MeetingMembership(bool Ai, bool Stt, DateTimeOffset? Expires, bool Trial)
{
    public bool Active => (Ai || Stt) && (Expires == null || Expires > DateTimeOffset.UtcNow);

    internal static async Task ClaimTrialAsync(HttpClient http, string cloud, string token, CancellationToken ct)
    {
        if (!MeetingCloudApi.ValidOrigin(cloud) || string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException();
        using var request = new HttpRequestMessage(HttpMethod.Post, cloud.TrimEnd('/') + "/v1/products/tally/trials");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.Add("Idempotency-Key", Guid.NewGuid().ToString());
        request.Content = new StringContent(JsonSerializer.Serialize(new { offer_id = "meeting_trial" }), Encoding.UTF8, "application/json");
        using var response = await http.SendAsync(request, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
    }

    public static async Task<MeetingMembership> LoadAsync(HttpClient http, string cloud, string token, CancellationToken ct)
    {
        if (!MeetingCloudApi.ValidOrigin(cloud) || string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException();
        using var req = new HttpRequestMessage(HttpMethod.Get, cloud.TrimEnd('/') + "/v1/products/tally/entitlements?scope=meeting");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        using var response = await http.SendAsync(req, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false));
        var root = doc.RootElement;
        var active = root.GetProperty("status").GetString() is "active" or "trialing";
        var caps = root.GetProperty("capabilities");
        bool Has(string k) => active && caps.TryGetProperty(k, out var flag) && flag.ValueKind == JsonValueKind.True;
        return new(Has("meeting_cloud_ai"), Has("meeting_cloud_stt"),
            root.TryGetProperty("expires_at", out var exp) && exp.ValueKind != JsonValueKind.Null ? exp.GetDateTimeOffset() : null,
            root.TryGetProperty("trial_available", out var trial) && trial.ValueKind == JsonValueKind.True);
    }
}

internal sealed class MeetingCloudApi(HttpClient http, string cloudUrl, string token, Func<bool> isCurrent,
    Action<string, int>? charged = null)
{
    private int _speechCredits;
    public void OnSpeechCharge(string model, int amount)
    {
        if (amount > 0 && IsCurrent) charged?.Invoke(model, Interlocked.Add(ref _speechCredits, amount));
    }
    public bool IsCurrent => isCurrent();
    public static bool ValidOrigin(string url) => Uri.TryCreate(url, UriKind.Absolute, out var uri)
        && uri.Scheme == Uri.UriSchemeHttps && uri.UserInfo.Length == 0 && uri.Query.Length == 0 && uri.Fragment.Length == 0;

    private Uri Endpoint(string path)
    {
        if (!ValidOrigin(cloudUrl) || string.IsNullOrWhiteSpace(token) || !IsCurrent)
            throw new InvalidOperationException("Cloud session unavailable");
        return new Uri(cloudUrl.TrimEnd('/') + "/v1/products/tally/ai/v1/" + path);
    }

    private HttpRequestMessage Request(string path, HttpContent? body = null)
    {
        var req = new HttpRequestMessage(body == null ? HttpMethod.Get : HttpMethod.Post, Endpoint(path)) { Content = body };
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        if (body != null) req.Headers.Add("Idempotency-Key", Guid.NewGuid().ToString());
        return req;
    }

    public async Task<MeetingCredits> GetCreditsAsync(CancellationToken ct)
    {
        using var req = Request("models");
        using var response = await http.SendAsync(req, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false));
        return MeetingCredits.Parse(doc.RootElement);
    }

    public async Task<RecentUsage[]> GetUsageAsync(CancellationToken ct)
    {
        using var req = Request("usage");
        using var response = await http.SendAsync(req, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false));
        return doc.RootElement.GetProperty("items").EnumerateArray().Take(20).Select(i => new RecentUsage(
            i.GetProperty("model").GetString()!, i.GetProperty("created_at").GetDateTimeOffset(),
            i.GetProperty("credits").GetInt32(), i.GetProperty("status").GetString()!)).ToArray();
    }

    public async Task<string> ChatAsync(string model, string system, string user, int maxTokens, Action<string>? update, CancellationToken ct)
    {
        var body = JsonSerializer.Serialize(new
        {
            model, stream = true, max_tokens = Math.Clamp(maxTokens, 64, 4096),
            messages = new[] { new { role = "system", content = system }, new { role = "user", content = user } }
        });
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        using var req = Request("chat/completions", new StringContent(body, Encoding.UTF8, "application/json"));
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        using var response = await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        using var reader = new StreamReader(await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false));
        var answer = new StringBuilder();
        int? credits = null;
        while (await reader.ReadLineAsync(timeout.Token).ConfigureAwait(false) is { } line)
        {
            if (!IsCurrent) throw new OperationCanceledException();
            if (!line.StartsWith("data:", StringComparison.Ordinal)) continue;
            var data = line[5..].Trim();
            if (data.Length == 0) continue;
            if (data == "[DONE]")
            {
                var result = answer.ToString().Trim();
                if (result.Length == 0) throw new InvalidDataException();
                if (credits.HasValue) charged?.Invoke(model, credits.Value);
                return result;
            }
            using var part = JsonDocument.Parse(data);
            if (part.RootElement.TryGetProperty("error", out _)) throw new InvalidDataException();
            if (part.RootElement.TryGetProperty("credits_used", out var price) && price.TryGetInt32(out var amount) && amount >= 0)
                credits = amount;
            if (!part.RootElement.TryGetProperty("choices", out var choices) || choices.GetArrayLength() == 0 ||
                !choices[0].TryGetProperty("delta", out var delta) || !delta.TryGetProperty("content", out var content) ||
                content.ValueKind != JsonValueKind.String) continue;
            answer.Append(content.GetString());
            update?.Invoke(answer.ToString());
        }
        throw new EndOfStreamException(); // Never save a partial answer as a completed summary.
    }

    public async Task<JsonDocument> TranscribeAsync(byte[] wav, CancellationToken ct)
    {
        using var multipart = new MultipartFormDataContent();
        var audio = new ByteArrayContent(wav);
        audio.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
        multipart.Add(audio, "file", "audio.wav");
        multipart.Add(new StringContent("tally-stt-offline"), "model");
        multipart.Add(new StringContent("verbose_json"), "response_format");
        using var req = Request("audio/transcriptions", multipart);
        using var response = await http.SendAsync(req, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false));
        if (doc.RootElement.TryGetProperty("credits_used", out var amount) && amount.TryGetInt32(out var value))
            OnSpeechCharge("tally-stt-offline", value);
        return doc;
    }

    public async Task ConnectAsync(ClientWebSocket socket, CancellationToken ct)
    {
        var endpoint = Endpoint("audio/realtime");
        socket.Options.SetRequestHeader("Authorization", "Bearer " + token);
        // The shared custom CA callback recognizes HTTPS origins only. Keep the Upgrade on that
        // exact HTTPS endpoint, passing it to the same pinned, no-redirect client as SSE/uploads.
        using var invoker = new HttpMessageInvoker(new UpgradeHandler(http, endpoint));
        await socket.ConnectAsync(new UriBuilder(endpoint) { Scheme = "wss" }.Uri, invoker, ct).ConfigureAwait(false);
    }

    private sealed class UpgradeHandler(HttpClient client, Uri endpoint) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            request.RequestUri = endpoint;
            return client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct);
        }
    }
}
