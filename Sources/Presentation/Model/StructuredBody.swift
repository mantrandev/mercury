import Domain
import Foundation

public enum BodyViewer: String, CaseIterable, Identifiable, Sendable {
    case text
    case json
    case graphQL
    case messagePack
    case protobuf
    case grpc
    case hex
    case image

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .text: "Text"
        case .json: "JSON"
        case .graphQL: "GraphQL"
        case .messagePack: "MessagePack"
        case .protobuf: "Protobuf (thô)"
        case .grpc: "gRPC"
        case .hex: "Hex"
        case .image: "Ảnh"
        }
    }

    static func preferred(contentType: String?, data: Data, kind: BodyKind) -> BodyViewer {
        let type = contentType?.lowercased() ?? ""
        if type.hasPrefix("application/grpc") { return .grpc }
        if type.contains("protobuf") { return .protobuf }
        if type.contains("msgpack") || type.contains("messagepack") { return .messagePack }
        if type.contains("graphql") || GraphQLDocument.parse(data, contentType: contentType) != nil { return .graphQL }
        switch kind {
        case .json: return .json
        case .image: return .image
        case .binary: return .hex
        case .text, .empty: return .text
        }
    }
}

public struct GraphQLOperation: Equatable, Sendable {
    public var operationName: String?
    public var query: String
    public var variables: String?
}

public enum GraphQLDocument {
    static let keywords: Set<String> = ["query", "mutation", "subscription", "fragment", "on"]

    public static func parse(_ data: Data, contentType: String?) -> [GraphQLOperation]? {
        let type = contentType?.lowercased() ?? ""
        if type.hasPrefix("application/graphql") && !type.contains("json") {
            let text = String(decoding: data, as: UTF8.self)
            return looksLikeQuery(text) ? [GraphQLOperation(operationName: nil, query: format(text), variables: nil)] : nil
        }
        guard data.range(of: Data("\"query\"".utf8)) != nil, BodyInspector.looksLikeJSON(data), let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items: [Any] = (object as? [Any]) ?? [object]
        let operations = items.compactMap { item -> GraphQLOperation? in
            guard let dictionary = item as? [String: Any], let query = dictionary["query"] as? String, looksLikeQuery(query) else { return nil }
            var variables: String?
            if let value = dictionary["variables"], !(value is NSNull),
               let pretty = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) {
                variables = String(decoding: pretty, as: UTF8.self)
            }
            return GraphQLOperation(operationName: dictionary["operationName"] as? String, query: format(query), variables: variables)
        }
        return operations.isEmpty || operations.count != items.count ? nil : operations
    }

    static func looksLikeQuery(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return false }
        if first == "{" { return true }
        let word = trimmed.prefix { $0.isLetter }
        return ["query", "mutation", "subscription", "fragment"].contains(String(word))
    }

    enum Token: Equatable {
        case name(String)
        case punct(String)
        case literal(String)
        case comment(String)
    }

    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let c = chars[index]
            if c.isWhitespace {
                index += 1
            } else if c == "#" {
                var end = index
                while end < chars.count && !chars[end].isNewline { end += 1 }
                tokens.append(.comment(String(chars[index..<end])))
                index = end
            } else if c == "\"" {
                let block = index + 2 < chars.count && chars[index + 1] == "\"" && chars[index + 2] == "\""
                var end = index + (block ? 3 : 1)
                while end < chars.count {
                    if chars[end] == "\\" && !block {
                        end += 2
                        continue
                    }
                    if block {
                        if end + 2 < chars.count && chars[end] == "\"" && chars[end + 1] == "\"" && chars[end + 2] == "\"" {
                            end += 3
                            break
                        }
                    } else if chars[end] == "\"" {
                        end += 1
                        break
                    }
                    end += 1
                }
                end = min(end, chars.count)
                tokens.append(.literal(String(chars[index..<end])))
                index = end
            } else if c == "." && index + 2 < chars.count && chars[index + 1] == "." && chars[index + 2] == "." {
                tokens.append(.punct("..."))
                index += 3
            } else if "{}()[]:!=@$|&,".contains(c) {
                tokens.append(.punct(String(c)))
                index += 1
            } else {
                var end = index
                while end < chars.count && !chars[end].isWhitespace && !"{}()[]:!=@$|&,#\"".contains(chars[end]) && !(chars[end] == "." && end + 2 < chars.count && chars[end + 1] == "." && chars[end + 2] == ".") {
                    end += 1
                }
                if end == index { end += 1 }
                let word = String(chars[index..<end])
                tokens.append(word.first.map { $0.isLetter || $0 == "_" } == true ? .name(word) : .literal(word))
                index = end
            }
        }
        return tokens
    }

    public static func format(_ text: String) -> String {
        let tokens = tokenize(text)
        var lines: [String] = []
        var current = ""
        var depth = 0
        var nesting = 0
        var previous: Token?
        var beforePrevious: Token?

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append(String(repeating: "  ", count: depth) + trimmed) }
            current = ""
        }

        func endsValue(_ token: Token?) -> Bool {
            switch token {
            case .name(let word): !keywords.contains(word) || beforePrevious == .punct(":")
            case .literal: true
            case .punct(let p): p == ")" || p == "]" || p == "!"
            default: false
            }
        }

        func spaced(_ text: String) {
            guard let previous else {
                current += text
                return
            }
            let noSpaceAfter: Set<String> = ["(", "[", "$", "@", "{"]
            let noSpaceBefore: Set<String> = [")", "]", ":", "!", ","]
            var glue = " "
            if case .punct(let p) = previous, noSpaceAfter.contains(p) { glue = "" }
            if case .punct(let p) = previous, p == "...", text != "on" { glue = "" }
            if noSpaceBefore.contains(text) { glue = "" }
            if text == "(", case .name = previous { glue = "" }
            if current.isEmpty { glue = "" }
            if nesting > 0, case .punct("{") = previous { glue = " " }
            current += glue + text
        }

        for token in tokens {
            switch token {
            case .comment(let comment):
                flush()
                lines.append(String(repeating: "  ", count: depth) + comment)
            case .punct("{") where nesting == 0:
                current = current.trimmingCharacters(in: .whitespaces)
                current += current.isEmpty ? "{" : " {"
                flush()
                depth += 1
            case .punct("}") where nesting == 0:
                flush()
                depth = max(0, depth - 1)
                current = "}"
                flush()
            case .punct(","):
                if nesting > 0 { current += "," }
            case .punct(let p) where p == "(" || p == "[":
                nesting += 1
                spaced(p)
            case .punct(let p) where p == ")" || p == "]":
                nesting = max(0, nesting - 1)
                spaced(p)
            case .name(let word), .literal(let word):
                if nesting == 0 && depth > 0 && endsValue(previous) && word != "on" && previous != .punct("...") {
                    flush()
                }
                if nesting > 0, endsValue(previous), !current.hasSuffix(","), !current.hasSuffix("(") {
                    current += ","
                }
                spaced(word)
            case .punct(let p):
                spaced(p)
            }
            beforePrevious = previous
            if case .comment = token { continue }
            previous = token
        }
        flush()
        return lines.joined(separator: "\n")
    }
}

public enum StructuredDecodeError: Error, Equatable, LocalizedError {
    case malformed(String)
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .malformed(let detail): detail
        case .tooLarge: "Body quá lớn để giải mã cây"
        }
    }
}

struct ByteReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remaining: Int { bytes.count - offset }
    var isAtEnd: Bool { offset >= bytes.count }

    mutating func byte() throws -> UInt8 {
        guard offset < bytes.count else { throw StructuredDecodeError.malformed("Hết dữ liệu ở byte \(offset)") }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= remaining else { throw StructuredDecodeError.malformed("Độ dài \(count) vượt quá dữ liệu ở byte \(offset)") }
        defer { offset += count }
        return bytes[offset..<offset + count]
    }

    mutating func bigEndian(_ count: Int) throws -> UInt64 {
        try take(count).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let next = try byte()
            result |= UInt64(next & 0x7F) << shift
            if next & 0x80 == 0 { return result }
            shift += 7
            guard shift < 64 else { throw StructuredDecodeError.malformed("Varint quá dài ở byte \(offset)") }
        }
    }
}

enum TreeText {
    static func string(_ bytes: ArraySlice<UInt8>) -> String {
        "\"" + String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    static func hex(_ bytes: ArraySlice<UInt8>, limit: Int = 32) -> String {
        let shown = bytes.prefix(limit).map { String(format: "%02x", $0) }.joined(separator: " ")
        return "<" + shown + (bytes.count > limit ? " … " + String(bytes.count) + " B" : "") + ">"
    }

    static func isPrintableUTF8(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
        return text.unicodeScalars.allSatisfy { $0.value >= 0x20 || $0 == "\n" || $0 == "\r" || $0 == "\t" }
    }
}

public enum MessagePackDecoder {
    public static let maxBytes = 4 * 1024 * 1024
    static let maxDepth = 64

    public static func decode(_ data: Data) throws -> JSONNode {
        guard data.count <= maxBytes else { throw StructuredDecodeError.tooLarge }
        var reader = ByteReader([UInt8](data))
        var values: [JSONNode] = []
        while !reader.isAtEnd {
            values.append(try value(&reader, key: values.isEmpty ? "root" : "[\(values.count)]", path: "$\(values.count)", depth: 0))
        }
        guard let first = values.first else { throw StructuredDecodeError.malformed("Body rỗng") }
        if values.count == 1 { return first }
        return JSONNode(id: "$", key: "stream", summary: "\(values.count) giá trị", children: values.enumerated().map { index, node in
            JSONNode(id: node.id, key: "[\(index)]", summary: node.summary, children: node.children, isString: node.isString)
        }, isString: false)
    }

    static func value(_ reader: inout ByteReader, key: String, path: String, depth: Int) throws -> JSONNode {
        guard depth < maxDepth else { throw StructuredDecodeError.malformed("Lồng quá sâu") }
        let marker = try reader.byte()
        func leaf(_ text: String, string: Bool = false) -> JSONNode {
            JSONNode(id: path, key: key, summary: text, children: nil, isString: string)
        }
        func array(_ count: Int) throws -> JSONNode {
            guard count <= reader.remaining else { throw StructuredDecodeError.malformed("Mảng \(count) phần tử vượt quá dữ liệu") }
            var children: [JSONNode] = []
            for index in 0..<count {
                children.append(try value(&reader, key: "[\(index)]", path: "\(path)[\(index)]", depth: depth + 1))
            }
            return JSONNode(id: path, key: key, summary: "[ \(count) ]", children: children, isString: false)
        }
        func map(_ count: Int) throws -> JSONNode {
            guard count * 2 <= reader.remaining else { throw StructuredDecodeError.malformed("Map \(count) cặp vượt quá dữ liệu") }
            var children: [JSONNode] = []
            for index in 0..<count {
                let keyNode = try value(&reader, key: "key", path: "\(path).#\(index)k", depth: depth + 1)
                let name = keyNode.isString ? String(keyNode.summary.dropFirst().dropLast()) : keyNode.summary
                children.append(try value(&reader, key: name, path: "\(path).#\(index)", depth: depth + 1))
            }
            return JSONNode(id: path, key: key, summary: "{ \(count) }", children: children, isString: false)
        }
        func ext(_ length: Int) throws -> JSONNode {
            let type = Int8(bitPattern: try reader.byte())
            let payload = try reader.take(length)
            if type == -1 {
                var seconds: Int64 = 0
                var nanos: UInt32 = 0
                let bytes = Array(payload)
                switch bytes.count {
                case 4: seconds = Int64(bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                case 8:
                    let raw = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                    nanos = UInt32(raw >> 34)
                    seconds = Int64(raw & 0x3_FFFF_FFFF)
                case 12:
                    nanos = bytes[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                    seconds = Int64(bitPattern: bytes[4..<12].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
                default: break
                }
                let date = Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9)
                return leaf("timestamp " + ISO8601DateFormatter().string(from: date))
            }
            return leaf("ext(\(type)) " + TreeText.hex(payload))
        }
        switch marker {
        case 0x00...0x7F: return leaf(String(marker))
        case 0x80...0x8F: return try map(Int(marker & 0x0F))
        case 0x90...0x9F: return try array(Int(marker & 0x0F))
        case 0xA0...0xBF: return leaf(TreeText.string(try reader.take(Int(marker & 0x1F))), string: true)
        case 0xC0: return leaf("null")
        case 0xC2: return leaf("false")
        case 0xC3: return leaf("true")
        case 0xC4, 0xC5, 0xC6:
            let length = Int(try reader.bigEndian(1 << Int(marker - 0xC4)))
            return leaf("bin " + TreeText.hex(try reader.take(length)))
        case 0xC7, 0xC8, 0xC9:
            return try ext(Int(try reader.bigEndian(1 << Int(marker - 0xC7))))
        case 0xCA: return leaf(String(Float(bitPattern: UInt32(try reader.bigEndian(4)))))
        case 0xCB: return leaf(String(Double(bitPattern: try reader.bigEndian(8))))
        case 0xCC, 0xCD, 0xCE, 0xCF: return leaf(String(try reader.bigEndian(1 << Int(marker - 0xCC))))
        case 0xD0: return leaf(String(Int8(truncatingIfNeeded: try reader.bigEndian(1))))
        case 0xD1: return leaf(String(Int16(truncatingIfNeeded: try reader.bigEndian(2))))
        case 0xD2: return leaf(String(Int32(truncatingIfNeeded: try reader.bigEndian(4))))
        case 0xD3: return leaf(String(Int64(bitPattern: try reader.bigEndian(8))))
        case 0xD4...0xD8: return try ext(1 << Int(marker - 0xD4))
        case 0xD9, 0xDA, 0xDB:
            let length = Int(try reader.bigEndian(1 << Int(marker - 0xD9)))
            return leaf(TreeText.string(try reader.take(length)), string: true)
        case 0xDC, 0xDD: return try array(Int(try reader.bigEndian(marker == 0xDC ? 2 : 4)))
        case 0xDE, 0xDF: return try map(Int(try reader.bigEndian(marker == 0xDE ? 2 : 4)))
        case 0xE0...0xFF: return leaf(String(Int8(bitPattern: marker)))
        default: throw StructuredDecodeError.malformed(String(format: "Byte 0x%02x không hợp lệ ở vị trí %d", marker, reader.offset - 1))
        }
    }
}

public enum ProtobufRawDecoder {
    public static let maxBytes = 4 * 1024 * 1024
    static let maxDepth = 32

    public static func decode(_ data: Data) throws -> JSONNode {
        guard data.count <= maxBytes else { throw StructuredDecodeError.tooLarge }
        let bytes = [UInt8](data)
        let fields = try message(bytes[...], path: "$", depth: 0)
        return JSONNode(id: "$", key: "message", summary: "{ \(fields.count) }", children: fields, isString: false)
    }

    static func message(_ bytes: ArraySlice<UInt8>, path: String, depth: Int) throws -> [JSONNode] {
        guard depth < maxDepth else { throw StructuredDecodeError.malformed("Lồng quá sâu") }
        var reader = ByteReader(Array(bytes))
        var fields: [JSONNode] = []
        var groups: [(number: UInt64, start: Int, fields: [JSONNode])] = []
        while !reader.isAtEnd {
            let start = reader.offset
            let tag = try reader.varint()
            let number = tag >> 3
            let wire = tag & 0x7
            guard number > 0, number <= 536_870_911 else { throw StructuredDecodeError.malformed("Field number \(number) không hợp lệ ở byte \(start)") }
            let id = "\(path)/\(fields.count + groups.count)@\(start)"
            let key = String(number)
            var node: JSONNode?
            switch wire {
            case 0:
                let value = try reader.varint()
                let signed = Int64(bitPattern: value)
                node = JSONNode(id: id, key: key, summary: String(value) + (signed < 0 ? " (\(signed))" : ""), children: nil, isString: false)
            case 1:
                let raw = try reader.take(8).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                node = JSONNode(id: id, key: key, summary: String(format: "0x%016llx", raw) + " · double " + String(Double(bitPattern: raw)), children: nil, isString: false)
            case 2:
                let length = Int(try reader.varint())
                let payload = try reader.take(length)
                if !payload.isEmpty, let nested = try? message(payload, path: id, depth: depth + 1), !nested.isEmpty, !TreeText.isPrintableUTF8(payload) || looksStructured(nested) {
                    node = JSONNode(id: id, key: key, summary: "{ \(nested.count) }", children: nested, isString: false)
                } else if TreeText.isPrintableUTF8(payload) {
                    node = JSONNode(id: id, key: key, summary: TreeText.string(payload), children: nil, isString: true)
                } else {
                    node = JSONNode(id: id, key: key, summary: TreeText.hex(payload), children: nil, isString: false)
                }
            case 3:
                groups.append((number, start, []))
            case 4:
                guard let open = groups.popLast(), open.number == number else { throw StructuredDecodeError.malformed("Group \(number) đóng không khớp ở byte \(start)") }
                node = JSONNode(id: id, key: String(open.number), summary: "group { \(open.fields.count) }", children: open.fields, isString: false)
            case 5:
                let raw = try reader.take(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                node = JSONNode(id: id, key: key, summary: String(format: "0x%08x", raw) + " · float " + String(Float(bitPattern: raw)), children: nil, isString: false)
            default:
                throw StructuredDecodeError.malformed("Wire type \(wire) không hợp lệ ở byte \(start)")
            }
            guard let node else { continue }
            if groups.isEmpty {
                fields.append(node)
            } else {
                groups[groups.count - 1].fields.append(node)
            }
        }
        guard groups.isEmpty else { throw StructuredDecodeError.malformed("Group chưa đóng") }
        return fields
    }

    static func looksStructured(_ fields: [JSONNode]) -> Bool {
        fields.count > 1 && fields.allSatisfy { Int($0.key).map { $0 < 1000 } ?? false }
    }
}

public enum GRPCDecoder {
    public static func decode(_ data: Data, headers: [HTTPHeader]) throws -> JSONNode {
        var reader = ByteReader([UInt8](data))
        var frames: [JSONNode] = []
        let encoding = HeaderLookup.value("grpc-encoding", in: headers)?.lowercased()
        while !reader.isAtEnd {
            let start = reader.offset
            let flag = try reader.byte()
            let length = Int(try reader.bigEndian(4))
            let payload = try reader.take(length)
            let id = "$f\(frames.count)"
            let index = frames.count + 1
            if flag & 0x80 != 0 {
                let text = String(decoding: payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let lines = text.split(whereSeparator: \.isNewline).enumerated().map { offset, line in
                    JSONNode(id: "\(id).\(offset)", key: String(line.prefix { $0 != ":" }), summary: String(line.drop { $0 != ":" }.dropFirst()).trimmingCharacters(in: .whitespaces), children: nil, isString: true)
                }
                frames.append(JSONNode(id: id, key: "trailers", summary: "\(lines.count) dòng", children: lines, isString: false))
                continue
            }
            var message = Data(payload)
            if flag & 0x01 != 0 {
                guard let encoding, let decoded = try? BodyDecoder.decode(message, encoding: encoding) else {
                    frames.append(JSONNode(id: id, key: "frame \(index)", summary: "nén \(encoding ?? "?") · \(length) B · không giải nén được", children: nil, isString: false))
                    continue
                }
                message = decoded
            }
            let fields = (try? ProtobufRawDecoder.message(ArraySlice([UInt8](message)), path: id, depth: 0)) ?? nil
            let summary = "\(length) B" + (flag & 0x01 != 0 ? " · " + (encoding ?? "") : "") + " @\(start)"
            if let fields {
                frames.append(JSONNode(id: id, key: "frame \(index)", summary: summary + " · { \(fields.count) }", children: fields, isString: false))
            } else {
                frames.append(JSONNode(id: id, key: "frame \(index)", summary: summary + " " + TreeText.hex(ArraySlice([UInt8](message))), children: nil, isString: false))
            }
        }
        guard !frames.isEmpty else { throw StructuredDecodeError.malformed("Không có frame gRPC") }
        return JSONNode(id: "$", key: "gRPC", summary: "\(frames.count) frame", children: frames, isString: false)
    }
}
