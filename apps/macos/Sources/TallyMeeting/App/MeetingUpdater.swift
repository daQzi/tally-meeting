import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

private final class MeetingReleaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard task.originalRequest?.url?.host == "github.com", let url = request.url,
              url.scheme == "https", url.host == "release-assets.githubusercontent.com",
              url.user == nil, url.password == nil, url.port == nil else { completionHandler(nil); return }
        completionHandler(request)
    }
}

@MainActor @Observable
final class MeetingUpdater {
    #if TALLY_OFFICIAL && !TALLY_DEV
    static let enabled = true
    #else
    static let enabled = false
    #endif
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static var versionLabel: String { version.isEmpty ? MeetingEdition.appName : "v" + version }
    enum State { case idle, checking, current, available, downloading, ready, failed }
    private(set) var state: State = .idle
    private(set) var release: MeetingRelease?
    private var package: MeetingRelease.Package?
    private var file: URL?
    private var work: Task<Void, Never>?
    var hasUpdate: Bool { package != nil }
    var automatic = UserDefaults.standard.object(forKey: "meeting.autoUpdateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "meeting.autoUpdateCheck") }
    }
    var actionTitle: String {
        if state == .checking { return L10n.tr("update.checking", default: "Checking…") }
        return hasUpdate ? L10n.tr("update.available", default: "Update available") : L10n.tr("update.check", default: "Check for updates")
    }

    func checkIfDue() {
        guard Self.enabled, automatic, !hasUpdate,
              Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "meeting.lastCheck") > 86_400 else { return }
        check()
    }

    func check() {
        guard Self.enabled, work == nil, !hasUpdate else { return }
        state = .checking
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "meeting.lastCheck")
        work = Task {
            defer { work = nil }
            do {
                guard let config = Bundle.main.url(forResource: "cloud_endpoints", withExtension: "json"),
                      let data = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any],
                      let releases = data["releases"] as? [String: String], releases["latest_api_url"] == MeetingRelease.latest,
                      let url = URL(string: MeetingRelease.latest) else { throw URLError(.badURL) }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("Tally-Meeting/" + Self.version, forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await URLSession.shared.data(for: request, delegate: MeetingReleaseRedirects())
                guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url else { throw URLError(.badServerResponse) }
                let info = try JSONDecoder().decode(MeetingRelease.self, from: bytes)
                #if arch(arm64)
                let arch = "arm64"
                #else
                let arch = "x86_64"
                #endif
                package = try info.package(current: Self.version, architecture: arch)
                release = hasUpdate ? info : nil
                state = hasUpdate ? .available : .current
            } catch { state = .failed }
        }
    }

    func download() {
        guard Self.enabled, let package, work == nil else { return }
        state = .downloading
        work = Task {
            defer { work = nil }
            do {
                let (temp, response) = try await URLSession.shared.download(from: package.url, delegate: MeetingReleaseRedirects())
                defer { if FileManager.default.fileExists(atPath: temp.path) { try? FileManager.default.removeItem(at: temp) } }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try await Task.detached { try package.verify(temp) }.value
                try Task.checkCancellation()
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dmg")
                try FileManager.default.moveItem(at: temp, to: destination)
                file = destination
                state = .ready
            } catch { state = Task.isCancelled ? .available : .failed }
        }
    }

    func cancel() { work?.cancel() }

    func install(appState: MeetingAppState) {
        guard Self.enabled, let package, let file, state == .ready, !appState.updateBlocked else { return }
        do {
            try package.verify(file)
            guard !appState.updateBlocked, NSWorkspace.shared.open(file) else { throw URLError(.cannotOpenFile) }
        } catch { state = .failed }
    }
}

extension MeetingAppState {
    var updateBlocked: Bool {
        guard let c = standaloneListenCoordinator else { return requiresLogin }
        return requiresLogin || !c.canStartRecording || c.isPaused || c.isHistoryChatStreaming || c.isPushingWebhook
    }
}

struct MeetingUpdateView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette

    var body: some View {
        @Bindable var update = appState.updater
        VStack(spacing: 16) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 64, height: 64)
            Text(MeetingEdition.appName).font(.headline)
            Text(MeetingUpdater.versionLabel).foregroundStyle(palette.homeMuted)
            if MeetingUpdater.enabled {
                if let release = update.release {
                    Text(L10n.tr("update.available", default: "Update available") + " · v" + release.version).font(.headline)
                    Text(String((release.body ?? "").prefix(1200))).font(.callout).textSelection(.enabled)
                }
                if update.state == .failed { Text(L10n.tr("update.failed", default: "Update failed")).foregroundStyle(palette.alertVermilion) }
                if update.state == .current { Text(L10n.tr("update.current", default: "Up to date")) }
                switch update.state {
                case .checking: ProgressView(update.actionTitle)
                case .downloading:
                    ProgressView(L10n.tr("update.downloading", default: "Downloading…"))
                    Button(L10n.tr("common.cancel", default: "Cancel")) { update.cancel() }
                case .ready:
                    if appState.updateBlocked { Text(L10n.tr("update.busy", default: "Finish the meeting before installing.")) }
                    Button(L10n.tr("update.install", default: "Open installer")) { update.install(appState: appState) }
                        .disabled(appState.updateBlocked)
                default:
                    if update.hasUpdate {
                        Button(L10n.tr("update.download", default: "Download update")) { update.download() }
                    } else {
                        Button(update.actionTitle) { update.check() }
                    }
                }
                Divider()
                Toggle(L10n.tr("update.automatic", default: "Check automatically"), isOn: $update.automatic).toggleStyle(.switch)
            }
        }.frame(maxWidth: .infinity).padding(16).background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14))
    }
}
