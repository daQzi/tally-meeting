using System;
using System.Collections.Generic;
using System.Linq;

namespace DingPin.Windows.Services;

public enum DiffLineKind
{
    Context,
    Removed,
    Added
}

public sealed record DiffLine(int Index, DiffLineKind Kind, string Text)
{
    public string Prefix => Kind switch
    {
        DiffLineKind.Removed => "-",
        DiffLineKind.Added => "+",
        _ => " "
    };
}

/// <summary>
/// Zero-dependency line-level LCS Unified Diff builder matching macOS <c>UnifiedDiffBuilder.swift</c>.
/// </summary>
public static class UnifiedDiffBuilder
{
    public static IReadOnlyList<DiffLine> DiffLines(string oldText, string newText)
    {
        var oldLines = SplitLines(oldText);
        var newLines = SplitLines(newText);
        if (oldLines.SequenceEqual(newLines))
        {
            return oldLines.Select((t, i) => new DiffLine(i, DiffLineKind.Context, t)).ToList();
        }
        if ((long)oldLines.Length * newLines.Length > 160_000)
        {
            return FallbackDiff(oldLines, newLines);
        }

        var m = oldLines.Length;
        var n = newLines.Length;
        var dp = new int[m + 1, n + 1];
        for (var i = m - 1; i >= 0; i--)
        {
            for (var j = n - 1; j >= 0; j--)
            {
                dp[i, j] = oldLines[i] == newLines[j]
                    ? dp[i + 1, j + 1] + 1
                    : Math.Max(dp[i + 1, j], dp[i, j + 1]);
            }
        }

        var result = new List<DiffLine>();
        int r = 0, c = 0, idx = 0;
        while (r < m || c < n)
        {
            if (r < m && c < n && oldLines[r] == newLines[c])
            {
                result.Add(new DiffLine(idx++, DiffLineKind.Context, oldLines[r]));
                r++;
                c++;
            }
            else if (c < n && (r == m || dp[r, c + 1] >= dp[r + 1, c]))
            {
                result.Add(new DiffLine(idx++, DiffLineKind.Added, newLines[c++]));
            }
            else if (r < m)
            {
                result.Add(new DiffLine(idx++, DiffLineKind.Removed, oldLines[r++]));
            }
        }
        return result;
    }

    public static string UnifiedText(string oldText, string newText, string oldLabel = "current", string newLabel = "proposed")
    {
        var lines = DiffLines(oldText, newText);
        if (!lines.Any(l => l.Kind != DiffLineKind.Context)) return string.Empty;
        var output = new List<string>(lines.Count + 2) { $"--- {oldLabel}", $"+++ {newLabel}" };
        foreach (var line in lines)
        {
            output.Add($"{line.Prefix}{line.Text}");
        }
        return string.Join("\n", output);
    }

    private static string[] SplitLines(string text)
    {
        var normalized = (text ?? string.Empty).Replace("\r\n", "\n");
        return normalized.Length == 0 ? Array.Empty<string>() : normalized.Split('\n');
    }

    private static List<DiffLine> FallbackDiff(string[] oldLines, string[] newLines)
    {
        var minLen = Math.Min(oldLines.Length, newLines.Length);
        var prefix = 0;
        while (prefix < minLen && oldLines[prefix] == newLines[prefix]) prefix++;
        var suffix = 0;
        while (suffix < minLen - prefix &&
               oldLines[oldLines.Length - 1 - suffix] == newLines[newLines.Length - 1 - suffix])
        {
            suffix++;
        }

        var result = new List<DiffLine>();
        var idx = 0;
        for (var i = 0; i < prefix; i++) result.Add(new DiffLine(idx++, DiffLineKind.Context, oldLines[i]));
        for (var i = prefix; i < oldLines.Length - suffix; i++) result.Add(new DiffLine(idx++, DiffLineKind.Removed, oldLines[i]));
        for (var i = prefix; i < newLines.Length - suffix; i++) result.Add(new DiffLine(idx++, DiffLineKind.Added, newLines[i]));
        for (var i = oldLines.Length - suffix; i < oldLines.Length; i++) result.Add(new DiffLine(idx++, DiffLineKind.Context, oldLines[i]));
        return result;
    }
}
