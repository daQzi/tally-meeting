import Foundation
import TallyMeetingCore

@main
struct TallyMeetingCLIEntry {
    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())

        // Detect `mcp` stdio server mode
        if let mcpIdx = rawArgs.firstIndex(of: "mcp") {
            var dbURL: URL?
            var scopedMeetingID: String?
            var i = 0
            while i < rawArgs.count {
                if rawArgs[i] == "--db", i + 1 < rawArgs.count {
                    dbURL = URL(fileURLWithPath: rawArgs[i + 1])
                    i += 2
                } else if rawArgs[i] == "--meeting", i + 1 < rawArgs.count, i > mcpIdx {
                    scopedMeetingID = rawArgs[i + 1]
                    i += 2
                } else {
                    i += 1
                }
            }

            let handler = MeetingCLIAndMCPCore.StdioMCPHandler(
                databaseURL: dbURL,
                scopedMeetingID: scopedMeetingID
            )
            while let line = readLine(strippingNewline: true) {
                if let response = handler.handleRequestLine(line) {
                    if let data = (response + "\n").data(using: .utf8) {
                        FileHandle.standardOutput.write(data)
                    }
                }
            }
            return
        }

        let result = MeetingCLIAndMCPCore.runCLI(arguments: rawArgs)
        if !result.stdout.isEmpty {
            print(result.stdout)
        }
        if !result.stderr.isEmpty {
            FileHandle.standardError.write(Data((result.stderr + "\n").utf8))
        }
        if result.exitCode != 0 {
            exit(result.exitCode)
        }
    }
}
