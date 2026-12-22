import AppKit
import Foundation
import Observation
import ProxyBeamCore
import UniformTypeIdentifiers

/// 「节点转换」页的状态：读哪个配置（Surge 或 Clash）、勾选哪些节点、导出和共享。
/// 节点内容（地址、密码、私钥）只放在内存里，不写进偏好设置。
@MainActor
@Observable
final class NodesModel {
    // MARK: 来源

    private(set) var profileFiles: [NodeProfile.ProfileFile] = []
    /// 用户选的配置文件；只记路径
    var profileURL: URL? = UserDefaults.standard.string(forKey: "nodes.profile").map { URL(fileURLWithPath: $0) } {
        didSet {
            UserDefaults.standard.set(profileURL?.path, forKey: "nodes.profile")
            if profileURL != oldValue {
                sshKeys.removeAll()
                sshKeyFiles.removeAll()
                excluded.removeAll()
                if !extraLists.isEmpty {
                    extraLists.removeAll() // 同时触发重新读取
                    return
                }
            }
            reload()
        }
    }
    /// 额外勾选的 `.list` 节点文件（只用于 Surge 配置）
    var extraLists: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "nodes.extraLists") ?? []) {
        didSet {
            UserDefaults.standard.set(Array(extraLists), forKey: "nodes.extraLists")
            reload()
        }
    }
    var includeLAN: Bool = UserDefaults.standard.object(forKey: "nodes.includeLAN") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeLAN, forKey: "nodes.includeLAN") }
    }

    private(set) var profile: NodeProfile?
    private(set) var loadError: String?
    /// 取消勾选的节点名称
    var excluded: Set<String> = []
    /// ssh 节点名称 → 私钥内容（只在内存里）
    private(set) var sshKeys: [String: String] = [:]
    private(set) var sshKeyFiles: [String: String] = [:]

    // MARK: 导出

    var format: NodeFormat = NodeFormat(rawValue: UserDefaults.standard.string(forKey: "nodes.format") ?? "") ?? .mihomo {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: "nodes.format") }
    }

    // MARK: 共享

    /// 0 表示不自动关闭
    var autoCloseMinutes: Int = UserDefaults.standard.object(forKey: "nodes.autoClose") as? Int ?? 10 {
        didSet { UserDefaults.standard.set(autoCloseMinutes, forKey: "nodes.autoClose") }
    }
    var closeAfterRead: Bool = UserDefaults.standard.bool(forKey: "nodes.closeAfterRead") {
        didSet { UserDefaults.standard.set(closeAfterRead, forKey: "nodes.closeAfterRead") }
    }
    private(set) var shareStatus: NodeShare.Status?
    private(set) var accesses: [NodeShare.Access] = []
    var lastError: String?

    private let share: NodeShare
    /// Mac 局域网代理，由 AppModel 提供
    var lanTarget: () -> ShareTarget? = { nil }
    /// 本机共享服务的地址（`http://ip:port`），服务没运行时为 nil
    var serverBaseURL: () -> String? = { nil }
    private var tickTask: Task<Void, Never>?

    init(share: NodeShare) {
        self.share = share
        share.setOnChange { [weak self] in
            Task { @MainActor in self?.refreshShare() }
        }
    }

    // MARK: 计算属性

    var lanNode: ProxyNode? {
        guard includeLAN, let target = lanTarget(), let node = ProxyNode.lan(target),
              profile?.nodes.contains(where: { $0.name == node.name }) != true else { return nil }
        return node
    }

    /// 全部节点：Mac 局域网代理在最前，ssh 节点填上已选的私钥（Clash 配置里已经带了私钥的，没选就用配置里的）
    var nodes: [ProxyNode] {
        var list = profile?.nodes ?? []
        for index in list.indices where list[index].kind == .ssh {
            if let key = sshKeys[list[index].name] { list[index].sshPrivateKey = key }
        }
        if let lanNode { list.insert(lanNode, at: 0) }
        return list
    }

    var selectedNodes: [ProxyNode] {
        nodes.filter { $0.kind != .unsupported && !excluded.contains($0.name) }
    }

    var result: ConversionResult { NodeConverter.convert(selectedNodes, to: format) }

    /// 当前 Surge 配置目录里的 `.list` 文件
    var listFiles: [NodeProfile.ProfileFile] {
        guard let profileURL, profileSource == .surge else { return [] }
        let directory = profileURL.deletingLastPathComponent().standardizedFileURL.path
        return profileFiles.filter { $0.isList && $0.url.deletingLastPathComponent().standardizedFileURL.path == directory }
    }

    /// 可以选的配置（`.list` 只当额外节点文件，不单独列出）
    var confFiles: [NodeProfile.ProfileFile] { profileFiles.filter { !$0.isList } }

    /// 按软件分组，组的顺序按各组最近修改的配置
    var confGroups: [(app: String, files: [NodeProfile.ProfileFile])] {
        var order: [String] = []
        var groups: [String: [NodeProfile.ProfileFile]] = [:]
        for file in confFiles {
            if groups[file.app] == nil { order.append(file.app) }
            groups[file.app, default: []].append(file)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    var profileSource: NodeProfile.Source? {
        guard let profileURL else { return nil }
        return profileFiles.first { $0.url == profileURL }?.source ?? (try? NodeProfile.source(of: profileURL))
    }

    var isSharing: Bool { shareStatus != nil }
    var canStartSharing: Bool { serverBaseURL() != nil && !selectedNodes.isEmpty }

    // MARK: 读取

    func refreshFiles() {
        profileFiles = NodeProfile.profileFiles()
        if profileURL == nil || !FileManager.default.fileExists(atPath: profileURL!.path) {
            if let latest = confFiles.first { profileURL = latest.url; return }
        }
        reload()
    }

    func reload() {
        guard let profileURL else { profile = nil; return }
        let extras = listFiles.map(\.url).filter { extraLists.contains($0.path) }
        do {
            let updated = try NodeProfile.load(profileURL, extraFiles: extras)
            // 同一个文件也可能已被改写，只为未变化的 SSH 节点保留手选私钥。
            for name in sshKeys.keys {
                let previous = profile?.nodes.first { $0.name == name }
                if previous == nil || previous != updated.nodes.first(where: { $0.name == name }) {
                    removeSSHKey(for: name)
                }
            }
            profile = updated
            loadError = nil
        } catch {
            profile = nil
            loadError = "读不到 \(profileURL.lastPathComponent)：\(error.localizedDescription)"
        }
    }

    func chooseProfile() {
        let panel = NSOpenPanel()
        panel.title = "选择配置文件"
        panel.message = "Surge 的 .conf / .list，或者 Clash / mihomo 的 .yaml"
        panel.allowedContentTypes = ["conf", "list", "yaml", "yml"].compactMap { UTType(filenameExtension: $0) } + [.yaml, .plainText]
        panel.directoryURL = profileURL?.deletingLastPathComponent() ?? SurgeProfile.configDirectories().first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !profileFiles.contains(where: { $0.url == url }) {
            profileFiles.insert(.init(url: url, modified: Date(), app: "其他"), at: 0)
        }
        profileURL = url
    }

    func chooseSSHKey(for name: String) {
        let panel = NSOpenPanel()
        panel.title = "为「\(name)」选择私钥"
        panel.message = "选一个本机的 SSH 私钥文件。私钥内容会写进导出的配置，只在内存里保留到退出。"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadSSHKey(at: url, for: name)
    }

    func loadSSHKey(at url: URL, for name: String) {
        do {
            sshKeys[name] = try ProxyNode.readSSHKey(at: url)
            sshKeyFiles[name] = url.lastPathComponent
            excluded.remove(name)
        } catch {
            lastError = String(describing: error)
        }
    }

    func removeSSHKey(for name: String) {
        sshKeys[name] = nil
        sshKeyFiles[name] = nil
    }

    func setAll(_ selected: Bool) {
        excluded = selected ? [] : Set(nodes.map(\.name))
    }

    // MARK: 导出

    func export() {
        let result = self.result
        let panel = NSSavePanel()
        panel.title = "导出\(format.title)"
        panel.nameFieldStringValue = format.fileName
        panel.message = "文件里有节点地址和密码，只有你自己能读（权限 600）。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(result.text.utf8).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            lastError = "导出失败：\(error.localizedDescription)"
        }
    }

    // MARK: 共享

    func setSharing(_ on: Bool) {
        if on {
            var snapshot = selectedNodes
            guard serverBaseURL() != nil, !snapshot.isEmpty else { return }
            let lan = snapshot.first == lanNode ? snapshot.removeFirst() : nil
            share.open(nodes: snapshot, lanNode: lan, autoCloseMinutes: autoCloseMinutes, closeAfterRead: closeAfterRead)
        } else {
            share.close()
        }
        refreshShare()
    }

    func updateLANNode() {
        share.updateLANNode(lanTarget().flatMap { ProxyNode.lan($0) })
    }

    func link(for app: NodeShare.ImportApp) -> String? {
        guard let status = shareStatus, let base = serverBaseURL() else { return nil }
        return app.link(baseURL: base, token: status.token)
    }

    func url(for format: NodeFormat) -> String? {
        guard let status = shareStatus, let base = serverBaseURL() else { return nil }
        return NodeShare.url(baseURL: base, token: status.token, format: format)
    }

    private func refreshShare() {
        shareStatus = share.status()
        accesses = share.accesses
        if shareStatus != nil {
            startTicking()
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    /// 共享期间每秒检查一次，到时间就关掉（界面上的倒计时也靠它刷新）
    private func startTicking() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let status = self.share.status()
                if status != self.shareStatus { self.shareStatus = status }
                if status == nil { self.tickTask = nil; return }
            }
        }
    }
}
