import Compression
import Domain
import Foundation

public enum BodyDecodingError: Error, Equatable, Sendable {
    case unsupportedEncoding(String)
    case malformed(String)
}

public enum BodyDecoder {
    public static let maxDecodedBytes = 64 * 1024 * 1024

    public static func decode(_ data: Data, headers: [HTTPHeader]) throws -> Data {
        guard let header = HeaderLookup.value("Content-Encoding", in: headers) else { return data }
        let encodings = header.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var result = data
        for encoding in encodings.reversed() {
            result = try decode(result, encoding: encoding)
        }
        return result
    }

    public static func decode(_ data: Data, encoding: String) throws -> Data {
        switch encoding {
        case "", "identity": return data
        case "gzip", "x-gzip": return try gunzip(data)
        case "deflate": return try inflate(data)
        case "br": return try run(data, algorithm: COMPRESSION_BROTLI, name: "br")
        default: throw BodyDecodingError.unsupportedEncoding(encoding)
        }
    }

    static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else {
            throw BodyDecodingError.malformed("gzip")
        }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {
            guard offset + 2 <= bytes.count else { throw BodyDecodingError.malformed("gzip") }
            offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
        }
        if flags & 0x08 != 0 { offset = try skipZeroTerminated(bytes, from: offset) }
        if flags & 0x10 != 0 { offset = try skipZeroTerminated(bytes, from: offset) }
        if flags & 0x02 != 0 { offset += 2 }
        guard offset < bytes.count else { throw BodyDecodingError.malformed("gzip") }
        return try run(Data(bytes[offset...]), algorithm: COMPRESSION_ZLIB, name: "gzip")
    }

    static func inflate(_ data: Data) throws -> Data {
        let bytes = [UInt8](data.prefix(2))
        let hasZlibHeader = bytes.count == 2 && bytes[0] & 0x0F == 8 && (UInt16(bytes[0]) << 8 | UInt16(bytes[1])) % 31 == 0
        return try run(hasZlibHeader ? data.dropFirst(2) : data, algorithm: COMPRESSION_ZLIB, name: "deflate")
    }

    private static func skipZeroTerminated(_ bytes: [UInt8], from start: Int) throws -> Int {
        guard let end = bytes[start...].firstIndex(of: 0) else { throw BodyDecodingError.malformed("gzip") }
        return end + 1
    }

    private static func run(_ input: Data, algorithm: compression_algorithm, name: String) throws -> Data {
        guard !input.isEmpty else { return Data() }
        let bufferSize = 64 * 1024
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { destination.deallocate() }
        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else {
            throw BodyDecodingError.malformed(name)
        }
        defer { compression_stream_destroy(streamPointer) }
        var output = Data()
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            streamPointer.pointee.src_ptr = base
            streamPointer.pointee.src_size = raw.count
            while true {
                streamPointer.pointee.dst_ptr = destination
                streamPointer.pointee.dst_size = bufferSize
                let status = compression_stream_process(streamPointer, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - streamPointer.pointee.dst_size
                output.append(destination, count: produced)
                guard output.count <= maxDecodedBytes else { throw BodyDecodingError.malformed(name) }
                switch status {
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && streamPointer.pointee.src_size == 0 { throw BodyDecodingError.malformed(name) }
                case COMPRESSION_STATUS_END:
                    return
                default:
                    throw BodyDecodingError.malformed(name)
                }
            }
        }
        return output
    }
}
