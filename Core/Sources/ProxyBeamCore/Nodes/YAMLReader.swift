import Foundation

/// 读 Clash / mihomo 配置用的 YAML 子集解析器，不依赖第三方库。
///
/// 支持：块格式的映射和列表（包括和上级键同一缩进的 `- `）、流格式 `{...}` / `[...]`（也就是 JSON），
/// 单双引号字符串、`|` / `>` 多行文本、注释、锚点 `&a` / 引用 `*a` / 合并 `<<: *a`。
/// 不支持的写法（标签 `!!str`、复杂键等）按普通文字处理，不会报错中断。
indirect enum YAML {
    case null
    case string(String)
    case array([YAML])
    case map([(String, YAML)])

    static func parse(_ text: String) -> YAML {
        var reader = YAMLReader(text)
        return reader.document()
    }

    subscript(key: String) -> YAML? {
        guard case .map(let pairs) = self else { return nil }
        return pairs.last { $0.0 == key }?.1
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var int: Int? {
        guard let string else { return nil }
        return Int(string.trimmingCharacters(in: .whitespaces))
    }

    var bool: Bool? {
        guard let string else { return nil }
        switch string.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }

    var array: [YAML]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var pairs: [(String, YAML)]? {
        if case .map(let pairs) = self { return pairs }
        return nil
    }

    /// 字符串列表；单个字符串也当作只有一项的列表
    var strings: [String]? {
        switch self {
        case .array(let items): items.compactMap(\.string)
        case .string(let value): [value]
        default: nil
        }
    }
}

private struct YAMLReader {
    struct Line {
        var indent: Int
        /// 去掉缩进和注释后的内容；空行和纯注释行为空
        var text: String
        /// 原始行（多行文本要用）
        var raw: String
    }

    var lines: [Line]
    var index = 0
    var anchors: [String: YAML] = [:]

    init(_ text: String) {
        lines = text.components(separatedBy: .newlines).map { raw in
            let indent = raw.prefix { $0 == " " }.count
            let body = String(raw.dropFirst(indent))
            let text = Self.stripComment(body).trimmingCharacters(in: .whitespaces)
            return Line(indent: indent, text: text == "---" || text == "..." ? "" : text, raw: raw)
        }
    }

    mutating func document() -> YAML {
        skipBlank()
        guard index < lines.count else { return .null }
        return block(indent: lines[index].indent)
    }

    // MARK: 块格式

    mutating func skipBlank() {
        while index < lines.count, lines[index].text.isEmpty { index += 1 }
    }

    /// 跳过空行，以及缩进比当前层更深、却没归属的行（多行的普通文字等不支持的写法），免得整段读断
    mutating func skipStray(deeperThan indent: Int) {
        while index < lines.count, lines[index].text.isEmpty || lines[index].indent > indent { index += 1 }
    }

    mutating func block(indent: Int) -> YAML {
        skipBlank()
        guard index < lines.count else { return .null }
        let line = lines[index]
        if Self.isSequenceItem(line.text) { return sequence(indent: line.indent) }
        if Self.mappingKey(line.text) != nil { return mapping(indent: line.indent) }
        index += 1
        return value(line.text, parentIndent: line.indent)
    }

    mutating func sequence(indent: Int) -> YAML {
        var items: [YAML] = []
        while true {
            skipStray(deeperThan: indent)
            guard index < lines.count, lines[index].indent == indent, Self.isSequenceItem(lines[index].text) else { break }
            let line = lines[index]
            let rest = String(line.text.dropFirst()).drop { $0 == " " }
            if rest.isEmpty {
                index += 1
                items.append(nested(parentIndent: indent))
            } else if Self.mappingKey(String(rest)) != nil || Self.isSequenceItem(String(rest)) {
                // `- key: value`：把这一行改写成更深一层缩进的映射（或列表）再接着读
                let offset = line.text.count - rest.count
                lines[index] = Line(indent: indent + offset, text: String(rest), raw: line.raw)
                items.append(block(indent: indent + offset))
            } else {
                index += 1
                items.append(value(String(rest), parentIndent: indent))
            }
        }
        return .array(items)
    }

    mutating func mapping(indent: Int) -> YAML {
        var pairs: [(String, YAML)] = []
        while true {
            skipStray(deeperThan: indent)
            guard index < lines.count, lines[index].indent == indent else { break }
            let text = lines[index].text
            guard !Self.isSequenceItem(text), let (key, rest) = Self.mappingKey(text) else { break }
            index += 1
            let item: YAML
            if rest.isEmpty {
                item = nested(parentIndent: indent, allowSameIndentSequence: true)
            } else {
                item = value(rest, parentIndent: indent)
            }
            if key == "<<" {
                // 合并键：已有的键优先
                let merged: [YAML] = item.array ?? [item]
                for source in merged {
                    for pair in source.pairs ?? [] where !pairs.contains(where: { $0.0 == pair.0 }) {
                        pairs.append(pair)
                    }
                }
            } else {
                pairs.append((key, item))
            }
        }
        return .map(pairs)
    }

    /// 冒号后面没写值：下一行缩进更深就是它的值；同缩进的 `- ` 也算（`proxies:` 下面常这么写）
    mutating func nested(parentIndent: Int, allowSameIndentSequence: Bool = false) -> YAML {
        skipBlank()
        guard index < lines.count else { return .null }
        let next = lines[index]
        if next.indent > parentIndent { return block(indent: next.indent) }
        if allowSameIndentSequence, next.indent == parentIndent, Self.isSequenceItem(next.text) {
            return sequence(indent: parentIndent)
        }
        return .null
    }

    /// 写在同一行的值：锚点、引用、多行文本、流格式或普通文字
    mutating func value(_ text: String, parentIndent: Int) -> YAML {
        var text = text
        var anchor: String?
        if text.hasPrefix("&") {
            let name = text.dropFirst().prefix { !$0.isWhitespace }
            anchor = String(name)
            text = String(text.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        if text.hasPrefix("!") {
            // 标签（`!!str` 等）忽略
            text = String(text.drop { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces)
        }
        let result: YAML
        if text.isEmpty {
            result = nested(parentIndent: parentIndent, allowSameIndentSequence: true)
        } else if text.hasPrefix("*") {
            result = anchors[String(text.dropFirst())] ?? .null
        } else if let style = text.first, style == "|" || style == ">" {
            result = .string(blockScalar(header: text, parentIndent: parentIndent))
        } else if text.hasPrefix("{") || text.hasPrefix("[") {
            result = flow(text)
        } else {
            result = inline(text)
        }
        if let anchor { anchors[anchor] = result }
        return result
    }

    /// `|`、`|-`、`>`：读接下来缩进更深的原始行
    mutating func blockScalar(header: String, parentIndent: Int) -> String {
        let folded = header.hasPrefix(">")
        let chomp: Character? = header.dropFirst().first { $0 == "-" || $0 == "+" }
        var body: [String] = []
        var contentIndent: Int?
        while index < lines.count {
            let line = lines[index]
            let isBlank = line.raw.trimmingCharacters(in: .whitespaces).isEmpty
            if !isBlank {
                if line.indent <= parentIndent { break }
                if contentIndent == nil { contentIndent = line.indent }
                if line.indent < contentIndent! { break }
            }
            body.append(isBlank ? "" : String(line.raw.dropFirst(contentIndent!)))
            index += 1
        }
        while body.last == "" { body.removeLast() }
        var text = folded ? Self.fold(body) : body.joined(separator: "\n")
        if chomp != "-" && !body.isEmpty { text += "\n" }
        return text
    }

    static func fold(_ lines: [String]) -> String {
        var result = ""
        for line in lines {
            if line.isEmpty { result += "\n" } else if result.isEmpty || result.hasSuffix("\n") { result += line } else { result += " " + line }
        }
        return result
    }

    /// 流格式可能跨行：括号没配平就把后面的行接上
    mutating func flow(_ first: String) -> YAML {
        var text = first
        while Self.bracketDepth(text) > 0, index < lines.count {
            text += " " + lines[index].text
            index += 1
        }
        var parser = FlowParser(Array(text), anchors: anchors)
        let result = parser.value()
        anchors = parser.anchors
        return result
    }

    func inline(_ text: String) -> YAML {
        if text.hasPrefix("\"") || text.hasPrefix("'") {
            var parser = FlowParser(Array(text), anchors: [:])
            return parser.value()
        }
        return Self.plain(text)
    }

    static func plain(_ text: String) -> YAML {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "~" || trimmed.lowercased() == "null" { return .null }
        return .string(trimmed)
    }

    // MARK: 行的判断

    static func isSequenceItem(_ text: String) -> Bool {
        text == "-" || text.hasPrefix("- ")
    }

    /// `key: value` 或 `key:`。键可以带引号；流格式开头的不算
    static func mappingKey(_ text: String) -> (String, String)? {
        guard let first = text.first, first != "{", first != "[" else { return nil }
        if first == "\"" || first == "'" {
            var parser = FlowParser(Array(text), anchors: [:])
            guard case .string(let key) = parser.quoted() else { return nil }
            let rest = String(parser.chars[parser.position...]).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix(":") else { return nil }
            let after = rest.dropFirst()
            guard after.isEmpty || after.first == " " else { return nil }
            return (key, after.trimmingCharacters(in: .whitespaces))
        }
        let chars = Array(text)
        for i in chars.indices where chars[i] == ":" {
            if i + 1 == chars.count || chars[i + 1] == " " {
                let key = String(chars[..<i]).trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { return nil }
                return (key, String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// 去掉 ` # 注释`：引号里的不算，`#` 前面必须是空白或在行首
    static func stripComment(_ text: String) -> String {
        var inSingle = false, inDouble = false
        var previous: Character = " "
        var escaped = false
        for (offset, character) in text.enumerated() {
            if inDouble {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inDouble = false }
            } else if inSingle {
                if character == "'" { inSingle = false }
            } else if character == "\"" && (previous.isWhitespace || "[{,:-".contains(previous)) {
                inDouble = true
            } else if character == "'" && (previous.isWhitespace || "[{,:-".contains(previous)) {
                inSingle = true
            } else if character == "#" && previous.isWhitespace {
                return String(text.prefix(offset))
            }
            previous = character
        }
        return text
    }

    static func bracketDepth(_ text: String) -> Int {
        var depth = 0
        var inSingle = false, inDouble = false, escaped = false
        for character in text {
            if inDouble {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inDouble = false }
                continue
            }
            if inSingle { if character == "'" { inSingle = false }; continue }
            switch character {
            case "\"": inDouble = true
            case "'": inSingle = true
            case "{", "[": depth += 1
            case "}", "]": depth -= 1
            default: break
            }
        }
        return depth
    }
}

// MARK: - 流格式

private struct FlowParser {
    let chars: [Character]
    var position = 0
    var anchors: [String: YAML]

    init(_ chars: [Character], anchors: [String: YAML]) {
        self.chars = chars
        self.anchors = anchors
    }

    var current: Character? { position < chars.count ? chars[position] : nil }

    mutating func skipSpaces() {
        while let c = current, c.isWhitespace { position += 1 }
    }

    mutating func value() -> YAML {
        skipSpaces()
        var anchor: String?
        if current == "&" {
            position += 1
            var name = ""
            while let c = current, !c.isWhitespace, !",]}".contains(c) { name.append(c); position += 1 }
            anchor = name
            skipSpaces()
        }
        let result: YAML
        switch current {
        case "{": result = map()
        case "[": result = sequence()
        case "\"", "'": result = quoted()
        case "*":
            position += 1
            var name = ""
            while let c = current, !c.isWhitespace, !",]}".contains(c) { name.append(c); position += 1 }
            result = anchors[name] ?? .null
        default: result = plain(stopAtColon: false)
        }
        if let anchor { anchors[anchor] = result }
        return result
    }

    mutating func map() -> YAML {
        position += 1 // {
        var pairs: [(String, YAML)] = []
        while true {
            skipSpaces()
            guard let c = current else { break }
            if c == "}" { position += 1; break }
            if c == "," { position += 1; continue }
            let key: String
            if c == "\"" || c == "'" {
                key = quoted().string ?? ""
            } else {
                key = plain(stopAtColon: true).string ?? ""
            }
            skipSpaces()
            var item: YAML = .null
            if current == ":" {
                position += 1
                skipSpaces()
                if let next = current, next != ",", next != "}" { item = value() }
            }
            if key == "<<" {
                for source in item.array ?? [item] {
                    for pair in source.pairs ?? [] where !pairs.contains(where: { $0.0 == pair.0 }) { pairs.append(pair) }
                }
            } else {
                pairs.append((key, item))
            }
        }
        return .map(pairs)
    }

    mutating func sequence() -> YAML {
        position += 1 // [
        var items: [YAML] = []
        while true {
            skipSpaces()
            guard let c = current else { break }
            if c == "]" { position += 1; break }
            if c == "," { position += 1; continue }
            items.append(value())
        }
        return .array(items)
    }

    mutating func quoted() -> YAML {
        guard let quote = current else { return .null }
        position += 1
        var result = ""
        while let c = current {
            position += 1
            if quote == "'" {
                if c == "'" {
                    if current == "'" { result.append("'"); position += 1; continue }
                    break
                }
                result.append(c)
                continue
            }
            if c == "\"" { break }
            if c == "\\", let next = current {
                position += 1
                switch next {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "r": result.append("\r")
                case "0": result.append("\0")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "/": result.append("/")
                case "u", "U", "x":
                    let length = next == "x" ? 2 : (next == "u" ? 4 : 8)
                    let hex = String(chars[position..<min(position + length, chars.count)])
                    if let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) {
                        result.unicodeScalars.append(scalar)
                        position += length
                    } else {
                        result.append(next)
                    }
                default: result.append(next)
                }
                continue
            }
            result.append(c)
        }
        return .string(result)
    }

    /// 流格式里的普通文字：遇到 `,` `]` `}` 结束；键还会在 `: ` 处结束
    mutating func plain(stopAtColon: Bool) -> YAML {
        var text = ""
        while let c = current {
            if c == "," || c == "]" || c == "}" { break }
            if stopAtColon, c == ":" {
                let next = position + 1 < chars.count ? chars[position + 1] : " "
                if next.isWhitespace || next == "," || next == "}" { break }
            }
            text.append(c)
            position += 1
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if !stopAtColon, trimmed.isEmpty || trimmed == "~" || trimmed.lowercased() == "null" { return .null }
        return .string(trimmed)
    }
}
