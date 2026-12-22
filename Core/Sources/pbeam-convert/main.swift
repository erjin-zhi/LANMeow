import Foundation
import ProxyBeamCore

// 节点转换命令行：读 Surge 或 Clash / mihomo 配置里的节点，转换成其他客户端的格式。只在本机运行，不开任何端口。
//   pbeam-convert [配置文件] --to <格式> [--include 节点文件]... [--lan] [--ssh-key [节点名=]私钥路径]...
//                 [--only 名称,名称] [-o 输出文件]
//   pbeam-convert [配置文件] --list      列出节点和各格式是否支持
//   pbeam-convert --profiles             列出本机的 Surge / Clash 配置文件

let usage = """
用法：pbeam-convert [配置文件] --to <格式> [选项]
      pbeam-convert [配置文件] --list
      pbeam-convert --profiles

格式：\(NodeFormat.allCases.map(\.rawValue).joined(separator: " | "))

选项：
  --include <文件>          额外读一个 Surge 节点文件（如 Proxies.list），可以写多次
  --lan                     加上\(ProductName.display) 探测到的 Mac 局域网代理
  --ssh-key [节点名=]<路径>  给 ssh 节点指定私钥；不写节点名就用于所有 ssh 节点
  --only <名称,名称>        只转这些节点
  -o <文件>                 写到文件（权限 600），不写就输出到终端

配置文件可以是 Surge 的 .conf / .list，也可以是 Clash / mihomo 的 .yaml。
不写配置文件时，用本机最近修改的一个配置（--profiles 列出的第一个）。转换报告输出到 stderr。
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func note(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("-h") || args.contains("--help") {
    print(usage)
    exit(args.isEmpty ? 1 : 0)
}

var configPath: String?
var format: NodeFormat?
var includes: [String] = []
var includeLAN = false
var sshKeys: [(name: String?, path: String)] = []
var only: Set<String>?
var outputPath: String?
var listOnly = false

var index = 0
@MainActor func next(_ flag: String) -> String {
    index += 1
    guard index < args.count else { fail("\(flag) 后面缺少参数") }
    return args[index]
}
while index < args.count {
    let arg = args[index]
    switch arg {
    case "--to":
        let value = next(arg)
        guard let parsed = NodeFormat(rawValue: value) else { fail("不认识的格式 \(value)，可选：\(NodeFormat.allCases.map(\.rawValue).joined(separator: "、"))") }
        format = parsed
    case "--include": includes.append(next(arg))
    case "--lan": includeLAN = true
    case "--ssh-key":
        let value = next(arg)
        if let equal = value.firstIndex(of: "="), !value.hasPrefix("/"), !value.hasPrefix("~") {
            sshKeys.append((String(value[..<equal]), String(value[value.index(after: equal)...])))
        } else {
            sshKeys.append((nil, value))
        }
    case "--only": only = Set(next(arg).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    case "-o", "--output": outputPath = next(arg)
    case "--list": listOnly = true
    case "--profiles":
        let files = NodeProfile.profileFiles()
        if files.isEmpty { fail("没有找到 Surge 或 Clash 的配置文件") }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        for file in files {
            let title = file.title.map { "（\($0)）" } ?? ""
            print("\(formatter.string(from: file.modified))  \(file.app)\t\(file.url.path)\(title)")
        }
        exit(0)
    default:
        if arg.hasPrefix("-") { fail("不认识的选项 \(arg)\n\n\(usage)") }
        configPath = arg
    }
    index += 1
}

@MainActor func expand(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
}

let configURL: URL
if let configPath {
    configURL = expand(configPath)
} else if let latest = NodeProfile.profileFiles().first(where: { !$0.isList }) {
    configURL = latest.url
    note("使用 \(latest.app) 的 \(latest.name)：\(latest.url.path)")
} else {
    fail("没有找到 Surge 或 Clash 的配置文件，请写上配置文件路径")
}

var profile: NodeProfile
do {
    profile = try NodeProfile.load(configURL, extraFiles: includes.map(expand))
} catch {
    fail("读不到 \(configURL.path)：\(error.localizedDescription)")
}
for warning in profile.warnings { note("提示：\(warning)") }

var nodes = profile.nodes
if includeLAN {
    note("正在探测 Mac 局域网代理…")
    let report = await ProxyDetector().run()
    let selection = ShareTarget.select(from: report)
    if let host = report.preferredAddress?.address, selection.http != nil || selection.socks != nil {
        let target = ShareTarget(host: host, httpPort: selection.http?.port, socksPort: selection.socks?.port,
                                 serverPort: 0, token: "", sourceName: (selection.socks ?? selection.http)?.displayName ?? "")
        if let lan = ProxyNode.lan(target) { nodes.insert(lan, at: 0) }
    } else {
        note("没有探测到对局域网开放的代理，跳过 --lan")
    }
}
if let only {
    let missing = only.subtracting(nodes.map(\.name))
    if !missing.isEmpty { note("没有这些节点：\(missing.sorted().joined(separator: "、"))") }
    nodes = nodes.filter { only.contains($0.name) }
}

for key in sshKeys {
    let content: String
    do { content = try ProxyNode.readSSHKey(at: expand(key.path)) } catch { fail(String(describing: error)) }
    for i in nodes.indices where nodes[i].kind == .ssh && (key.name == nil || key.name == nodes[i].name) {
        nodes[i].sshPrivateKey = content
    }
}

if listOnly {
    let formats: [NodeFormat] = [.mihomo, .singBox, .shadowrocket, .uri]
    print("类型\t" + formats.map(\.rawValue).joined(separator: "\t") + "\t名称")
    for node in nodes {
        let marks = formats.map { NodeConverter.unsupportedReason(node, for: $0) == nil ? "✓" : "✗" }
        print("\(node.kind == .unsupported ? node.surgeType : node.kind.title)\t" + marks.joined(separator: "\t") + "\t\(node.name)")
    }
    exit(0)
}

guard let format else { fail("请用 --to 指定格式\n\n\(usage)") }
let result = NodeConverter.convert(nodes, to: format)
note(result.report.text)

if let outputPath {
    let url = expand(outputPath)
    do {
        try Data(result.text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        note("已写入 \(url.path)")
    } catch {
        fail("写入 \(url.path) 失败：\(error.localizedDescription)")
    }
} else {
    print(result.text, terminator: "")
}
