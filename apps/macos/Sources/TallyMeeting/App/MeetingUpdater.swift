import AppKit
#if TALLY_OFFICIAL && !TALLY_DEV
import Sparkle
#endif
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
final class MeetingUpdater: NSObject {
    #if TALLY_OFFICIAL && !TALLY_DEV
    static let enabled = true
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private weak var appState: MeetingAppState?
    #else
    static let enabled = false
    #endif
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static var versionLabel: String { version.isEmpty ? MeetingEdition.appName : "v" + version }
    enum State { case idle, checking, current, available, installing, failed }
    private(set) var state: State = .idle
    private(set) var release: MeetingRelease?
    private var package: MeetingRelease.Package?
    private var feedURL: String?
    private var build: Int?
    private var lastCheck: Date?
    private var minimum = UserDefaults.standard.string(forKey: "meeting.minimumVersion")
    private(set) var prompt = false
    var hasUpdate: Bool { release != nil }
    var required: Bool { Self.enabled && MeetingRelease.requiresUpdate(current: Self.version, minimum: minimum) }
    var busy: Bool { state == .checking || state == .installing }
    var automatic = UserDefaults.standard.object(forKey: "meeting.autoUpdateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "meeting.autoUpdateCheck") }
    }
    private(set) var beta = UserDefaults.standard.bool(forKey: "meeting.betaUpdates")

    func setBeta(_ value: Bool) {
        guard !busy, !required, value != beta else { return }
        beta = value
        UserDefaults.standard.set(value, forKey: "meeting.betaUpdates")
        release = nil
        prompt = false
        check()
    }

    func checkIfDue() {
        guard Self.enabled, automatic || required, !hasUpdate,
              lastCheck.map({ Date().timeIntervalSince($0) >= 86_400 }) ?? true else { return }
        check(onLaunch: true)
    }

    func check(onLaunch: Bool = false) {
        guard Self.enabled, !busy else { return }
        state = .checking
        lastCheck = Date()
        Task {
            do {
                guard let config = Bundle.main.url(forResource: "cloud_endpoints", withExtension: "json"),
                      let data = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any],
                      data["build_flavor"] as? String == "official",
                      let releases = data["releases"] as? [String: String],
                      releases["latest_api_url"] == MeetingRelease.latest, releases["list_api_url"] == MeetingRelease.list,
                      let url = URL(string: beta ? MeetingRelease.list : MeetingRelease.latest),
                      let buildString = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                      let installed = Int(buildString) else { throw URLError(.badURL) }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("Tally-Meeting/" + Self.version, forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await URLSession.shared.data(for: request, delegate: MeetingReleaseRedirects())
                guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url else { throw URLError(.badServerResponse) }
                let decoder = JSONDecoder()
                let items = try beta ? decoder.decode([MeetingRelease].self, from: bytes) : [decoder.decode(MeetingRelease.self, from: bytes)]
                #if arch(arm64)
                let arch = "arm64"
                #else
                let arch = "x86_64"
                #endif
                if let item = try MeetingRelease.newest(items, current: Self.version, beta: beta),
                   let archive = try item.package(current: Self.version, architecture: arch, beta: beta) {
                    let feed = try item.feed()
                    let manifest = try item.manifest()
                    let (metadata, result) = try await URLSession.shared.data(
                        for: URLRequest(url: manifest.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20),
                        delegate: MeetingReleaseRedirects())
                    guard (result as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let policy = try item.policy(metadata, current: Self.version, build: installed, beta: beta)
                    package = archive
                    feedURL = feed.url.absoluteString
                    build = policy.build
                    minimum = policy.minimum
                    release = item
                    state = .available
                    prompt = onLaunch || required
                } else {
                    guard !items.isEmpty else { throw URLError(.badServerResponse) }
                    release = nil
                    minimum = nil
                    prompt = false
                    state = .current
                }
                UserDefaults.standard.set(minimum, forKey: "meeting.minimumVersion")
            } catch { state = .failed }
        }
    }

    func dismiss() {
        if !required && !busy { prompt = false }
    }

    func install(appState: MeetingAppState) {
        #if TALLY_OFFICIAL && !TALLY_DEV
        guard !busy, !appState.updateBlocked, hasUpdate, feedURL != nil else { return }
        guard Bundle.main.bundlePath.hasSuffix(".app"),
              let key = Bundle.main.infoDictionary?["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32 else { state = .failed; return }
        self.appState = appState
        if controller == nil {
            let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
            controller = updater
            updater.updater.automaticallyChecksForUpdates = false
            updater.startUpdater()
        }
        guard let controller, controller.updater.canCheckForUpdates else { state = .failed; return }
        state = .installing
        controller.checkForUpdates(nil)
        #endif
    }
}

#if TALLY_OFFICIAL && !TALLY_DEV
extension MeetingUpdater: SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? { feedURL }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard let package, let build, item.fileURL == package.url, item.contentLength == UInt64(package.size),
              item.displayVersionString == release?.version, item.versionString == String(build),
              appState?.updateBlocked == false else { throw URLError(.cannotDecodeContentData) }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // A new recording may have started while Sparkle was downloading.
        appState?.updateBlocked == false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        state = error == nil ? .available : .failed
    }
}
#endif

extension MeetingAppState {
    var updateBlocked: Bool {
        guard let c = standaloneListenCoordinator else { return requiresLogin }
        return requiresLogin || MeetingRelease.blocksInstallation(
            canStartRecording: c.canStartRecording, paused: c.isPaused, pendingWrites: c.pendingHistoryWrites,
            historyChat: c.isHistoryChatStreaming, sendingWebhook: c.isPushingWebhook)
    }

    var showUpdatePrompt: Bool {
        (updater.required || updater.prompt) && !updateBlocked && !isShowingPermissionGuide
    }
}

struct MeetingLicensesButton: View {
    var models = false

    var body: some View {
        Button {
            if let url = Bundle.main.url(forResource: "Tally-Licenses", withExtension: "txt"),
               NSWorkspace.shared.open(url) { return }
            let alert = NSAlert()
            alert.messageText = L10n.tr("legal.unavailable", default: "Could not open the license file.")
            alert.runModal()
        } label: {
            Label(models ? L10n.tr("legal.models", default: "Model credits and licenses")
                         : L10n.tr("legal.sources", default: "Licenses and source code"), systemImage: "doc.text")
        }
        .buttonStyle(.link)
    }
}

struct MeetingUpdateView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    var dialog = false

    var body: some View {
        @Bindable var update = appState.updater
        VStack(spacing: 16) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 54, height: 54)
            Text(MeetingEdition.appName).font(.headline)
            Text(MeetingUpdater.versionLabel).foregroundStyle(palette.homeMuted)
            MeetingLicensesButton()
            if MeetingUpdater.enabled {
                if update.required { Text(L10n.tr("update.required_title", default: "Update required")).font(.headline) }
                if let release = update.release {
                    Text(L10n.tr("update.available", default: "Update available") + " · v" + release.version).font(.headline)
                    ScrollView {
                        Text(String((release.body ?? "").prefix(1200))).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 170)
                }
                if update.state == .failed { Text(L10n.tr("update.failed", default: "Update failed")).foregroundStyle(palette.alertVermilion) }
                if update.state == .current { Text(L10n.tr("update.current", default: "Up to date")) }
                if update.hasUpdate && appState.updateBlocked {
                    Text(L10n.tr("update.busy", default: "Finish recording and processing before installing."))
                }
                if update.busy {
                    ProgressView(update.state == .checking ? L10n.tr("update.checking", default: "Checking…")
                                 : L10n.tr("update.downloading", default: "Downloading…"))
                }
                HStack {
                    if dialog {
                        if update.required {
                            Button(L10n.tr("update.quit", default: "Quit")) { NSApp.terminate(nil) }
                        } else {
                            Button(L10n.tr("update.remind_later", default: "Later")) { update.dismiss() }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                    if !dialog || update.required {
                        Button(L10n.tr("update.check", default: "Check for updates")) { update.check() }
                    }
                    if update.hasUpdate {
                        Button(dialog ? L10n.tr("update.now", default: "Update now") :
                                L10n.tr("update.download_install", default: "Download and install")) {
                            update.install(appState: appState)
                        }
                        .disabled(appState.updateBlocked)
                        .keyboardShortcut(.defaultAction)
                    }
                }.disabled(update.busy)
                if !dialog {
                    Divider()
                    Picker(L10n.tr("update.channel_title", default: "Update channel"),
                           selection: Binding(get: { update.beta }, set: { update.setBeta($0) })) {
                        Text(L10n.tr("update.channel_stable", default: "Stable")).tag(false)
                        Text(L10n.tr("update.channel_beta", default: "Beta")).tag(true)
                    }.disabled(update.busy || update.required)
                    Toggle(L10n.tr("update.automatic", default: "Check automatically"), isOn: $update.automatic)
                        .toggleStyle(.switch).disabled(update.required)
                }
            }
        }.frame(maxWidth: .infinity).padding(16).background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14))
    }
}
