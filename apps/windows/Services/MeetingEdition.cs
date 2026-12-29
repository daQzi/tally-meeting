namespace DingPin.Windows.Services;

public static class MeetingEdition
{
#if TALLY_OFFICIAL
    public const string Storage = "TallyMeeting";
#else
    public const string Storage = "TallyMeetingOpenSource";
#endif
}
