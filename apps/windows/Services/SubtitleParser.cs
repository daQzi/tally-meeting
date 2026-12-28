using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text.RegularExpressions;

namespace DingPin.Windows.Services;

public sealed record ParsedSubtitleCue(
    double ElapsedSeconds,
    string SpeakerToken,
    string Text);

/// <summary>
/// Pure .NET parser for SubRip (<c>.srt</c>) and WebVTT (<c>.vtt</c>) subtitle files
/// matching macOS <c>SubtitleParser.swift</c>.
/// </summary>
public static class SubtitleParser
{
    private static readonly Regex TimeLineRegex = new(
        @"(?:(\d{1,2}):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})\s*-->\s*(?:(\d{1,2}):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})",
        RegexOptions.Compiled);

    private static readonly Regex VttVoiceTagRegex = new(
        @"^<v(?:\.[^>\s]+)?\s+([^>]+)>(.*)$",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex HtmlTagRegex = new(@"<[^>]+>", RegexOptions.Compiled);

    public static IReadOnlyList<ParsedSubtitleCue> Parse(string rawContent)
    {
        if (string.IsNullOrWhiteSpace(rawContent)) return Array.Empty<ParsedSubtitleCue>();
        var normalized = rawContent.TrimStart('\uFEFF').Replace("\r\n", "\n").Replace('\r', '\n');
        var lines = normalized.Split('\n');
        var cues = new List<ParsedSubtitleCue>();

        var i = 0;
        while (i < lines.Length)
        {
            var line = lines[i].Trim();
            var match = TimeLineRegex.Match(line);
            if (!match.Success)
            {
                i++;
                continue;
            }
            var startSec = ParseTimestamp(match.Groups[1].Value, match.Groups[2].Value, match.Groups[3].Value, match.Groups[4].Value);
            i++;
            var bodyLines = new List<string>();
            while (i < lines.Length && !string.IsNullOrWhiteSpace(lines[i]))
            {
                bodyLines.Add(lines[i].Trim());
                i++;
            }
            if (bodyLines.Count == 0) continue;

            var combined = string.Join(" ", bodyLines).Trim();
            string speaker = "window";
            var voiceMatch = VttVoiceTagRegex.Match(combined);
            if (voiceMatch.Success)
            {
                var name = voiceMatch.Groups[1].Value.Trim().Replace("|", " ");
                combined = voiceMatch.Groups[2].Value.Trim();
                if (name.Length > 0) speaker = $"window|sub-{Math.Abs(name.GetHashCode()) % 9999}|{name}";
            }
            else
            {
                var colonIdx = combined.IndexOfAny(new[] { ':', '：' });
                if (colonIdx is >= 1 and <= 18)
                {
                    var prefix = combined[..colonIdx].Trim();
                    if (!prefix.Contains(' ') || prefix.Split(' ').Length <= 2)
                    {
                        var cleanName = prefix.Replace("|", " ");
                        if (cleanName is "我" or "Me" or "me")
                            speaker = "mic";
                        else if (cleanName.Length > 0)
                            speaker = $"window|sub-{Math.Abs(cleanName.GetHashCode()) % 9999}|{cleanName}";
                        combined = combined[(colonIdx + 1)..].Trim();
                    }
                }
            }

            combined = HtmlTagRegex.Replace(combined, "").Trim();
            if (combined.Length > 0)
            {
                cues.Add(new ParsedSubtitleCue(startSec, speaker, combined));
            }
        }
        return cues;
    }

    private static double ParseTimestamp(string hours, string minutes, string seconds, string millis)
    {
        var h = string.IsNullOrEmpty(hours) ? 0 : int.Parse(hours, CultureInfo.InvariantCulture);
        var m = int.Parse(minutes, CultureInfo.InvariantCulture);
        var s = int.Parse(seconds, CultureInfo.InvariantCulture);
        var msStr = millis.PadRight(3, '0')[..3];
        var ms = int.Parse(msStr, CultureInfo.InvariantCulture);
        return h * 3600.0 + m * 60.0 + s + ms / 1000.0;
    }
}
