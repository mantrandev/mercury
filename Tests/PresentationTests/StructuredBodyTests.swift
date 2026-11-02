import Domain
import Foundation
import Testing
@testable import Presentation

struct StructuredBodyTests {
    private func child(_ node: JSONNode?, _ key: String) -> JSONNode? {
        node?.children?.first { $0.key == key }
    }

    @Test func graphQLRequestIsDetectedAndFormatted() throws {
        let body = Data(#"{"operationName":"GetUser","query":"query GetUser($id: ID!, $n: Int = 5) { user(id: $id) { id name friends(first: $n) { edges { node { ...F @include(if: true) } } } } } fragment F on User { id }","variables":{"id":"u_81","n":3}}"#.utf8)
        let operations = try #require(GraphQLDocument.parse(body, contentType: "application/json"))
        #expect(operations.count == 1)
        #expect(operations[0].operationName == "GetUser")
        #expect(operations[0].query == """
        query GetUser($id: ID!, $n: Int = 5) {
          user(id: $id) {
            id
            name
            friends(first: $n) {
              edges {
                node {
                  ...F @include(if: true)
                }
              }
            }
          }
        }
        fragment F on User {
          id
        }
        """)
        #expect(operations[0].variables == "{\n  \"id\" : \"u_81\",\n  \"n\" : 3\n}")
        #expect(BodyViewer.preferred(contentType: "application/json", data: body, kind: .json) == .graphQL)
    }

    @Test func graphQLBatchRawAndNonGraphQL() throws {
        let batch = Data(#"[{"query":"{ a }"},{"query":"mutation M { b(x: 1 y: \"s,t\") }"}]"#.utf8)
        let operations = try #require(GraphQLDocument.parse(batch, contentType: "application/json"))
        #expect(operations.map(\.query) == ["{\n  a\n}", "mutation M {\n  b(x: 1, y: \"s,t\")\n}"])
        #expect(GraphQLDocument.parse(Data("query Q { me { id } }".utf8), contentType: "application/graphql")?.first?.query == "query Q {\n  me {\n    id\n  }\n}")
        #expect(GraphQLDocument.parse(Data(#"{"query":"select * from t"}"#.utf8), contentType: "application/json") == nil)
        #expect(GraphQLDocument.parse(Data(#"{"name":"x"}"#.utf8), contentType: "application/json") == nil)
        #expect(BodyViewer.preferred(contentType: "application/json", data: Data(#"{"name":"x"}"#.utf8), kind: .json) == .json)
    }

    @Test func messagePackDecodesMapsArraysAndScalars() throws {
        var bytes: [UInt8] = [0x86]
        bytes += [0xA2] + Array("id".utf8) + [0xCD, 0x09, 0x24]
        bytes += [0xA4] + Array("name".utf8) + [0xA3] + Array("Lan".utf8)
        bytes += [0xA4] + Array("tags".utf8) + [0x92, 0xA1, 0x61, 0xC3]
        bytes += [0xA3] + Array("neg".utf8) + [0xD0, 0x85]
        bytes += [0xA2] + Array("pi".utf8) + [0xCB] + withUnsafeBytes(of: Double(3.5).bitPattern.bigEndian, Array.init)
        bytes += [0xA3] + Array("bin".utf8) + [0xC4, 0x02, 0xDE, 0xAD]
        let root = try MessagePackDecoder.decode(Data(bytes))
        #expect(root.summary == "{ 6 }")
        #expect(child(root, "id")?.summary == "2340")
        #expect(child(root, "name")?.summary == "\"Lan\"")
        #expect(child(root, "tags")?.children?.map(\.summary) == ["\"a\"", "true"])
        #expect(child(root, "neg")?.summary == "-123")
        #expect(child(root, "pi")?.summary == "3.5")
        #expect(child(root, "bin")?.summary == "bin <de ad>")
        #expect(Set(root.children!.map(\.id)).count == 6)
        #expect(throws: StructuredDecodeError.self) { try MessagePackDecoder.decode(Data([0x92, 0x01])) }
        #expect(throws: StructuredDecodeError.self) { try MessagePackDecoder.decode(Data([0xC1])) }
        #expect(try MessagePackDecoder.decode(Data([0x01, 0xC0])).children?.map(\.summary) == ["1", "null"])
    }

    @Test func protobufRawDecodesLikeDecodeRaw() throws {
        let inner: [UInt8] = [0x08, 0x2A, 0x12, 0x03] + Array("abc".utf8)
        var bytes: [UInt8] = [0x08, 0x96, 0x01]
        bytes += [0x12, 0x05] + Array("hello".utf8)
        bytes += [0x1A, UInt8(inner.count)] + inner
        bytes += [0x25, 0x00, 0x00, 0x80, 0x3F]
        bytes += [0x29] + withUnsafeBytes(of: Double(2.5).bitPattern.littleEndian, Array.init)
        bytes += [0x30, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]
        bytes += [0x3A, 0x03, 0xFF, 0x00, 0x01]
        bytes += [0x43, 0x08, 0x07, 0x44]
        let root = try ProtobufRawDecoder.decode(Data(bytes))
        let keys = root.children?.map(\.key)
        #expect(keys == ["1", "2", "3", "4", "5", "6", "7", "8"])
        #expect(child(root, "1")?.summary == "150")
        #expect(child(root, "2")?.summary == "\"hello\"")
        #expect(child(root, "3")?.children?.map(\.summary) == ["42", "\"abc\""])
        #expect(child(root, "4")?.summary.hasSuffix("float 1.0") == true)
        #expect(child(root, "5")?.summary.hasSuffix("double 2.5") == true)
        #expect(child(root, "6")?.summary == "18446744073709551615 (-1)")
        #expect(child(root, "7")?.summary == "<ff 00 01>")
        #expect(child(root, "8")?.summary == "group { 1 }")
        #expect(throws: StructuredDecodeError.self) { try ProtobufRawDecoder.decode(Data([0x0F])) }
        #expect(throws: StructuredDecodeError.self) { try ProtobufRawDecoder.decode(Data([0x12, 0x09, 0x01])) }
    }

    @Test func grpcFramesAreSplitAndDecoded() throws {
        let first: [UInt8] = [0x0A, 0x03] + Array("Lan".utf8) + [0x10, 0x07]
        let second: [UInt8] = [0x08, 0x01]
        var bytes: [UInt8] = [0x00] + withUnsafeBytes(of: UInt32(first.count).bigEndian, Array.init) + first
        bytes += [0x00] + withUnsafeBytes(of: UInt32(second.count).bigEndian, Array.init) + second
        let trailer = Array("grpc-status: 0\r\ngrpc-message: ok\r\n".utf8)
        bytes += [0x80] + withUnsafeBytes(of: UInt32(trailer.count).bigEndian, Array.init) + trailer
        let root = try GRPCDecoder.decode(Data(bytes), headers: [])
        #expect(root.children?.map(\.key) == ["frame 1", "frame 2", "trailers"])
        #expect(root.children?[0].children?.map(\.summary) == ["\"Lan\"", "7"])
        #expect(root.children?[1].children?.first?.summary == "1")
        #expect(root.children?[2].children?.map(\.key) == ["grpc-status", "grpc-message"])
        #expect(BodyViewer.preferred(contentType: "application/grpc+proto", data: Data(bytes), kind: .binary) == .grpc)
        #expect(BodyViewer.preferred(contentType: "application/x-protobuf", data: Data(first), kind: .binary) == .protobuf)
        #expect(BodyViewer.preferred(contentType: "application/msgpack", data: Data([0x80]), kind: .binary) == .messagePack)
        #expect(throws: StructuredDecodeError.self) { try GRPCDecoder.decode(Data([0x00, 0x00, 0x00, 0x00, 0x09, 0x01]), headers: []) }
    }

    @Test func decodedBodyPicksViewerAndAllowsManualSwitch() {
        let body = DecodedBody.make(data: Data([0x08, 0x96, 0x01]), headers: [HTTPHeader(name: "Content-Type", value: "application/x-protobuf")])
        #expect(body.preferred == .protobuf)
        if case .tree(let node) = body.preferredStructure { #expect(node.children?.first?.summary == "150") } else { Issue.record("no tree") }
        if case .failure = body.structure(for: .messagePack) {} else { Issue.record("msgpack should fail on 0x08 0x96 0x01 leftovers") }
        if case .failure = body.structure(for: .graphQL) {} else { Issue.record("graphQL should fail") }
    }
}
