using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;

namespace DingPin.Windows.Meeting.Services;

internal sealed record MeetingVersion(Version Core, string[] Preview) : IComparable<MeetingVersion>
{
    internal static MeetingVersion Parse(string raw)
    {
        var parts = raw.Split('-', 2);
        var preview = parts.Length == 1 ? Array.Empty<string>() : parts[1].Split('.');
        if (!Version.TryParse(parts[0], out var core) || core.Build < 0 || core.Revision >= 0 || parts[0] != core.ToString() ||
            preview.Any(p => p.Length == 0 || p.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '-') ||
                (p.Length > 1 && p[0] == '0' && p.All(char.IsAsciiDigit)))) throw new InvalidDataException();
        return new(core, preview);
    }

    public int CompareTo(MeetingVersion? other)
    {
        if (other == null) return 1;
        var core = Core.CompareTo(other.Core);
        if (core != 0) return core;
        if ((Preview.Length == 0) != (other.Preview.Length == 0)) return Preview.Length == 0 ? 1 : -1;
        foreach (var (a, b) in Preview.Zip(other.Preview))
        {
            if (a == b) continue;
            var numeric = a.All(char.IsAsciiDigit);
            if (numeric != b.All(char.IsAsciiDigit)) return numeric ? -1 : 1;
            if (numeric && a.Length != b.Length) return a.Length.CompareTo(b.Length);
            return string.CompareOrdinal(a, b);
        }
        return Preview.Length.CompareTo(other.Preview.Length);
    }
}

internal sealed record MeetingRelease(string Tag, Uri Url, long Size, string Digest, string Notes, string? Minimum = null)
{
    private const string ListApi = "https://api.github.com/repos/daQzi/tally-meeting/releases";
    private static readonly HttpClient Http = new(new HttpClientHandler { AllowAutoRedirect = false })
    {
        Timeout = TimeSpan.FromSeconds(30), MaxResponseContentBufferSize = 2_097_152
    };

    private static (Uri Url, long Size, string Digest) Asset(JsonElement root, string tag, string name, long limit)
    {
        var url = $"https://github.com/daQzi/tally-meeting/releases/download/{tag}/{name}";
        var asset = root.GetProperty("assets").EnumerateArray().Single(x => x.GetProperty("name").GetString() == name);
        var size = asset.GetProperty("size").GetInt64();
        var digest = asset.GetProperty("digest").GetString();
        if (size <= 0 || size > limit || asset.GetProperty("browser_download_url").GetString() != url ||
            digest is not { Length: 71 } || !digest.StartsWith("sha256:", StringComparison.Ordinal) ||
            !digest[7..].All(Uri.IsHexDigit)) throw new InvalidDataException();
        return (new Uri(url), size, digest[7..]);
    }

    internal static MeetingRelease? Parse(JsonElement root, string current, bool beta = false)
    {
        var tag = root.GetProperty("tag_name").GetString();
        if (root.GetProperty("draft").ValueKind != JsonValueKind.False || tag is not { Length: > 1 } || tag[0] != 'v')
            throw new InvalidDataException();
        var version = MeetingVersion.Parse(tag[1..]);
        if (!beta && (version.Preview.Length > 0 || root.GetProperty("prerelease").GetBoolean()))
            throw new InvalidDataException();
        if (version.CompareTo(MeetingVersion.Parse(current)) <= 0) return null;
        var asset = Asset(root, tag, $"Tally-Meeting-{tag}-Windows-Setup-x64.exe", 536870912);
        var notes = root.TryGetProperty("body", out var body) ? body.GetString() ?? "" : "";
        return new(tag, asset.Url, asset.Size, asset.Digest, notes[..Math.Min(notes.Length, 1200)]);
    }

    internal static JsonElement? Newest(JsonElement list, string current)
    {
        var best = MeetingVersion.Parse(current);
        JsonElement? result = null;
        foreach (var item in list.EnumerateArray())
        {
            if (item.GetProperty("draft").GetBoolean() || item.GetProperty("tag_name").GetString() is not { Length: > 1 } tag ||
                tag[0] != 'v') continue;
            MeetingVersion candidate;
            try { candidate = MeetingVersion.Parse(tag[1..]); }
            catch (InvalidDataException) { continue; }
            if (candidate.CompareTo(best) <= 0) continue;
            best = candidate;
            result = item;
        }
        return result;
    }

    internal static bool RequiresUpdate(string current, string? minimum)
    {
        if (minimum == null) return false;
        try { return MeetingVersion.Parse(current).CompareTo(MeetingVersion.Parse(minimum)) < 0; }
        catch (InvalidDataException) { return false; }
    }

    internal MeetingRelease ApplyPolicy(JsonElement policy, string current, bool beta)
    {
        if (policy.GetProperty("tag_name").GetString() != Tag) throw new InvalidDataException();
        var versions = policy.GetProperty("minimum_supported_versions");
        if (!versions.TryGetProperty(beta ? "beta" : "stable", out var channel) ||
            !channel.TryGetProperty("windows", out var property)) return this;
        var minimum = property.GetString() ?? throw new InvalidDataException();
        var floor = MeetingVersion.Parse(minimum);
        if (floor.CompareTo(MeetingVersion.Parse(Tag[1..])) > 0 || (!beta && floor.Preview.Length != 0))
            throw new InvalidDataException();
        return this with { Minimum = RequiresUpdate(current, minimum) ? minimum : null };
    }

    public static async Task<MeetingRelease?> CheckAsync(string current, bool beta, CancellationToken token)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "network", "cloud_endpoints.json");
        using var config = JsonDocument.Parse(await File.ReadAllBytesAsync(path, token));
        var endpoint = beta ? ListApi : ListApi + "/latest";
        if (config.RootElement.GetProperty("build_flavor").GetString() != "official" ||
            config.RootElement.GetProperty("releases").GetProperty(beta ? "list_api_url" : "latest_api_url").GetString() != endpoint)
            throw new InvalidDataException();
        using var request = new HttpRequestMessage(HttpMethod.Get, endpoint);
        request.Headers.UserAgent.ParseAdd("Tally-Meeting/" + current);
        request.Headers.CacheControl = new() { NoCache = true };
        using var response = await Http.SendAsync(request, token);
        response.EnsureSuccessStatusCode();
        using var data = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(token));
        var item = beta ? Newest(data.RootElement, current) : data.RootElement;
        if (item == null || Parse(item.Value, current, beta) is not { } release) return null;
        var manifest = Asset(item.Value, release.Tag, "latest.json", 65536);
        using var metadata = await OpenAssetAsync(manifest.Url, token);
        metadata.EnsureSuccessStatusCode();
        if (metadata.Content.Headers.ContentLength != manifest.Size) throw new InvalidDataException();
        var bytes = await metadata.Content.ReadAsByteArrayAsync(token);
        if (bytes.Length != manifest.Size || !Convert.ToHexString(SHA256.HashData(bytes)).Equals(manifest.Digest, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException();
        using var policy = JsonDocument.Parse(bytes);
        return release.ApplyPolicy(policy.RootElement, current, beta);
    }

    private static async Task<HttpResponseMessage> OpenAssetAsync(Uri url, CancellationToken token)
    {
        using var initial = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token);
        var target = initial.Headers.Location;
        if ((int)initial.StatusCode != 302 || target is not { IsAbsoluteUri: true, Scheme: "https", IsDefaultPort: true,
                Host: "release-assets.githubusercontent.com", UserInfo: "" }) throw new InvalidDataException();
        return await Http.GetAsync(target, HttpCompletionOption.ResponseHeadersRead, token);
    }

    public async Task<string> DownloadAsync(CancellationToken token, IProgress<int> progress)
    {
        using var response = await OpenAssetAsync(Url, token);
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength != Size) throw new InvalidDataException();
        var path = Path.Combine(Path.GetTempPath(), $"Tally-Meeting-{Guid.NewGuid():N}.exe");
        await using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, true);
        try
        {
            await using var stream = await response.Content.ReadAsStreamAsync(token);
            var buffer = new byte[65536];
            var last = -1;
            int read;
            while ((read = await stream.ReadAsync(buffer, token)) > 0)
            {
                if (file.Position + read > Size) throw new InvalidDataException();
                await file.WriteAsync(buffer.AsMemory(0, read), token);
                var percent = (int)(file.Position * 100 / Size);
                if (percent != last) progress.Report(last = percent);
            }
            await file.DisposeAsync();
            await VerifyAsync(path, token);
            return path;
        }
        catch
        {
            await file.DisposeAsync();
            File.Delete(path);
            throw;
        }
    }

    public async Task VerifyAsync(string path, CancellationToken token)
    {
        await using var file = File.OpenRead(path);
        await VerifyAsync(file, token);
    }

    private async Task VerifyAsync(FileStream file, CancellationToken token)
    {
        if (file.Length != Size || !Convert.ToHexString(await SHA256.HashDataAsync(file, token)).Equals(Digest, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException();
    }

    // Keep the file read-locked through launch. Only run the installer on the UI thread after a final busy check.
    internal async Task<bool> TryInstallAsync(string path, Func<bool> blocked, Action<string> launch, CancellationToken token)
    {
        if (blocked()) return false;
        using var file = File.OpenRead(path);
        await VerifyAsync(file, token);
        token.ThrowIfCancellationRequested();
        if (blocked()) return false;
        launch(path);
        return true;
    }
}
