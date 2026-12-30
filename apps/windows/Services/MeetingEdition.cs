namespace DingPin.Windows.Services;

public static class MeetingEdition
{
#if TALLY_DEV
    public const string Storage = "TallyMeetingDev";
    public const string Name = "Tally Meeting Dev";
    public const string NotesFolder = "Tally Notes Dev";
    public const string ModelStorage = Storage;
#elif TALLY_OFFICIAL
    public const string Storage = "TallyMeeting";
    public const string Name = "Tally Meeting";
    public const string NotesFolder = "Tally Notes";
    public const string ModelStorage = "DingPin";
#else
    public const string Storage = "TallyMeetingOpenSource";
    public const string Name = "Tally Meeting Open Source";
    public const string NotesFolder = "Tally Notes Open Source";
    public const string ModelStorage = Storage;
#endif
}
