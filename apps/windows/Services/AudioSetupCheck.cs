namespace DingPin.Windows.Meeting.Services;

// A quiet device can have permission. Only a non-silent signal proves the channel worked.
internal readonly record struct AudioSetupCheck(bool System, bool Microphone)
{
    internal static AudioSetupCheck FromPeaks(double system, double microphone) =>
        new(system > 0.001, microphone > 0.001);

    internal bool Verified(bool system, bool microphone) =>
        (system || microphone) && (!system || System) && (!microphone || Microphone);
}
