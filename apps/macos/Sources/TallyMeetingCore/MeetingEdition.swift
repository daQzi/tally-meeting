public enum MeetingEdition {
    #if TALLY_DEV
    public static let storage = "TallyMeetingDev"
    public static let bundleID = "app.tally.meeting.dev"
    public static let appName = "Tally Meeting Dev"
    public static let notesFolder = "Tally Notes Dev"
    public static let modelStorage = storage
    public static let cloudDefaultsPrefix = "tally.meeting.dev.cloud."
    #elseif TALLY_OFFICIAL
    public static let storage = "TallyMeeting"
    public static let bundleID = "app.tally.meeting"
    public static let appName = "Tally Meeting"
    public static let notesFolder = "Tally Notes"
    public static let modelStorage = "Tally"
    public static let cloudDefaultsPrefix = "tally.meeting.cloud."
    #else
    public static let storage = "TallyMeetingOpenSource"
    public static let bundleID = "app.tally.meeting.opensource"
    public static let appName = "Tally Meeting Open Source"
    public static let notesFolder = "Tally Notes Open Source"
    public static let modelStorage = storage
    #endif
}
