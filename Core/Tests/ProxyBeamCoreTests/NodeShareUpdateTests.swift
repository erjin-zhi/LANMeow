import Testing
@testable import ProxyBeamCore

struct NodeShareUpdateTests {
    private func proxy(_ host: String, _ port: UInt16, name: String = "Mac") throws -> ProxyNode {
        let target = ShareTarget(host: host, httpPort: port, socksPort: nil, serverPort: 7788, token: "test")
        return try #require(ProxyNode.lan(target, name: name))
    }

    @Test func addressChangePreservesLinkDeadlineAndAccesses() throws {
        let share = NodeShare()
        let saved = try proxy("proxy.example.org", 8080, name: "配置节点")
        let original = try proxy("192.0.2.10", 6152)
        let token = share.open(nodes: [saved], lanNode: original, autoCloseMinutes: 10, closeAfterRead: false)
        let before = try #require(share.status())
        #expect(before.nodeCount == 2)
        _ = share.read(token: token, format: .mihomo, remote: nil)

        share.updateLANNode(try proxy("192.0.2.11", 7890))
        #expect(share.status() == before)
        let text = try #require(share.read(token: token, format: .mihomo, remote: nil)?.text)
        #expect(text.contains("192.0.2.11") && text.contains("7890"))
        #expect(!text.contains("192.0.2.10"))
        #expect(text.contains(saved.server))
        #expect(share.accesses.count == 2)

        share.updateLANNode(nil)
        #expect(share.status()?.nodeCount == 1)
        share.updateLANNode(original)
        #expect(share.status() == before)
    }

    @Test func savedNodeIsNeverReplacedAndOneShotLogSurvives() throws {
        let share = NodeShare()
        let saved = try proxy("proxy.example.org", 8080)
        let token = share.open(nodes: [saved], autoCloseMinutes: 10, closeAfterRead: true)
        share.updateLANNode(try proxy("192.0.2.11", 7890))
        let text = try #require(share.read(token: token, format: .mihomo, remote: "192.0.2.8")?.text)
        #expect(text.contains(saved.server) && !text.contains("192.0.2.11"))
        #expect(!share.isOpen)
        #expect(share.accesses.first?.remote == "192.0.2.8")
    }

    @Test func missingOnlyNodeClosesTheShare() throws {
        let share = NodeShare()
        share.open(nodes: [], lanNode: try proxy("192.0.2.10", 6152), autoCloseMinutes: 10, closeAfterRead: false)
        share.updateLANNode(nil)
        #expect(!share.isOpen)
    }
}
