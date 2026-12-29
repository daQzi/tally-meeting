using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.Mail;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

/// <summary>
/// Native Windows client for Tally Cloud.
/// All HTTPS calls route through pinned TLS using optional custom CA strictly for configured origins.
/// Manages sign-in, DPAPI token storage, Pro redeem-code activation, bound-host heartbeats,
/// and 35-second Pro hosted relay lease renewals.
/// </summary>
public sealed class CloudAccountService : IDisposable
{
    private const string AccessTokenKey = "tally_cloud_access_token";
    private const string CloudDeviceIdKey = "tally_cloud_device_id";
    private const string InstallationIdKey = "tally_cloud_installation_id";
    private const string UserProfileKey = "tally_cloud_user_profile";
    private const string CachedEntitlementKey = "tally_cloud_live_entitlement_v2";

    private static readonly Regex UsernameRegex = new("^[A-Za-z0-9_]{4,32}$", RegexOptions.Compiled);

    private readonly DpapiSecretStore _secrets;
    private readonly string _installationId;
    private readonly bool _enableHostSync;
    private readonly CloudHttpRequestHandler _httpHandler;

    private string _accessToken = string.Empty;
    private string _cloudDeviceId = string.Empty;
    private string _boundHostId = string.Empty;
    private string _activeRelayTicket = string.Empty;
    private int _renewingRelay;
    private sealed class RelayFailure(bool expired) : Exception
    {
        public bool Expired { get; } = expired;
    }
    private CancellationTokenSource? _lifecycleCts;

    public CloudConfig Config { get; }
    public CloudUserProfile? User { get; private set; }
    public EntitlementPayload Entitlement { get; private set; } = EntitlementPayload.FreeFallback();
    public bool IsOfflineGrace { get; private set; }
    public string PlanExpiresAtText { get; private set; } = string.Empty;
    public string LatestBindingCode { get; private set; } = string.Empty;
    public RelayTokenResponse? RelayToken { get; private set; }
    public List<CloudDeviceItem> SyncedDevices { get; private set; } = new();
    public List<CloudOfferItem> Offers { get; private set; } = new();
    public List<CloudOfferItem> EpayOffers => Offers.Where(o => o.IsEpay).ToList();
    public CloudRedemptionPortalConfig RedemptionPortal { get; private set; } = new();
    public CloudOrderResponse? ActiveCheckoutOrder { get; private set; }
    public bool TrialAvailable { get; private set; }
    public int MaxBoundHosts { get; private set; } = 1;
    public int ActiveHostCount { get; private set; }
    public string CurrentHostQuotaState { get; private set; } = "active";
    public HostQuotaExceededInfo? PendingHostQuotaExceeded { get; private set; }
    public List<CloudRedeemRecord> RedeemHistory { get; private set; } = new();

    public Func<CloudDeviceRegistration>? DeviceRegistrationProvider { get; set; }
    public Func<bool>? IsHostRunningProvider { get; set; }
    public event Action? StateChanged;
    public CloudNetworkConfig? LatestNetworkConfig { get; private set; }
    public event Action<RelayTokenResponse?>? RelayTokenUpdated;
    public event Action<CloudNetworkConfig>? CloudNetworkConfigUpdated;
    public event Action? CloudSessionCleared;
    public event Action<string, string>? CloudAuthContextUpdated;

    public bool EnableHostSync => _enableHostSync;
    public bool IsFeatureEnabled => Config.IsEnabled;
    public bool IsAuthenticated => User is not null && !string.IsNullOrEmpty(_accessToken);
    public bool RequiresLoginGate => IsFeatureEnabled && !IsAuthenticated;
    public bool IsPro => string.Equals(Entitlement.Plan, "pro", StringComparison.OrdinalIgnoreCase);
    public bool IsCurrentHostFrozen => string.Equals(CurrentHostQuotaState, "frozen_over_quota", StringComparison.OrdinalIgnoreCase);
    public int EffectiveMaxBoundHosts => Math.Max(1, Math.Max(MaxBoundHosts, Entitlement.Limits?.MaxSyncedHosts ?? 1));
    public string BoundHostId => _boundHostId;
    public string ManagedAiBaseUrl => IsFeatureEnabled ? $"{Config.NormalizedCloudUrl}/v1/tally/ai/v1" : string.Empty;
    public string CurrentAccessToken => _accessToken;

    public CloudAccountService(
        DpapiSecretStore secrets,
        CloudConfig? overrideConfig = null,
        bool enableHostSync = true,
        CloudHttpRequestHandler? httpHandler = null)
    {
        _secrets = secrets;
        _enableHostSync = enableHostSync;
        _httpHandler = httpHandler ?? PinnedCaCloudTransport.SendAsync;
        Config = overrideConfig ?? PinnedCaCloudTransport.LoadDefaultCloudConfig();
        _installationId = LoadOrCreateInstallationId();
        RestorePersistedSession();
    }

    private string LoadOrCreateInstallationId()
    {
        var saved = _secrets.GetSecret(InstallationIdKey);
        if (!string.IsNullOrWhiteSpace(saved)) return saved.Trim();
        var fresh = $"win-{Guid.NewGuid():N}";
        _secrets.SetSecret(InstallationIdKey, fresh);
        return fresh;
    }

    public void StartBackgroundLifecycle()
    {
        if (!IsFeatureEnabled) return;
        StopBackgroundLifecycle();
        var cts = new CancellationTokenSource();
        _lifecycleCts = cts;
        _ = Task.Run(() => RunLifecycleLoopAsync(cts.Token), cts.Token);
    }

    public void StopBackgroundLifecycle()
    {
        try { _lifecycleCts?.Cancel(); } catch { }
        _lifecycleCts?.Dispose();
        _lifecycleCts = null;
    }

    private async Task RunLifecycleLoopAsync(CancellationToken ct)
    {
        var tick = 0;
        var consecutiveLeaseFailures = 0;
        while (!ct.IsCancellationRequested)
        {
            var nextDelaySeconds = 35;
            if (IsAuthenticated)
            {
                if (tick == 0 || tick % 10 == 0)
                {
                    await SyncAccountStateSilentlyAsync();
                }
                else if (_enableHostSync)
                {
                    await SendBoundHostHeartbeatIfBoundAsync();
                    var ttl = await RefreshRelayLeaseCoreAsync(ct);
                    var wantsRelay = (IsHostRunningProvider?.Invoke() ?? true)
                        && (Entitlement.Features?.ProRelay ?? false)
                        && !string.IsNullOrWhiteSpace(_boundHostId);
                    if (ttl is int grantedTtl)
                    {
                        consecutiveLeaseFailures = 0;
                        nextDelaySeconds = Math.Clamp(grantedTtl / 3, 25, 55);
                    }
                    else if (wantsRelay)
                    {
                        nextDelaySeconds = consecutiveLeaseFailures >= 3 ? 55 : 5 * (1 << consecutiveLeaseFailures);
                        consecutiveLeaseFailures++;
                    }
                }
            }
            tick++;
            try { await Task.Delay(TimeSpan.FromSeconds(nextDelaySeconds), ct); }
            catch (OperationCanceledException) { break; }
        }
    }

    // --- Sign-in ---

    public sealed record SignInMethods(bool Password, bool EmailPassword, bool EmailCode, string[] Providers);

    public async Task<SignInMethods> GetSignInMethodsAsync(CancellationToken ct)
    {
        EnsureConfigured();
        var (status, raw, _) = await _httpHandler("GET", Config.NormalizedCloudUrl + "/v1/auth/methods",
            new Dictionary<string, string>(), null, 10000, ct);
        ct.ThrowIfCancellationRequested();
        if (status == 404) return new(true, false, false, Array.Empty<string>());
        if (status != 200) throw SignInUnavailable();
        using var doc = JsonDocument.Parse(raw);
        var root = doc.RootElement;
        bool Flag(string name) => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;
        var providers = root.TryGetProperty("oauth", out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().Select(p => p.GetString()).OfType<string>().Where(IsOAuthProvider).Distinct().ToArray()
            : Array.Empty<string>();
        if (!Flag("password") && !Flag("email") && providers.Length == 0) throw SignInUnavailable();
        return new(Flag("password"), Flag("email_password"), Flag("email"), providers);
    }

    private static bool IsOAuthProvider(string provider) => provider is "google" or "github" or "linuxdo";

    private static InvalidOperationException SignInUnavailable() => new(L10nService.Instance["cloud.login.unavailable"]);

    private static string CheckedEmail(string value)
    {
        var email = value.Trim();
        if (email.Length > 254 || !MailAddress.TryCreate(email, out var parsed) || parsed.Address != email || !parsed.Host.Contains('.'))
            throw new InvalidOperationException(L10nService.Instance["cloud.login.invalid_email"]);
        return email;
    }

    public Task RegisterWithPasswordAsync(string username, string password, CancellationToken ct = default) =>
        AuthenticateAsync("/v1/auth/register", username, password, ct);

    public Task LoginWithPasswordAsync(string username, string password, CancellationToken ct = default) =>
        AuthenticateAsync("/v1/auth/login", username, password, ct);

    private async Task AuthenticateAsync(string path, string username, string password, CancellationToken ct)
    {
        EnsureConfigured();
        var cleanUser = (username ?? string.Empty).Trim();
        if (cleanUser.Contains('@')) cleanUser = CheckedEmail(cleanUser);
        else if (!UsernameRegex.IsMatch(cleanUser))
            throw new InvalidOperationException("用户名需为 4-32 位字母、数字或下划线。");
        var isRegister = path.EndsWith("/register", StringComparison.OrdinalIgnoreCase);
        if (isRegister)
        {
            if (string.IsNullOrEmpty(password) || password.Length < 6 || password.Length > 18)
                throw new InvalidOperationException("密码长度需为 6-18 位字符。");
        }
        else
        {
            if (string.IsNullOrEmpty(password) || password.Length < 6)
                throw new InvalidOperationException("密码长度至少 6 位字符。");
        }

        var payload = DeviceLoginBody();
        payload["username"] = cleanUser;
        payload["password"] = password;
        var response = await SendRawAsync("POST", path, payload, false, null, ct);
        await CompleteSignInAsync(response, cleanUser, ct);
    }

    private Dictionary<string, string> DeviceLoginBody()
    {
        var device = DeviceRegistrationProvider?.Invoke();
        return new()
        {
            ["client_id"] = "tally.windows",
            ["installation_id"] = _installationId,
            ["device_name"] = string.IsNullOrWhiteSpace(device?.DeviceName) ? Environment.MachineName : device.DeviceName,
            ["app_version"] = string.IsNullOrWhiteSpace(device?.AppVersion) ? "1.0.2" : device.AppVersion
        };
    }

    public async Task<int> RequestEmailCodeAsync(string email, CancellationToken ct)
    {
        EnsureConfigured();
        var raw = await SendRawAsync("POST", "/v1/auth/otp", new { email = CheckedEmail(email), client_id = "tally.windows" }, false, null, ct);
        using var doc = JsonDocument.Parse(raw);
        if (!doc.RootElement.GetProperty("ok").GetBoolean()) throw SignInUnavailable();
        return doc.RootElement.TryGetProperty("retry_after_seconds", out var delay) ? Math.Clamp(delay.GetInt32(), 1, 3600) : 60;
    }

    public async Task LoginWithEmailCodeAsync(string email, string code, CancellationToken ct)
    {
        EnsureConfigured();
        if (code.Length is not (6 or 8) || !code.All(char.IsAsciiDigit))
            throw new InvalidOperationException(L10nService.Instance["cloud.login.invalid_code"]);
        var payload = DeviceLoginBody();
        payload["email"] = CheckedEmail(email);
        payload["code"] = code;
        var raw = await SendRawAsync("POST", "/v1/auth/verify", payload, false, null, ct);
        await CompleteSignInAsync(raw, payload["email"], ct);
    }

    private static Uri CheckedAuthorizationUri(string origin, string? value)
    {
        if (!Uri.TryCreate(origin, UriKind.Absolute, out var cloud) ||
            !Uri.TryCreate(value, UriKind.Absolute, out var authorization) ||
            authorization.Scheme != Uri.UriSchemeHttps || cloud.Scheme != Uri.UriSchemeHttps ||
            !string.Equals(authorization.IdnHost, cloud.IdnHost, StringComparison.OrdinalIgnoreCase) ||
            authorization.Port != cloud.Port || authorization.UserInfo.Length != 0 ||
            authorization.Query.Length != 0 || authorization.Fragment.Length != 0 ||
            !Regex.IsMatch(authorization.AbsolutePath, @"^/v1/auth/oauth/authorize/[A-Za-z0-9_-]{43}$"))
            throw SignInUnavailable();
        return authorization;
    }

    public async Task LoginWithBrowserAsync(string provider, Action<Uri> openBrowser, CancellationToken ct)
    {
        EnsureConfigured();
        if (!IsOAuthProvider(provider)) throw SignInUnavailable();
        var payload = DeviceLoginBody();
        payload["provider"] = provider;
        var start = await SendRawAsync("POST", "/v1/auth/oauth/start", payload, false, null, ct);
        using var doc = JsonDocument.Parse(start);
        var root = doc.RootElement;
        var uri = CheckedAuthorizationUri(Config.NormalizedCloudUrl, root.GetProperty("authorization_url").GetString());
        var pollToken = root.GetProperty("poll_token").GetString();
        var expires = root.GetProperty("expires_in").GetInt32();
        var interval = root.GetProperty("interval").GetInt32();
        if (string.IsNullOrWhiteSpace(pollToken) || expires <= 0 || interval <= 0 || interval > expires)
            throw SignInUnavailable();
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(TimeSpan.FromSeconds(Math.Min(300, expires)));
        ct.ThrowIfCancellationRequested();
        openBrowser(uri);
        try
        {
            while (true)
            {
                await Task.Delay(TimeSpan.FromSeconds(Math.Max(2, interval)), deadline.Token);
                var raw = await SendRawAsync("POST", "/v1/auth/oauth/poll", new { poll_token = pollToken }, false, null, deadline.Token);
                using var poll = JsonDocument.Parse(raw);
                if (poll.RootElement.TryGetProperty("pending", out var pending) && pending.ValueKind == JsonValueKind.True) continue;
                await CompleteSignInAsync(raw, provider == "linuxdo" ? "LINUX DO" : provider == "google" ? "Google" : "GitHub", deadline.Token);
                return;
            }
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new InvalidOperationException(L10nService.Instance["cloud.login.expired"]);
        }
    }

    private async Task CompleteSignInAsync(string respRaw, string cleanUser, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();

        using var doc = JsonDocument.Parse(respRaw);
        var root = doc.RootElement;
        var token = root.TryGetProperty("token", out var tokEl) ? (tokEl.GetString() ?? string.Empty) : string.Empty;
        var accountId = root.TryGetProperty("account_id", out var accEl) ? (accEl.GetString() ?? string.Empty) : string.Empty;
        var deviceId = root.TryGetProperty("device_id", out var devEl) ? (devEl.GetString() ?? string.Empty) : string.Empty;
        if (string.IsNullOrWhiteSpace(token) || string.IsNullOrWhiteSpace(accountId) || string.IsNullOrWhiteSpace(deviceId))
            throw SignInUnavailable();

        _accessToken = token;
        _cloudDeviceId = deviceId;
        User = new CloudUserProfile(Id: accountId, DisplayName: cleanUser, Identifier: cleanUser);
        _secrets.SetSecret(AccessTokenKey, _accessToken);
        _secrets.SetSecret(CloudDeviceIdKey, _cloudDeviceId);
        _secrets.SetSecret(UserProfileKey, JsonSerializer.Serialize(User));
        CloudAuthContextUpdated?.Invoke(Config.NormalizedCloudUrl, _accessToken);
        StateChanged?.Invoke();

        await SyncAccountStateSilentlyAsync();
    }

    // --- Pro Redeem Code (`POST /v1/products/tally/redemptions`) ---

    public async Task<RedeemCodeResponse> RedeemCodeAsync(string rawCode, CancellationToken ct = default)
    {
        EnsureConfigured();
        var normalized = RedeemCodeNormalizer.Normalize(rawCode);
        if (normalized.Length < 10) throw new InvalidOperationException("请输入完整的兑换卡密（TALLY-PRO-...）。");

        var raw = await SendRawAsync(
            "POST",
            "/v1/products/tally/redemptions",
            new { code = normalized },
            authenticated: true,
            extraHeaders: new Dictionary<string, string> { ["Idempotency-Key"] = Guid.NewGuid().ToString() },
            ct);

        ApplyLiveEntitlementJson(raw);
        var label = string.IsNullOrWhiteSpace(PlanExpiresAtText)
            ? "Pro 会员已生效"
            : $"Pro 会员已生效（有效期至 {PlanExpiresAtText}）";
        RedeemHistory.Insert(0, new CloudRedeemRecord(
            Code: normalized,
            RewardKind: "pro_duration",
            RewardLabel: label,
            RedeemedAtMs: DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()));
        await RefreshRelayLeaseSilentlyAsync();
        StateChanged?.Invoke();
        return new RedeemCodeResponse(
            Ok: true,
            Code: normalized,
            RewardKind: "pro_duration",
            RewardLabel: label,
            RelayToken: RelayToken);
    }

    public async Task<string?> CreateHostBindingCodeAsync(CancellationToken ct = default)
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return null;
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || string.IsNullOrWhiteSpace(reg.EndpointId) || reg.EndpointId.Length != 64)
            return null;

        try
        {
            var directAddrs = string.IsNullOrWhiteSpace(reg.LanHint) ? Array.Empty<string>() : new[] { reg.LanHint };
            var tsIp = string.IsNullOrWhiteSpace(reg.TailscaleIp) ? null : reg.TailscaleIp;
            var devCode = string.IsNullOrWhiteSpace(reg.DeviceCode) ? null : reg.DeviceCode;
            var raw = await SendRawAsync("POST", "/v1/products/tally/hosts/binding-codes", new
            {
                network_mode = "tally",
                endpoint_id = reg.EndpointId,
                host_auth_version = 1,
                connection_hints = new { direct_addrs = directAddrs, tailscale_ip = tsIp, device_code = devCode }
            }, authenticated: true, extraHeaders: null, ct);

            using var doc = JsonDocument.Parse(raw);
            if (doc.RootElement.TryGetProperty("binding_code", out var bcEl))
            {
                var bc = bcEl.GetString() ?? string.Empty;
                if (!string.IsNullOrWhiteSpace(bc))
                {
                    LatestBindingCode = bc;
                    StateChanged?.Invoke();
                    return bc;
                }
            }
        }
        catch { }
        return null;
    }

    public async Task SyncAccountStateSilentlyAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return;
        try
        {
            var meRaw = await SendRawAsync("GET", "/v1/me", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(meRaw);
            var root = doc.RootElement;
            var accountId = root.TryGetProperty("account_id", out var a) ? (a.GetString() ?? User?.Id ?? "") : (User?.Id ?? "");
            var masked = root.TryGetProperty("masked_email", out var m) ? (m.GetString() ?? User?.Identifier ?? "") : (User?.Identifier ?? "");
            if (root.TryGetProperty("current_device_id", out var d) && !string.IsNullOrWhiteSpace(d.GetString()))
            {
                _cloudDeviceId = d.GetString()!;
                _secrets.SetSecret(CloudDeviceIdKey, _cloudDeviceId);
            }
            User = new CloudUserProfile(Id: accountId, DisplayName: masked, Identifier: masked);
            _secrets.SetSecret(UserProfileKey, JsonSerializer.Serialize(User));
        }
        catch { }

        try
        {
            var entRaw = await SendRawAsync("GET", "/v1/products/tally/entitlements", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            ApplyLiveEntitlementJson(entRaw);
        }
        catch { }

        await FetchOffersSilentlyAsync();

        CloudAuthContextUpdated?.Invoke(Config.NormalizedCloudUrl, _accessToken);
        if (_enableHostSync)
        {
            await EnsureHostSelfRegisteredAsync();
            await RefreshDevicesAndHostsSilentlyAsync();
            await SendBoundHostHeartbeatIfBoundAsync();
            await RefreshRelayLeaseSilentlyAsync();
        }
        StateChanged?.Invoke();
    }

    public async Task FetchOffersSilentlyAsync(CancellationToken ct = default)
    {
        if (!IsFeatureEnabled) return;
        try
        {
            var raw = await SendRawAsync(
                "GET",
                "/v1/products/tally/offers?platform=windows",
                body: null,
                authenticated: false,
                extraHeaders: null,
                ct);
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            if (root.TryGetProperty("offers", out var offersEl) && offersEl.ValueKind == JsonValueKind.Array)
            {
                var parsedOffers = JsonSerializer.Deserialize<List<CloudOfferItem>>(offersEl.GetRawText()) ?? new List<CloudOfferItem>();
                Offers = parsedOffers;
            }
            if (root.TryGetProperty("redemption_portal", out var portalEl) && portalEl.ValueKind == JsonValueKind.Object)
            {
                var parsedPortal = JsonSerializer.Deserialize<CloudRedemptionPortalConfig>(portalEl.GetRawText());
                if (parsedPortal is not null)
                {
                    RedemptionPortal = parsedPortal with
                    {
                        PurchaseUrl = (parsedPortal.PurchaseUrl ?? string.Empty).Trim(),
                        ButtonLabel = string.IsNullOrWhiteSpace(parsedPortal.ButtonLabel) ? "前往购买卡密" : parsedPortal.ButtonLabel.Trim(),
                        GuideText = string.IsNullOrWhiteSpace(parsedPortal.GuideText)
                            ? "在发卡页下单付款后复制 Pro 兑换码，返回此处粘贴即可秒级激活 Pro。"
                            : parsedPortal.GuideText.Trim()
                    };
                }
            }
            else
            {
                RedemptionPortal = new CloudRedemptionPortalConfig();
            }
            StateChanged?.Invoke();
        }
        catch { }
    }

    public async Task<bool> ClaimFreeTrialAsync(CancellationToken ct = default)
    {
        EnsureConfigured();
        if (!IsAuthenticated) throw new InvalidOperationException("请先登录账号。");
        await SendRawAsync(
            "POST",
            "/v1/products/tally/trials",
            new { offer_id = "trial" },
            authenticated: true,
            extraHeaders: new Dictionary<string, string> { ["Idempotency-Key"] = Guid.NewGuid().ToString() },
            ct);
        TrialAvailable = false;
        await SyncAccountStateSilentlyAsync();
        return IsPro;
    }

    public async Task<CloudOrderResponse> CreateEpayOrderAsync(
        string offerId,
        string paymentMethod,
        CancellationToken ct = default)
    {
        EnsureConfigured();
        if (!IsAuthenticated) throw new InvalidOperationException("请先登录账号。");
        var raw = await SendRawAsync(
            "POST",
            "/v1/products/tally/orders",
            new { offer_id = offerId, channel = "epay", payment_method = paymentMethod, device = "pc" },
            authenticated: true,
            extraHeaders: new Dictionary<string, string> { ["Idempotency-Key"] = Guid.NewGuid().ToString() },
            ct);
        var order = JsonSerializer.Deserialize<CloudOrderResponse>(raw)
            ?? throw new InvalidOperationException("创建订单失败，服务端返回异常。");
        ActiveCheckoutOrder = order;
        StateChanged?.Invoke();
        return order;
    }

    public async Task<bool> VerifyOrderPaymentAsync(string orderId, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(orderId)) return false;
        EnsureConfigured();
        var raw = await SendRawAsync(
            "POST",
            $"/v1/products/tally/orders/{Uri.EscapeDataString(orderId.Trim())}/verify",
            new { },
            authenticated: true,
            extraHeaders: null,
            ct);
        using var doc = JsonDocument.Parse(raw);
        var paid = doc.RootElement.TryGetProperty("order", out var ordEl)
            && ordEl.TryGetProperty("status", out var stEl)
            && string.Equals(stEl.GetString(), "paid", StringComparison.OrdinalIgnoreCase);
        if (paid)
        {
            ActiveCheckoutOrder = null;
            await SyncAccountStateSilentlyAsync();
            return true;
        }
        return false;
    }

    public async Task<bool> SyncOrderPaidSilentAsync(string orderId, CancellationToken ct = default)
    {
        try
        {
            return await VerifyOrderPaymentAsync(orderId, ct);
        }
        catch
        {
            return false;
        }
    }

    public void ClearActiveCheckoutOrder()
    {
        ActiveCheckoutOrder = null;
        StateChanged?.Invoke();
    }

    public async Task EnsureHostSelfRegisteredAsync(string? replaceHostId = null)
    {
        if (!_enableHostSync || !IsFeatureEnabled || !IsAuthenticated) return;
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || string.IsNullOrWhiteSpace(reg.EndpointId) || reg.EndpointId.Length != 64) return;
        try
        {
            var directAddrs = string.IsNullOrWhiteSpace(reg.LanHint) ? Array.Empty<string>() : new[] { reg.LanHint };
            var tsIp = string.IsNullOrWhiteSpace(reg.TailscaleIp) ? null : reg.TailscaleIp;
            var devCode = string.IsNullOrWhiteSpace(reg.DeviceCode) ? null : reg.DeviceCode;
            var payload = new Dictionary<string, object?>
            {
                ["endpoint_id"] = reg.EndpointId,
                ["display_name"] = string.IsNullOrWhiteSpace(reg.DeviceName) ? Environment.MachineName : reg.DeviceName,
                ["preferred_network"] = "tally",
                ["host_auth_version"] = 1,
                ["connection_hints"] = new { direct_addrs = directAddrs, tailscale_ip = tsIp, device_code = devCode }
            };
            if (!string.IsNullOrWhiteSpace(replaceHostId))
                payload["replace_host_id"] = replaceHostId.Trim();

            var headers = new Dictionary<string, string>
            {
                ["Content-Type"] = "application/json",
                ["Authorization"] = $"Bearer {_accessToken}"
            };
            var url = Config.NormalizedCloudUrl + "/v1/products/tally/hosts/self-register";
            var bodyJson = JsonSerializer.Serialize(payload);
            var (status, raw, _) = await _httpHandler("POST", url, headers, bodyJson, 15000, CancellationToken.None);

            if (status is >= 200 and < 300)
            {
                using var doc = JsonDocument.Parse(raw);
                var root = doc.RootElement;
                if (root.TryGetProperty("host_id", out var hEl) && !string.IsNullOrWhiteSpace(hEl.GetString()))
                    _boundHostId = hEl.GetString()!;
                if (root.TryGetProperty("quota_state", out var qEl) && !string.IsNullOrWhiteSpace(qEl.GetString()))
                    CurrentHostQuotaState = qEl.GetString()!;
                if (root.TryGetProperty("max_bound_hosts", out var mEl) && mEl.TryGetInt32(out var maxH) && maxH > 0)
                    MaxBoundHosts = maxH;
                if (root.TryGetProperty("active_count", out var aEl) && aEl.TryGetInt32(out var activeC))
                    ActiveHostCount = Math.Max(0, activeC);
                PendingHostQuotaExceeded = null;
            }
            else if (status == 409)
            {
                using var doc = JsonDocument.Parse(raw);
                var root = doc.RootElement;
                var code = root.TryGetProperty("code", out var cEl) ? (cEl.GetString() ?? "") : "";
                if (string.Equals(code, "host_quota_exceeded", StringComparison.OrdinalIgnoreCase))
                {
                    var maxH = root.TryGetProperty("max_bound_hosts", out var mhEl) && mhEl.TryGetInt32(out var m1)
                        ? m1
                        : (root.TryGetProperty("limit", out var lEl) && lEl.TryGetInt32(out var m2) ? m2 : EffectiveMaxBoundHosts);
                    var activeC = root.TryGetProperty("active_count", out var acEl) && acEl.TryGetInt32(out var a1) ? a1 : maxH;
                    var planId = root.TryGetProperty("plan_id", out var pEl) ? (pEl.GetString() ?? Entitlement.Plan) : Entitlement.Plan;
                    var hosts = new List<BoundHostQuotaConflictItem>();
                    if (root.TryGetProperty("active_hosts", out var arr) && arr.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in arr.EnumerateArray())
                        {
                            hosts.Add(new BoundHostQuotaConflictItem(
                                HostId: el.TryGetProperty("host_id", out var hid) ? (hid.GetString() ?? "") : "",
                                HostDeviceId: el.TryGetProperty("host_device_id", out var hdid) ? (hdid.GetString() ?? "") : "",
                                DisplayName: el.TryGetProperty("display_name", out var dn) ? (dn.GetString() ?? "Tally Host") : "Tally Host",
                                Platform: el.TryGetProperty("platform", out var pf) ? (pf.GetString() ?? "windows") : "windows",
                                Online: el.TryGetProperty("online", out var on) && on.ValueKind == JsonValueKind.True,
                                QuotaState: el.TryGetProperty("quota_state", out var qs) ? (qs.GetString() ?? "active") : "active"));
                        }
                    }
                    MaxBoundHosts = Math.Max(1, maxH);
                    ActiveHostCount = Math.Max(0, activeC);
                    PendingHostQuotaExceeded = new HostQuotaExceededInfo(MaxBoundHosts, ActiveHostCount, planId, hosts);
                }
            }
        }
        catch { }
    }

    public async Task<bool> ReplaceAndBindCurrentHostAsync(string replaceHostId)
    {
        if (string.IsNullOrWhiteSpace(replaceHostId)) return false;
        await EnsureHostSelfRegisteredAsync(replaceHostId);
        await RefreshDevicesAndHostsSilentlyAsync();
        await RefreshRelayLeaseSilentlyAsync();
        StateChanged?.Invoke();
        return PendingHostQuotaExceeded is null && !string.IsNullOrWhiteSpace(_boundHostId);
    }

    public void DismissHostQuotaExceededPrompt()
    {
        PendingHostQuotaExceeded = null;
        StateChanged?.Invoke();
    }

    public async Task<bool> UnbindHostAsync(string hostId)
    {
        if (!IsFeatureEnabled || !IsAuthenticated || string.IsNullOrWhiteSpace(hostId)) return false;
        try
        {
            await SendRawAsync("DELETE", $"/v1/products/tally/hosts/{Uri.EscapeDataString(hostId.Trim())}", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            if (string.Equals(_boundHostId, hostId.Trim(), StringComparison.OrdinalIgnoreCase))
            {
                _boundHostId = string.Empty;
                CurrentHostQuotaState = "active";
            }
            await RefreshDevicesAndHostsSilentlyAsync();
            await RefreshRelayLeaseSilentlyAsync();
            StateChanged?.Invoke();
            return true;
        }
        catch { return false; }
    }

    public async Task<bool> ActivateHostAsync(string hostId)
    {
        if (!IsFeatureEnabled || !IsAuthenticated || string.IsNullOrWhiteSpace(hostId)) return false;
        try
        {
            await SendRawAsync("POST", $"/v1/products/tally/hosts/{Uri.EscapeDataString(hostId.Trim())}/activate", new { }, authenticated: true, extraHeaders: null, CancellationToken.None);
            await RefreshDevicesAndHostsSilentlyAsync();
            await RefreshRelayLeaseSilentlyAsync();
            StateChanged?.Invoke();
            return true;
        }
        catch { return false; }
    }

    private async Task RefreshDevicesAndHostsSilentlyAsync()
    {
        var items = new List<CloudDeviceItem>();
        try
        {
            var devRaw = await SendRawAsync("GET", "/v1/devices", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(devRaw);
            if (doc.RootElement.TryGetProperty("devices", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in arr.EnumerateArray())
                {
                    var devId = el.TryGetProperty("device_id", out var idEl) ? (idEl.GetString() ?? "") : "";
                    var platform = el.TryGetProperty("platform", out var pEl) ? (pEl.GetString() ?? "") : "";
                    var name = el.TryGetProperty("device_name", out var nEl) ? (nEl.GetString() ?? "") : "";
                    var isCurrent = el.TryGetProperty("is_current", out var cEl) && cEl.ValueKind == JsonValueKind.True;
                    var isHost = platform.Equals("macos", StringComparison.OrdinalIgnoreCase) ||
                                 platform.Equals("windows", StringComparison.OrdinalIgnoreCase);
                    items.Add(new CloudDeviceItem(
                        DeviceId: devId,
                        DeviceName: name,
                        Platform: platform,
                        DeviceRole: isHost ? "host" : "mobile",
                        Online: isCurrent));
                }
            }
        }
        catch { }

        try
        {
            var hostsRaw = await SendRawAsync("GET", "/v1/products/tally/hosts", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(hostsRaw);
            var root = doc.RootElement;
            if (root.TryGetProperty("max_bound_hosts", out var maxEl) && maxEl.TryGetInt32(out var maxVal) && maxVal > 0)
                MaxBoundHosts = maxVal;
            else if (root.TryGetProperty("seats", out var seatsEl) && seatsEl.ValueKind == JsonValueKind.Object &&
                     seatsEl.TryGetProperty("limit", out var limitEl) && limitEl.TryGetInt32(out var limVal) && limVal > 0)
                MaxBoundHosts = limVal;

            var myEndpoint = DeviceRegistrationProvider?.Invoke().EndpointId ?? string.Empty;
            _boundHostId = string.Empty;
            CurrentHostQuotaState = "active";
            var activeSeen = 0;
            if (root.TryGetProperty("hosts", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var h in arr.EnumerateArray())
                {
                    var hostId = h.TryGetProperty("host_id", out var hidEl) ? (hidEl.GetString() ?? "") : "";
                    var hostDevId = h.TryGetProperty("host_device_id", out var hdidEl) ? (hdidEl.GetString() ?? "") : "";
                    var ep = h.TryGetProperty("endpoint_id", out var epEl) ? (epEl.GetString() ?? "") : "";
                    var name = h.TryGetProperty("display_name", out var nEl) ? (nEl.GetString() ?? "") : "";
                    var platform = h.TryGetProperty("platform", out var pEl) ? (pEl.GetString() ?? "windows") : "windows";
                    var statusStr = h.TryGetProperty("status", out var stEl) ? (stEl.GetString() ?? "active") : "active";
                    var quotaState = h.TryGetProperty("quota_state", out var qsEl) && !string.IsNullOrWhiteSpace(qsEl.GetString())
                        ? qsEl.GetString()!
                        : (statusStr.Equals("suspended", StringComparison.OrdinalIgnoreCase) ? "frozen_over_quota" : "active");
                    if (!quotaState.Equals("frozen_over_quota", StringComparison.OrdinalIgnoreCase)) activeSeen++;
                    var online = h.TryGetProperty("online", out var onEl) && onEl.ValueKind == JsonValueKind.True;
                    if (hostDevId == _cloudDeviceId || (!string.IsNullOrEmpty(myEndpoint) && ep == myEndpoint))
                    {
                        _boundHostId = hostId;
                        CurrentHostQuotaState = quotaState;
                    }
                    var idx = items.FindIndex(x => x.DeviceId == hostDevId);
                    var updated = new CloudDeviceItem(
                        DeviceId: hostDevId,
                        HostId: hostId,
                        EndpointId: ep,
                        DeviceName: name,
                        Platform: platform,
                        DeviceRole: "host",
                        Online: online,
                        QuotaState: quotaState);
                    if (idx >= 0) items[idx] = updated;
                    else items.Add(updated);
                }
            }
            ActiveHostCount = root.TryGetProperty("active_count", out var acEl) && acEl.TryGetInt32(out var acVal)
                ? Math.Max(0, acVal)
                : activeSeen;
        }
        catch { }

        SyncedDevices = items;
    }

    private async Task SendBoundHostHeartbeatIfBoundAsync()
    {
        if (string.IsNullOrWhiteSpace(_boundHostId)) return;
        if (IsHostRunningProvider is not null && !IsHostRunningProvider()) return;
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || reg.EndpointId.Length != 64) return;
        try
        {
            var directAddrs = string.IsNullOrWhiteSpace(reg.LanHint) ? Array.Empty<string>() : new[] { reg.LanHint };
            var tsIp = string.IsNullOrWhiteSpace(reg.TailscaleIp) ? null : reg.TailscaleIp;
            var devCode = string.IsNullOrWhiteSpace(reg.DeviceCode) ? null : reg.DeviceCode;
            await SendRawAsync("POST", $"/v1/products/tally/hosts/{_boundHostId}/heartbeat", new
            {
                endpoint_id = reg.EndpointId,
                preferred_network = "tally",
                host_auth_version = 1,
                connection_hints = new { direct_addrs = directAddrs, tailscale_ip = tsIp, device_code = devCode }
            }, authenticated: true, extraHeaders: null, CancellationToken.None);
        }
        catch { }
    }

    public void NotifyHostRunningStateChanged()
    {
        if (!IsFeatureEnabled) return;
        var hostRunning = IsHostRunningProvider?.Invoke() ?? true;
        if (!hostRunning)
        {
            if (RelayToken is not null || !string.IsNullOrEmpty(_activeRelayTicket))
            {
                _activeRelayTicket = string.Empty;
                RelayToken = null;
                RelayTokenUpdated?.Invoke(null);
            }
            if (IsAuthenticated && !string.IsNullOrWhiteSpace(_boundHostId))
            {
                _ = NotifyHostOfflineAsync();
            }
            return;
        }
        if (IsAuthenticated && !string.IsNullOrWhiteSpace(_boundHostId))
        {
            _ = RefreshRelayLeaseSilentlyAsync();
            _ = SendBoundHostHeartbeatIfBoundAsync();
        }
    }

    public async Task NotifyHostOfflineAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated || string.IsNullOrWhiteSpace(_boundHostId)) return;
        try
        {
            await SendRawAsync("POST", $"/v1/products/tally/hosts/{_boundHostId}/offline", new { }, authenticated: true, extraHeaders: null, CancellationToken.None);
        }
        catch { }
    }

    public Task RefreshRelayLeaseSilentlyAsync() => RefreshRelayLeaseCoreAsync(CancellationToken.None);

    private async Task<int?> RefreshRelayLeaseCoreAsync(CancellationToken ct)
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return null;
        var hostRunning = IsHostRunningProvider?.Invoke() ?? true;
        if (!hostRunning || !(Entitlement.Features?.ProRelay ?? false) || string.IsNullOrWhiteSpace(_boundHostId))
        {
            if (RelayToken is not null)
            {
                _activeRelayTicket = string.Empty;
                RelayToken = null;
                RelayTokenUpdated?.Invoke(null);
            }
            return null;
        }
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || reg.EndpointId.Length != 64) return null;

        if (Interlocked.Exchange(ref _renewingRelay, 1) != 0) return null;
        var hostId = _boundHostId;
        var previousTicket = _activeRelayTicket;
        bool Current() => !ct.IsCancellationRequested && IsAuthenticated && hostId == _boundHostId &&
            previousTicket == _activeRelayTicket && (Entitlement.Features?.ProRelay ?? false) &&
            (IsHostRunningProvider?.Invoke() ?? true);

        Task<string> RequestLeaseAsync(string? ticketToRenew)
        {
            var payload = new Dictionary<string, object?>
            {
                ["endpoint"] = reg.EndpointId,
                ["host"] = reg.EndpointId,
                ["host_id"] = _boundHostId
            };
            if (!string.IsNullOrWhiteSpace(ticketToRenew))
                payload["ticket"] = ticketToRenew;
            return SendRawAsync("POST", "/v1/products/tally/relay/lease", payload, authenticated: true, extraHeaders: null, ct);
        }

        try
        {
            string raw;
            try
            {
                raw = await RequestLeaseAsync(string.IsNullOrWhiteSpace(previousTicket) ? null : previousTicket);
            }
            catch (RelayFailure err) when (err.Expired && !string.IsNullOrWhiteSpace(previousTicket) && Current())
            {
                raw = await RequestLeaseAsync(null);
            }
            if (!Current() || string.IsNullOrWhiteSpace(raw)) return null;
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            var ticket = root.TryGetProperty("ticket", out var tEl) ? (tEl.GetString() ?? "") : "";
            var relayUrl = root.TryGetProperty("relay_url", out var rEl) ? (rEl.GetString() ?? string.Empty).Trim() : string.Empty;
            var ttl = root.TryGetProperty("ttl_seconds", out var ttlEl) && ttlEl.TryGetInt32(out var s) ? s : 55;
            var udpEnabled = !root.TryGetProperty("udp_relay_enabled", out var udpEl)
                || (udpEl.ValueKind is JsonValueKind.True or JsonValueKind.False ? udpEl.GetBoolean() : true);
            var rawUdpPort = root.TryGetProperty("udp_relay_port", out var portEl) && portEl.TryGetInt32(out var p) ? p : 7842;
            var udpPort = udpEnabled ? Math.Clamp(rawUdpPort, 0, 65535) : 0;
            var relayPool = new List<string>();
            if (!string.IsNullOrWhiteSpace(relayUrl)) relayPool.Add(relayUrl);
            if (root.TryGetProperty("relay_urls", out var rArr) && rArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in rArr.EnumerateArray())
                {
                    var u = (item.GetString() ?? string.Empty).Trim();
                    if (!string.IsNullOrWhiteSpace(u) && !relayPool.Contains(u, StringComparer.OrdinalIgnoreCase))
                        relayPool.Add(u);
                }
            }
            if (!string.IsNullOrWhiteSpace(ticket) && !string.IsNullOrWhiteSpace(relayUrl))
            {
                var changed = RelayToken is null
                    || !string.Equals(ticket, previousTicket, StringComparison.Ordinal)
                    || !string.Equals(RelayToken.RelayUrl, relayUrl, StringComparison.Ordinal)
                    || RelayToken.UdpRelayEnabled != udpEnabled
                    || RelayToken.UdpRelayPort != udpPort
                    || !(RelayToken.RelayUrls ?? new List<string>()).SequenceEqual(relayPool, StringComparer.Ordinal);
                _activeRelayTicket = ticket;
                var token = new RelayTokenResponse(
                    CoordUrl: string.Empty,
                    RelayUrl: relayUrl,
                    RelayUrls: relayPool,
                    RelayAuthToken: ticket,
                    RelayProfile: "pro",
                    ExpiresAtMs: DateTimeOffset.UtcNow.AddSeconds(ttl).ToUnixTimeMilliseconds(),
                    UdpRelayEnabled: udpEnabled,
                    UdpRelayPort: udpPort);
                RelayToken = token;
                if (changed)
                {
                    RelayTokenUpdated?.Invoke(token);
                }
                return ttl;
            }
        }
        catch (RelayFailure) when (Current())
        {
            _activeRelayTicket = string.Empty;
            RelayToken = null;
            RelayTokenUpdated?.Invoke(null);
        }
        catch (Exception error)
        {
            if (ct.IsCancellationRequested) return null;
            System.Diagnostics.Trace.TraceWarning("Relay lease unavailable: {0}", error.GetType().Name);
            if (Current() && RelayToken is { } token && token.ExpiresAtMs <= DateTimeOffset.UtcNow.ToUnixTimeMilliseconds())
            {
                RelayToken = null;
                RelayTokenUpdated?.Invoke(null);
            }
        }
        finally { Interlocked.Exchange(ref _renewingRelay, 0); }
        return null;
    }

    public async Task SubmitOfflineInboxAlertAsync(
        string eventRef,
        string sessionId,
        string hostName,
        string agentName,
        string projectName,
        string phase,
        string title,
        string body,
        long occurredAtMs)
    {
        if (!IsFeatureEnabled || !IsAuthenticated || !_enableHostSync) return;
        try
        {
            var cleanPhase = phase is "needs_attention" or "failed" or "completed" ? phase : "completed";
            var payload = new
            {
                event_ref = eventRef.Length > 96 ? eventRef[..96] : eventRef,
                session_id = sessionId.Length > 128 ? sessionId[..128] : sessionId,
                host_name = hostName.Length > 96 ? hostName[..96] : hostName,
                agent_name = agentName.Length > 64 ? agentName[..64] : agentName,
                project_name = projectName.Length > 96 ? projectName[..96] : projectName,
                phase = cleanPhase,
                title = title.Length > 160 ? title[..160] : title,
                body = body.Length > 400 ? body[..400] : body,
                occurred_at_ms = occurredAtMs
            };
            await SendRawAsync("POST", "/v1/tally/inbox-alerts", payload, authenticated: true, extraHeaders: null, CancellationToken.None);
        }
        catch { }
    }

    public async Task<bool> ClaimFreeTrialAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return false;
        try
        {
            await SendRawAsync("POST", "/v1/products/tally/trials", new { offer_id = "trial" }, authenticated: true, extraHeaders: null, CancellationToken.None);
            await SyncAccountStateSilentlyAsync();
            return IsPro;
        }
        catch
        {
            return false;
        }
    }

    public async Task LogoutAsync()
    {
        if (IsFeatureEnabled && !string.IsNullOrEmpty(_accessToken))
        {
            try
            {
                await SendRawAsync("POST", "/v1/auth/logout", new { }, authenticated: true, extraHeaders: null, CancellationToken.None);
            }
            catch { }
        }
        ClearLocalSession();
    }

    private void ClearLocalSession()
    {
        _accessToken = string.Empty;
        _cloudDeviceId = string.Empty;
        _boundHostId = string.Empty;
        _activeRelayTicket = string.Empty;
        LatestBindingCode = string.Empty;
        PlanExpiresAtText = string.Empty;
        User = null;
        Entitlement = EntitlementPayload.FreeFallback();
        IsOfflineGrace = false;
        RelayToken = null;
        LatestNetworkConfig = null;
        SyncedDevices.Clear();
        MaxBoundHosts = 1;
        ActiveHostCount = 0;
        CurrentHostQuotaState = "active";
        PendingHostQuotaExceeded = null;
        RedeemHistory.Clear();
        _secrets.SetSecret(AccessTokenKey, string.Empty);
        _secrets.SetSecret(CloudDeviceIdKey, string.Empty);
        _secrets.SetSecret(UserProfileKey, string.Empty);
        _secrets.SetSecret(CachedEntitlementKey, string.Empty);
        CloudAuthContextUpdated?.Invoke(string.Empty, string.Empty);
        CloudSessionCleared?.Invoke();
        RelayTokenUpdated?.Invoke(null);
        StateChanged?.Invoke();
    }

    private void ApplyLiveEntitlementJson(string raw)
    {
        using var doc = JsonDocument.Parse(raw);
        var root = doc.RootElement;
        var planId = root.TryGetProperty("plan_id", out var pEl) ? (pEl.GetString() ?? "free").ToLowerInvariant() : "free";
        var status = root.TryGetProperty("status", out var sEl) ? (sEl.GetString() ?? "active").ToLowerInvariant() : "active";
        var expiresIso = root.TryGetProperty("expires_at", out var eEl) && eEl.ValueKind == JsonValueKind.String
            ? (eEl.GetString() ?? string.Empty)
            : string.Empty;

        var hostedRelay = planId == "pro";
        var hostedAlerts = true;
        var highFps = true;
        var highFpsLimitedFree = false;
        var voiceInput = true;
        var voiceInputLimitedFree = false;
        if (root.TryGetProperty("capabilities", out var caps) && caps.ValueKind == JsonValueKind.Object)
        {
            if (caps.TryGetProperty("hosted_relay", out var hr) && (hr.ValueKind == JsonValueKind.True || hr.ValueKind == JsonValueKind.False))
                hostedRelay = hr.GetBoolean();
            if (caps.TryGetProperty("hosted_alerts", out var ha) && (ha.ValueKind == JsonValueKind.True || ha.ValueKind == JsonValueKind.False))
                hostedAlerts = ha.GetBoolean();
            if (caps.TryGetProperty("high_fps", out var hf) && (hf.ValueKind == JsonValueKind.True || hf.ValueKind == JsonValueKind.False))
                highFps = hf.GetBoolean();
            if (caps.TryGetProperty("high_fps_limited_free", out var hflf) && (hflf.ValueKind == JsonValueKind.True || hflf.ValueKind == JsonValueKind.False))
                highFpsLimitedFree = hflf.GetBoolean();
            if (caps.TryGetProperty("voice_input", out var vi) && (vi.ValueKind == JsonValueKind.True || vi.ValueKind == JsonValueKind.False))
                voiceInput = vi.GetBoolean();
            if (caps.TryGetProperty("voice_input_limited_free", out var vilf) && (vilf.ValueKind == JsonValueKind.True || vilf.ValueKind == JsonValueKind.False))
                voiceInputLimitedFree = vilf.GetBoolean();
        }
        var maxHosts = planId == "pro" ? 4 : 1;
        if (root.TryGetProperty("quotas", out var quotas) && quotas.ValueKind == JsonValueKind.Object)
        {
            if (quotas.TryGetProperty("max_bound_hosts", out var mh) && mh.TryGetInt32(out var mhVal))
                maxHosts = mhVal;
        }
        MaxBoundHosts = Math.Max(1, maxHosts);

        var isPro = planId == "pro" && (status == "active" || status == "trialing");
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        Entitlement = new EntitlementPayload(
            SchemaVersion: 2,
            UserId: User?.Id ?? string.Empty,
            Plan: isPro ? "pro" : "free",
            PlanStatus: status,
            IssuedAtMs: now,
            ExpiresAtMs: now + 86_400_000,
            GraceUntilMs: now + 3L * 86_400_000,
            Features: new EntitlementFeatures(
                ManagedAi: true,
                ManagedStt: true,
                ProRelay: hostedRelay,
                AccountDeviceSync: true,
                CloudBlindPush: hostedAlerts,
                MobileTeleprompter: true,
                HighFps: highFps,
                HighFpsLimitedFree: highFpsLimitedFree,
                VoiceInput: voiceInput,
                VoiceInputLimitedFree: voiceInputLimitedFree),
            Limits: new EntitlementLimits(
                MaxSyncedHosts: maxHosts,
                MaxSyncedMobiles: isPro ? 5 : 1,
                RelayProfile: hostedRelay ? "pro" : "economy",
                RelayMaxBitrateBps: hostedRelay ? 8_000_000 : 1_500_000,
                RelayMaxFps: hostedRelay ? 60 : 20,
                RelayMaxLongEdge: hostedRelay ? 2560 : 1600,
                DailyRemoteCommands: isPro ? 9999 : 20,
                DailyPushLimit: isPro ? 9999 : 30,
                TeleprompterFreeMinutes: isPro ? 9999 : 5),
            Usage: new EntitlementUsage(
                AiCreditsUsed: 0,
                AiCreditsTotal: isPro ? 1000 : 30,
                SttMinutesUsed: 0,
                SttMinutesTotal: isPro ? 600 : 30,
                SyncedDevicesCount: SyncedDevices.Count));

        PlanExpiresAtText = expiresIso.Length >= 10 ? expiresIso[..10] : string.Empty;
        TrialAvailable = root.TryGetProperty("trial_available", out var taEl) && taEl.ValueKind == JsonValueKind.True;
        IsOfflineGrace = false;
        if (root.TryGetProperty("network", out var netEl) && netEl.ValueKind == JsonValueKind.Object)
        {
            var coordUrl = netEl.TryGetProperty("coord_url", out var cu) ? (cu.GetString() ?? string.Empty).Trim().TrimEnd('/') : string.Empty;
            var directDomains = new List<string>();
            if (netEl.TryGetProperty("direct_domains", out var dd) && dd.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in dd.EnumerateArray())
                {
                    var d = (item.GetString() ?? string.Empty).Trim();
                    if (!string.IsNullOrEmpty(d)) directDomains.Add(d);
                }
            }
            var netCfg = new CloudNetworkConfig(coordUrl, directDomains);
            LatestNetworkConfig = netCfg;
            CloudNetworkConfigUpdated?.Invoke(netCfg);
        }
        _secrets.SetSecret(CachedEntitlementKey, raw);
    }

    private void RestorePersistedSession()
    {
        if (!IsFeatureEnabled) return;
        _accessToken = _secrets.GetSecret(AccessTokenKey);
        _cloudDeviceId = _secrets.GetSecret(CloudDeviceIdKey);
        var userRaw = _secrets.GetSecret(UserProfileKey);
        if (!string.IsNullOrEmpty(userRaw))
        {
            try { User = JsonSerializer.Deserialize<CloudUserProfile>(userRaw); } catch { }
        }
        var entRaw = _secrets.GetSecret(CachedEntitlementKey);
        if (!string.IsNullOrEmpty(entRaw))
        {
            try { ApplyLiveEntitlementJson(entRaw); } catch { }
        }
    }

    private void EnsureConfigured()
    {
        if (!IsFeatureEnabled) throw new InvalidOperationException("未配置 Tally Cloud 服务地址。");
    }

    private async Task<string> SendRawAsync(
        string method,
        string path,
        object? body,
        bool authenticated,
        Dictionary<string, string>? extraHeaders,
        CancellationToken ct)
    {
        var headers = new Dictionary<string, string>();
        string? bodyJson = null;
        if (body is not null)
        {
            bodyJson = JsonSerializer.Serialize(body);
            headers["Content-Type"] = "application/json";
        }
        if (authenticated && !string.IsNullOrEmpty(_accessToken))
        {
            headers["Authorization"] = $"Bearer {_accessToken}";
        }
        if (extraHeaders is not null)
        {
            foreach (var kv in extraHeaders) headers[kv.Key] = kv.Value;
        }

        var url = Config.NormalizedCloudUrl + path;
        var (status, raw, netErr) = await _httpHandler(method, url, headers, bodyJson, 15000, ct);
        ct.ThrowIfCancellationRequested();

        if (status == 401 && authenticated)
        {
            ClearLocalSession();
            throw new InvalidOperationException("登录状态已过期，请重新登录。");
        }
        if (status is < 200 or >= 300)
        {
            if (path.StartsWith("/v1/auth/oauth/", StringComparison.Ordinal) || path is "/v1/auth/otp" or "/v1/auth/verify")
            {
                var key = status switch
                {
                    429 => "rate_limited",
                    410 => "expired",
                    400 or 401 or 422 when path == "/v1/auth/verify" => "invalid_code",
                    400 or 422 when path == "/v1/auth/otp" => "invalid_email",
                    0 or 404 or >= 500 => "unavailable",
                    _ => "failed"
                };
                throw new InvalidOperationException(L10nService.Instance["cloud.login." + key]);
            }
            if (path == "/v1/products/tally/relay/lease" && status is 402 or 403 or 404 or 410 or 503)
            {
                string? code = null;
                try
                {
                    using var bodyDoc = JsonDocument.Parse(raw);
                    if (bodyDoc.RootElement.ValueKind == JsonValueKind.Object &&
                        bodyDoc.RootElement.TryGetProperty("code", out var c) && c.ValueKind == JsonValueKind.String)
                        code = c.GetString();
                }
                catch (JsonException) { /* An unreadable denial must still clear the lease. */ }
                if (status != 503 || code == "relay_temporarily_paused")
                    throw new RelayFailure(status == 403 && code == "relay_lease_expired");
            }
            throw new InvalidOperationException(ExtractError(status, raw, netErr));
        }
        return raw;
    }

    private static string ExtractError(int status, string raw, string netErr)
    {
        if (status == 0 && !string.IsNullOrWhiteSpace(netErr))
            return $"无法连接 Tally Cloud：{netErr}";
        var code = string.Empty;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            if (root.TryGetProperty("message", out var m) && !string.IsNullOrWhiteSpace(m.GetString()))
                code = m.GetString()!;
            else if (root.TryGetProperty("detail", out var d) && d.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(d.GetString()))
                code = d.GetString()!;
            else if (root.TryGetProperty("error", out var e) && !string.IsNullOrWhiteSpace(e.GetString()))
                code = e.GetString()!;
            else if (root.TryGetProperty("code", out var c) && !string.IsNullOrWhiteSpace(c.GetString()))
                code = c.GetString()!;
        }
        catch { }

        return code switch
        {
            "invalid_credentials" => "用户名或密码错误。",
            "username_taken" => "该用户名已被注册。",
            "code_already_redeemed" or "redemption_code_used" => "该卡密已被兑换。",
            "code_invalid" or "code_not_found" or "redemption_code_invalid" => "卡密无效或不存在。",
            "code_expired" or "redemption_code_expired" => "该卡密已过期。",
            "redemption_code_revoked" => "该卡密已被撤销。",
            "payment_provider_unconfigured" => "线上易支付渠道暂未开启，请使用卡密兑换。",
            "rate_limited" or "too_many_attempts" => "请求过于频繁，请稍后再试。",
            "" => $"云端请求失败 (HTTP {status})",
            _ => code
        };
    }

    public void Dispose()
    {
        StopBackgroundLifecycle();
    }
}
