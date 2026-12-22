import Foundation

/// 导出配置用的有序值：键按写入顺序输出，生成的 YAML / JSON 读起来和手写的一样。
indirect enum ConfigValue {
    case string(String)
    case int(Int)
    case bool(Bool)
    case array([ConfigValue])
    case object([(String, ConfigValue)])

    var isScalar: Bool {
        switch self {
        case .string, .int, .bool: true
        case .array, .object: false
        }
    }
}

/// 有序对象的构造器：值为 nil 的键直接不写。
struct ConfigObject {
    private(set) var pairs: [(String, ConfigValue)] = []

    mutating func set(_ key: String, _ value: String?) { if let value { pairs.append((key, .string(value))) } }
    mutating func set(_ key: String, _ value: Int?) { if let value { pairs.append((key, .int(value))) } }
    mutating func set(_ key: String, _ value: Bool?) { if let value { pairs.append((key, .bool(value))) } }
    mutating func set(_ key: String, _ value: ConfigObject?) { if let value { pairs.append((key, value.value)) } }
    mutating func set(_ key: String, strings: [String]?) {
        if let strings, !strings.isEmpty { pairs.append((key, .array(strings.map { .string($0) }))) }
    }
    mutating func set(_ key: String, ints: [Int]?) {
        if let ints, !ints.isEmpty { pairs.append((key, .array(ints.map { .int($0) }))) }
    }
    mutating func set(_ key: String, value: ConfigValue) { pairs.append((key, value)) }

    var value: ConfigValue { .object(pairs) }
}

// MARK: - JSON

enum JSONWriter {
    static func write(_ value: ConfigValue, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        let inner = String(repeating: "  ", count: indent + 1)
        switch value {
        case .string(let string): return quote(string)
        case .int(let int): return String(int)
        case .bool(let bool): return bool ? "true" : "false"
        case .array(let items):
            if items.isEmpty { return "[]" }
            if items.allSatisfy(\.isScalar) {
                return "[" + items.map { write($0) }.joined(separator: ", ") + "]"
            }
            return "[\n" + items.map { inner + write($0, indent: indent + 1) }.joined(separator: ",\n") + "\n\(pad)]"
        case .object(let pairs):
            if pairs.isEmpty { return "{}" }
            return "{\n" + pairs.map { "\(inner)\(quote($0.0)): \(write($0.1, indent: indent + 1))" }.joined(separator: ",\n") + "\n\(pad)}"
        }
    }

    /// JSON 字符串转义；非 ASCII 字符（中文、emoji）原样保留
    static func quote(_ string: String) -> String {
        var result = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029:
                result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}

// MARK: - YAML

enum YAMLWriter {
    /// 顶层对象写成块格式
    static func write(_ value: ConfigValue) -> String {
        lines(value, indent: 0).joined(separator: "\n") + "\n"
    }

    static func lines(_ value: ConfigValue, indent: Int) -> [String] {
        let pad = String(repeating: "  ", count: indent)
        switch value {
        case .object(let pairs):
            var result: [String] = []
            for (key, item) in pairs {
                switch item {
                case .object(let inner) where !inner.isEmpty:
                    result.append("\(pad)\(scalar(key)):")
                    result += lines(item, indent: indent + 1)
                case .array(let inner) where !inner.isEmpty:
                    result.append("\(pad)\(scalar(key)):")
                    result += lines(item, indent: indent + 1)
                default:
                    result.append("\(pad)\(scalar(key)): \(inline(item))")
                }
            }
            return result
        case .array(let items):
            var result: [String] = []
            for item in items {
                if case .object(let pairs) = item, !pairs.isEmpty {
                    // 第一个键跟在 "- " 后面，其余键缩进对齐
                    var block = lines(item, indent: indent + 1)
                    block[0] = pad + "- " + block[0].dropFirst(pad.count + 2)
                    result += block
                } else {
                    result.append("\(pad)- \(inline(item))")
                }
            }
            return result
        default:
            return [pad + inline(value)]
        }
    }

    static func inline(_ value: ConfigValue) -> String {
        switch value {
        case .string(let string): scalar(string)
        case .int(let int): String(int)
        case .bool(let bool): bool ? "true" : "false"
        case .array(let items): "[" + items.map(inline).joined(separator: ", ") + "]"
        case .object(let pairs): "{" + pairs.map { "\(scalar($0.0)): \(inline($0.1))" }.joined(separator: ", ") + "}"
        }
    }

    private static let plainCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-,")
    private static let reserved: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~", "y", "n"]

    /// 以字母开头的简单字符串不加引号（`type: socks5`），其余一律用双引号（与 JSON 字符串写法相同，YAML 也认）。
    /// 数字开头的一律加引号，避免被当成数字、八进制或日期。
    static func scalar(_ string: String) -> String {
        let plain = !string.isEmpty
            && string.allSatisfy { plainCharacters.contains($0) }
            && string.first?.isLetter == true
            && !reserved.contains(string.lowercased())
        return plain ? string : JSONWriter.quote(string)
    }
}
