import Foundation
import Testing
import TallyMeetingCore

struct MeetingDetectionTests {
    private struct Replay {
        var detector = MeetingDetection()
        var apps = Set(MeetingCallApp.allCases)
        var clock = 0
        var device: UInt32 = 1
        var recording = false
        var recordingID = "recording-1"
        var events: [String] = []

        @discardableResult
        mutating func advance(_ seconds: Int = 1, input: Set<MeetingCallApp>? = []) -> [MeetingReminder] {
            var notices: [MeetingReminder] = []
            for _ in 0..<seconds {
                clock += 1
                let frame = input.map { MeetingInputSample(apps: $0, devices: [device]) }
                if let notice = detector.sample(now: Double(clock), input: frame, enabled: apps,
                                                events: events, recordingID: recording ? recordingID : nil) {
                    notices.append(notice)
                }
            }
            return notices
        }
    }

    @Test("Only whitelisted audio input triggers. Foreground, media playback and short activations are ignored")
    func inputs() {
        #expect(MeetingCallApp.resolve(bundleID: "com.tencent.meeting") == .tencent)
        #expect(MeetingCallApp.resolve(bundleID: "com.electron.lark") == .feishu)
        #expect(MeetingCallApp.resolve(bundleID: "com.microsoft.teams2.modulehost") == .teams)
        #expect(MeetingCallApp.resolve(bundleID: "us.zoom.xos") == .zoom)
        #expect(MeetingCallApp.resolve(bundleID: "com.alibaba.DingTalkMac") == .dingtalk)
        #expect(MeetingCallApp.resolve(bundleID: "com.microsoft.teams2.unknown") == nil)
        #expect(MeetingCallApp.resolve(bundleID: "com.apple.Music") == nil)
        #expect(MeetingCallApp.resolve(bundleID: "app.tally.meeting") == nil)
        var replay = Replay()
        replay.apps.remove(.zoom)
        let playedMedia = replay.advance(400)
        let disabledZoom = replay.advance(30, input: [.zoom])
        let shortMic = replay.advance(3, input: [.teams])
        #expect(playedMedia.isEmpty && disabledZoom.isEmpty && shortMic.isEmpty)
        replay.advance()
        let stable = replay.advance(30, input: [.teams])
        #expect(stable.count == 27)
        #expect(Set(stable.map(\.id)).count == 1)
        replay.detector.dismiss()
        let ignored = replay.advance(360, input: [.teams])
        #expect(ignored.isEmpty)
        replay.advance(121)
        let next = replay.advance(4, input: [.teams])
        #expect(next.count == 1 && next[0].id != stable.first?.id)
    }

    @Test("No hang-up after short mute, devices changing, HAL failure or sleep. Ends once after 120 stable seconds")
    func interrupted() {
        var replay = Replay()
        replay.recording = true
        let active = replay.advance(10, input: [.feishu])
        #expect(active.isEmpty)
        replay.advance(90)
        replay.advance(10, input: [.feishu])
        let beforeChange = replay.advance(100)
        replay.device = 2
        let replugged = replay.advance(100)
        let unplugged = replay.advance(240, input: nil)
        let recovered = replay.advance(120)
        replay.clock += 1800
        let awake = replay.advance(120)
        #expect((beforeChange + replugged + unplugged + recovered + awake).isEmpty)
        let ended = replay.advance(20)
        #expect(ended.allSatisfy(\.ending) && Set(ended.map(\.id)).count == 1)
        replay.detector.dismiss()
        let continued = replay.advance(40)
        #expect(continued.isEmpty && replay.recording)
        replay.recording = false
        let idle = replay.advance(30)
        #expect(idle.isEmpty)
    }

    @Test("A previous call never offers to end a different recording")
    func replacedRecording() {
        var replay = Replay()
        replay.recording = true
        replay.advance(6, input: [.teams])
        replay.advance(25)
        replay.recordingID = "recording-2"
        let messages = replay.advance(130)
        #expect(messages.isEmpty)
    }

    @Test("Five-minute calendar window merges with microphone activity, snoozes, then forgets this occurrence")
    func calendar() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(!MeetingDetection.calendarDue(start: now + 301, end: now + 900, now: now))
        #expect(MeetingDetection.calendarDue(start: now + 300, end: now + 900, now: now))
        #expect(!MeetingDetection.calendarDue(start: now - 300, end: now, now: now))
        var replay = Replay()
        replay.events = ["weekly:1"]
        let scheduled = replay.advance()
        let joined = replay.advance(10, input: [.tencent])
        #expect(joined.last?.app == .tencent && joined.last?.id == scheduled.first?.id)
        replay.detector.snooze(now: Double(replay.clock))
        let muted = replay.advance(299, input: [.tencent])
        let prompted = replay.advance(input: [.tencent])
        #expect(muted.isEmpty && prompted.count == 1 && prompted.first?.id != scheduled.first?.id)
        replay.detector.dismiss()
        let ignored = replay.advance(200, input: [.tencent])
        #expect(ignored.isEmpty)
        replay.events = []
        replay.advance(130)
        replay.events = ["weekly:2"]
        let later = replay.advance()
        #expect(later.first?.calendarID == "weekly:2")
    }
}
