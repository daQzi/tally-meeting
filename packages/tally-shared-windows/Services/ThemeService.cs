using System;
using System.Windows;
using System.Windows.Media;
using DingPin.Windows.Models;
using Microsoft.Win32;
using Application = System.Windows.Application;
using Color = System.Windows.Media.Color;

namespace DingPin.Windows.Services;

/// <summary>
/// Applies the shared Brushed Reel default and existing optional presets to WPF resources.
/// </summary>
public sealed class ThemeService
{
    public static ThemeService Instance { get; } = new();

    public bool IsCurrentlyDark { get; private set; }
    public bool UseMeetingAccent { get; set; }
    public event Action<bool>? ThemeApplied;

    private AppAppearanceMode _lastMode = AppAppearanceMode.System;
    private ThemePalettePreset _lastPreset = ThemePalettePreset.CloudAzure;
    private bool _listeningSystemEvents;

    private ThemeService() {}

    public void Apply(AppAppearanceMode mode, ThemePalettePreset preset)
    {
        _lastMode = mode;
        _lastPreset = preset;
        EnsureSystemEventsHook();

        var dark = mode switch
        {
            AppAppearanceMode.Light => false,
            AppAppearanceMode.Dark => true,
            _ => IsWindowsDarkModePreferred()
        };
        IsCurrentlyDark = dark;

        var res = Application.Current?.Resources;
        if (res is null)
        {
            ThemeApplied?.Invoke(dark);
            return;
        }

        SetReelResources(res, dark, UseMeetingAccent);

        ThemeApplied?.Invoke(dark);
    }

    private static void SetReelResources(ResourceDictionary resources, bool dark, bool useMeetingAccent)
    {
        var paper = dark ? BrushedReelTokens.Dark : BrushedReelTokens.Light;
        var darkStage = BrushedReelTokens.Dark;
        var interactiveAccent = useMeetingAccent ? paper.MeetingAccent : paper.Accent;
        var interactiveAccentSoft = useMeetingAccent ? paper.MeetingAccentSoft : paper.ChipMist;
        var brushes = new (string Name, Color Color)[]
        {
            ("Canvas", paper.PlateTop),
            ("Sidebar", paper.Well),
            ("Topbar", paper.PlateTop),
            ("Surface", paper.Surface),
            ("Elevated", paper.Elevated),
            ("Recessed", paper.Well),
            ("StageBg", darkStage.StageBg),
            ("StageLift", darkStage.StageShadow),
            ("StagePanel", darkStage.StagePanel),
            ("StageHairline", darkStage.StageHairline),
            ("StageInk", darkStage.Readout),
            ("StageSecondary", darkStage.StageSecondary),
            ("StageTertiary", darkStage.StageTertiary),
            ("CapsuleBg", darkStage.StageBg),
            ("CapsuleInk", darkStage.Readout),
            ("CapsuleMuted", darkStage.StageSecondary),
            ("CapsuleBorder", darkStage.StageHairline),
            ("IslandBg", darkStage.StageBg),
            ("IslandInk", darkStage.Readout),
            ("IslandMuted", darkStage.StageSecondary),
            ("IslandBorder", darkStage.StageHairline),
            ("HomeCapsuleBg", paper.Surface),
            ("HomeCapsuleInk", paper.Ink),
            ("HomeCapsuleMuted", paper.Secondary),
            ("HomeCapsuleBorder", paper.EngraveDark),
            ("HomeCapsuleTabHover", paper.Elevated),
            ("HomeCapsuleTabActive", paper.Surface),
            ("HomeCapsuleTabActiveBorder", paper.EngraveDark),
            ("HomeCapsuleDivider", paper.HairlineSoft),
            ("Border", paper.EngraveDark),
            ("BorderStrong", paper.Sleeve),
            ("Ink", paper.Ink),
            ("Muted", paper.Secondary),
            ("Tertiary", paper.Tertiary),
            ("Accent", paper.Ink),
            ("AccentInk", paper.OnInk),
            ("AccentSoft", paper.Well),
            ("InteractiveAccent", interactiveAccent),
            ("InteractiveAccentSoft", interactiveAccentSoft),
            ("MeetingAccent", paper.MeetingAccent),
            ("MeetingAccentSoft", paper.MeetingAccentSoft),
            ("Success", paper.StateOk),
            ("SuccessSoft", paper.ChipSage),
            ("Alert", paper.Signal),
            ("AlertSoft", WithOpacity(paper.Signal, dark ? 0.16 : 0.12)),
            ("LiveVermilion", paper.Signal),
            ("UpdateAmber", paper.ChipButterInk),
            ("UpdateAmberSoft", paper.ChipButter),
            ("EngraveLight", paper.EngraveLight)
        };
        foreach (var (name, color) in brushes) SetBrush(resources, $"Dp{name}Brush", color);
        var sky = new SolidColorBrush(paper.PlateTop);
        sky.Freeze();
        resources["DpSkyBrush"] = sky;
        var face = new SolidColorBrush(paper.Surface);
        face.Freeze();
        resources["DpKnobBrush"] = face;
        var cut = new SolidColorBrush(paper.EngraveDark);
        cut.Freeze();
        resources["DpGrooveBrush"] = cut;
    }

    private static Color WithOpacity(Color color, double opacity) =>
        Color.FromArgb((byte)Math.Round(color.A * opacity), color.R, color.G, color.B);

    private void EnsureSystemEventsHook()
    {
        if (_listeningSystemEvents) return;
        _listeningSystemEvents = true;
        try
        {
            SystemEvents.UserPreferenceChanged += (_, e) =>
            {
                if (_lastMode != AppAppearanceMode.System) return;
                if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color)
                {
                    Application.Current?.Dispatcher?.BeginInvoke(() => Apply(_lastMode, _lastPreset));
                }
            };
        }
        catch
        {
            // Ignore in restricted environments.
        }
    }

    public static bool IsWindowsDarkModePreferred()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            var val = key?.GetValue("AppsUseLightTheme");
            if (val is int intVal) return intVal == 0;
        }
        catch
        {
            // Ignore registry lookup errors in restricted environments.
        }
        return false;
    }

    private static Color Rgb(byte r, byte g, byte b) => Color.FromRgb(r, g, b);
    private static Color Argb(byte a, byte r, byte g, byte b) => Color.FromArgb(a, r, g, b);

    private static void SetBrush(ResourceDictionary res, string key, Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        res[key] = brush;
    }
}
