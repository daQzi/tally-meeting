public enum MeetingEdition {
    #if TALLY_OFFICIAL
    public static let storage = "TallyMeeting"
    public static let bundleID = "app.tally.meeting"
    public static let appName = "Tally Meeting"
    #else
    public static let storage = "TallyMeetingOpenSource"
    public static let bundleID = "app.tally.meeting.opensource"
    public static let appName = "Tally Meeting Open Source"
    #endif
}
