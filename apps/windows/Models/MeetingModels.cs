using System;
using System.Collections.Generic;
using DingPin.Windows.Models;

namespace DingPin.Windows.Meeting.Models;

public sealed record ListenTranscriptEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Speaker { get; set; } = "Remote";
    public string Text { get; set; } = string.Empty;
    public bool IsFinal { get; set; } = true;
    public double ElapsedSeconds { get; set; }
}

public sealed record ListenCopilotCard
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string QuestionSummary { get; set; } = string.Empty;
    public string MarkdownAnswer { get; set; } = string.Empty;
    public string ProviderLabel { get; set; } = "Tally Meeting AI";
    public bool IsStreaming { get; set; } = false;
}

public sealed record ListenSessionModel
{
    public string PinId { get; set; } = "standalone";
    public bool IsStandalone { get; set; } = true;
    public string AppName { get; set; } = "Tally Meeting";
    public string Title { get; set; } = "独立听会";
    public bool IsListening { get; set; } = false;
    public DateTime StartedAtUtc { get; set; } = DateTime.UtcNow;
    public bool MicEnabled { get; set; } = true;
    public string ActiveModeId { get; set; } = "meeting";
    public string ActiveModeName { get; set; } = "会议总结";
    public List<ListenTranscriptEntry> Entries { get; init; } = new();
    public List<ListenCopilotCard> Cards { get; init; } = new();
}

public sealed class MeetingSettings
{
    public string LanguageCode { get; set; } = "system";
    public AppAppearanceMode AppearanceMode { get; set; } = AppAppearanceMode.System;
    public ThemePalettePreset ThemePreset { get; set; } = ThemePalettePreset.CloudAzure;
    public bool StealthInScreenShare { get; set; } = true;
    public AiProviderConfig Ai { get; set; } = new();
    public string ListenModel { get; set; } = "qwen3";
    public string ListenHotwords { get; set; } = string.Empty;
    public string ListenMode { get; set; } = "meeting";
    public bool UseTallyCloudManagedAi { get; set; } = false;
    public bool UseTallyCloudManagedStt { get; set; } = false;
    public string DefaultSummaryTemplateId { get; set; } = "auto";
    public string AutoSummaryFormatInstruction { get; set; } = string.Empty;
    public bool RetainLocalAudioRecording { get; set; } = true;
    public bool IncludeMicrophone { get; set; } = true;
    public int LocalAudioRetentionDays { get; set; } = 30;
    public bool AutoExportMarkdownOnSummary { get; set; } = false;
    public string ObsidianExportDirectory { get; set; } = string.Empty;
    public string SelfSpeakerDisplayName { get; set; } = string.Empty;
    public bool CallAutoRecordCountdownEnabled { get; set; } = true;
    public bool CallAutoStopOnMicRelease { get; set; } = false;
}
