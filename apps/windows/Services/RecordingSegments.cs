using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace DingPin.Windows.Meeting.Services;

// Preserve the original path format for one file. Only resumed recordings need a playlist.
internal static class RecordingSegments
{
    public static IReadOnlyList<string> Read(string value)
    {
        if (string.IsNullOrWhiteSpace(value)) return Array.Empty<string>();
        if (!value.StartsWith('[')) return new[] { value };
        var paths = JsonSerializer.Deserialize<string[]>(value);
        if (paths is null || paths.Length == 0 || paths.Any(string.IsNullOrWhiteSpace))
            throw new InvalidDataException();
        return paths;
    }

    public static string Append(string existing, string next) =>
        string.IsNullOrEmpty(next) ? existing : string.IsNullOrEmpty(existing) ? next :
            JsonSerializer.Serialize(Read(existing).Append(next));

    public static void Delete(string directory, string sessionId, string value, Action clearRecord)
    {
        var paths = Read(value);
        foreach (var path in paths)
        {
            var name = Path.GetFileNameWithoutExtension(path);
            var validName = name == sessionId || (name.StartsWith(sessionId + "-", StringComparison.Ordinal) &&
                Guid.TryParseExact(name[(sessionId.Length + 1)..], "N", out _));
            if (!validName || !Guid.TryParse(sessionId, out _) || Path.GetExtension(path) != ".wav" ||
                !string.Equals(Path.GetDirectoryName(Path.GetFullPath(path)), Path.GetFullPath(directory), StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException();
        }
        // File.Delete is idempotent for already-removed files; errors keep the playlist for retry.
        foreach (var path in paths) File.Delete(path);
        clearRecord();
    }
}
