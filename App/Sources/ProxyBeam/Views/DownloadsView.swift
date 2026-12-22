import AppKit
import ProxyBeamCore
import SwiftUI

struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @State private var platform: ClientPlatform = .android

    var body: some View {
        Form {
            Section {
                Picker("平台", selection: $platform) {
                    ForEach(ClientPlatform.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } footer: {
                Text("其他设备扫码后，可以通过这台 Mac 下载 GitHub 上的安装包。点「预下载」可提前缓存到本机。标有「官网下载」的安装包由设备直接下载。")
            }

            Section("\(platform.displayName) 客户端") {
                ForEach(model.relay.catalog.directDownloads.filter { $0.platform == platform }) { item in
                    HStack(alignment: .top, spacing: 12) {
                        ClientBadge(id: item.id)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(.headline)
                            Text(item.summary).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Link("官网下载", destination: item.url)
                            .buttonStyle(.glass)
                            .help(item.url.absoluteString)
                    }
                    .padding(.vertical, 2)
                }
                if let listing = model.listings[platform] {
                    ForEach(listing.clients, id: \.id) { item in
                        ClientRow(item: item, platform: platform)
                    }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在获取最新版本…").foregroundStyle(.secondary)
                    }
                }
            }

            Section("缓存") {
                LabeledContent("已用空间", value: "\(formatBytes(model.cacheStatus.cacheBytes)) / \(model.cacheLimitGB) GB")
                LabeledContent("文件数", value: "\(model.cacheStatus.cachedFiles)")
                if model.cacheStatus.activeDownloads > 0 {
                    LabeledContent("进行中的下载", value: "\(model.cacheStatus.activeDownloads)")
                }
                HStack {
                    Button("在 Finder 中显示") {
                        let url = model.relay.currentSettings.cacheDirectory
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.glass)
                    Spacer()
                    Button("清空缓存", role: .destructive) { Task { await model.clearCache() } }
                        .buttonStyle(.glass)
                        .disabled(model.cacheStatus.cachedFiles == 0)
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.loadListing(platform, refreshVersions: true) }
                } label: {
                    Label("刷新版本", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("重新从 GitHub 获取版本信息")
                .disabled(model.loadingPlatforms.contains(platform))
            }
        }
        .task(id: platform) {
            if model.listings[platform] == nil { await model.loadListing(platform) }
        }
    }
}

struct ClientBadge: View {
    let id: String
    private static let images = ClientCatalog.icons.compactMapValues { NSImage(data: $0) }

    var body: some View {
        Group {
            if let image = Self.images[id] {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app").foregroundStyle(.secondary)
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct ClientRow: View {
    @Environment(AppModel.self) private var model
    let item: DownloadRelay.Listing.Item
    let platform: ClientPlatform

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ClientBadge(id: item.id)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(.headline)
                    if let version = item.version {
                        Text(version).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(item.summary).font(.callout).foregroundStyle(.secondary)
                if let primary = item.primary {
                    Text("\(primary.name) · \(formatBytes(Int64(primary.size)))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                } else if let error = item.error {
                    StatusLabel(text: error, tone: .warning).font(.callout)
                }
            }
            Spacer()
            if let primary = item.primary {
                if primary.cached {
                    StatusLabel(text: "已缓存", tone: .ok).font(.callout)
                } else if model.prefetching.contains("\(item.id)/\(primary.name)") {
                    ProgressView().controlSize(.small)
                } else {
                    Button("预下载") {
                        Task { await model.prefetch(client: item.id, file: primary.name, platform: platform) }
                    }
                    .buttonStyle(.glass)
                    .help("提前下载到缓存，设备再下载时就是局域网速度")
                }
            }
        }
        .padding(.vertical, 2)
    }
}
