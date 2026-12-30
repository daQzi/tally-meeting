#if TALLY_OFFICIAL
import TallySharedCore

/// The pinned account library treats failed refreshes as offline. Only a 401 for the
/// current authenticated request should invalidate a restored Meeting session.
@MainActor
public final class MeetingCloudSession {
    private weak var account: CloudAccountManager?
    private var invalidating = false

    public static func makeAccount(
        secretStore: KeychainSecretStore,
        config: CloudConfig? = nil,
        defaultsKeyPrefix: String = MeetingEdition.cloudDefaultsPrefix,
        request: @escaping CloudHTTPRequestHandler = PinnedCACloudTransport.shared.request
    ) -> CloudAccountManager {
        let session = MeetingCloudSession()
        let account = CloudAccountManager(
            config: config, secretStore: secretStore, enableHostSync: false, defaultsKeyPrefix: defaultsKeyPrefix
        ) { method, url, headers, body, timeout in
            let response = await request(method, url, headers, body, timeout)
            if response.status == 401, !url.hasSuffix("/v1/auth/logout"), let auth = headers["Authorization"] {
                await session.invalidateIfCurrent(authorization: auth)
            }
            return response
        }
        session.account = account
        return account
    }

    private func invalidateIfCurrent(authorization: String) async {
        guard !invalidating, let account, account.isAuthenticated,
              authorization == "Bearer " + account.currentAccessTokenSnapshot() else { return }
        invalidating = true
        defer { invalidating = false }
        await account.logout()
    }
}
#endif
