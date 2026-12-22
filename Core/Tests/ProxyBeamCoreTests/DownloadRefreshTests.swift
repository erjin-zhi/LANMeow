import Hummingbird
import HummingbirdTesting
import Synchronization
import Testing
@testable import ProxyBeamCore

struct DownloadRefreshTests {
    @Test func manualRefreshBypassesAndUpdatesReleaseCache() async throws {
        let version = Mutex("v1")
        let router = Router()
        router.get("/repos/example/client/releases/latest") { _, _ in
            let tag = version.withLock { $0 }
            return #"{"tag_name":"\#(tag)","assets":[]}"#
        }
        try await Application(router: router).test(.live) { server in
            let port = try #require(server.port)
            var settings = DownloadRelay.Settings()
            settings.apiBase = "http://localhost:\(port)"
            settings.githubToken = nil
            let client = ClientCatalog.Client(id: "test", name: "Test", repo: "example/client", summary: "",
                                              platforms: ["android": .init(primary: "app.apk")])
            let catalog = ClientCatalog(clients: [client], directDownloads: [], ios: [])
            let relay = DownloadRelay(catalog: catalog, settings: settings)

            func listedVersion(forceRefresh: Bool = false) async -> String? {
                await relay.listing(for: .android, linkPrefix: "/dl/test", forceRefresh: forceRefresh).clients.first?.version
            }
            #expect(await listedVersion() == "v1")
            version.withLock { $0 = "v2" }
            #expect(await listedVersion() == "v1")
            #expect(await listedVersion(forceRefresh: true) == "v2")
            #expect(await listedVersion() == "v2")
        }
    }
}
