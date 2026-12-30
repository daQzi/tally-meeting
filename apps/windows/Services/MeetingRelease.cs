using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;

namespace DingPin.Windows.Meeting.Services;

internal sealed record MeetingRelease(string Tag, Uri Url, long Size, string Digest, string Notes)
{
    private const string Latest = "https://api.github.com/repos/daQzi/tally-meeting/releases/latest";
    private static readonly HttpClient Http = new(new HttpClientHandler { AllowAutoRedirect = false })
    {
        Timeout = TimeSpan.FromSeconds(30), MaxResponseContentBufferSize = 2_097_152
    };

    internal static MeetingRelease? Parse(JsonElement root, Version current)
    {
        var tag = root.GetProperty("tag_name").GetString();
        if (root.GetProperty("draft").ValueKind != JsonValueKind.False || root.GetProperty("prerelease").ValueKind != JsonValueKind.False ||
            tag is not { Length: > 1 } || tag[0] != 'v' || !Version.TryParse(tag[1..], out var version) ||
            version.Build < 0 || version.Revision >= 0 || tag != "v" + version) throw new InvalidDataException();
        if (version <= current) return null;
        var name = $"Tally-Meeting-{tag}-Windows-Setup-x64.exe";
        var url = $"https://github.com/daQzi/tally-meeting/releases/download/{tag}/{name}";
        var asset = root.GetProperty("assets").EnumerateArray().Single(x => x.GetProperty("name").GetString() == name);
        var size = asset.GetProperty("size").GetInt64();
        var digest = asset.GetProperty("digest").GetString();
        if (size is <= 0 or > 536870912 || asset.GetProperty("browser_download_url").GetString() != url ||
            digest is not { Length: 71 } || !digest.StartsWith("sha256:", StringComparison.Ordinal) ||
            !digest[7..].All(Uri.IsHexDigit)) throw new InvalidDataException();
        var notes = root.TryGetProperty("body", out var body) ? body.GetString() ?? "" : "";
        return new(tag, new Uri(url), size, digest[7..], notes[..Math.Min(notes.Length, 1200)]);
    }

    public static async Task<MeetingRelease?> CheckAsync(Version current, CancellationToken token)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "network", "cloud_endpoints.json");
        using var config = JsonDocument.Parse(await File.ReadAllBytesAsync(path, token));
        if (config.RootElement.GetProperty("releases").GetProperty("latest_api_url").GetString() != Latest)
            throw new InvalidDataException();
        using var request = new HttpRequestMessage(HttpMethod.Get, Latest);
        request.Headers.UserAgent.ParseAdd("Tally-Meeting/" + current);
        using var response = await Http.SendAsync(request, token);
        response.EnsureSuccessStatusCode();
        using var data = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(token));
        return Parse(data.RootElement, current);
    }

    public async Task<string> DownloadAsync(CancellationToken token)
    {
        using var initial = await Http.GetAsync(Url, HttpCompletionOption.ResponseHeadersRead, token);
        var target = initial.Headers.Location;
        if ((int)initial.StatusCode != 302 || target is not { IsAbsoluteUri: true, Scheme: "https", IsDefaultPort: true,
                Host: "release-assets.githubusercontent.com", UserInfo: "" }) throw new InvalidDataException();
        using var response = await Http.GetAsync(target, HttpCompletionOption.ResponseHeadersRead, token);
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength != Size) throw new InvalidDataException();
        var path = Path.Combine(Path.GetTempPath(), $"Tally-Meeting-{Guid.NewGuid():N}.exe");
        await using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, true);
        try
        {
            await response.Content.CopyToAsync(file, token);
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
        if (file.Length != Size || !Convert.ToHexString(await SHA256.HashDataAsync(file, token)).Equals(Digest, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException();
    }
}
