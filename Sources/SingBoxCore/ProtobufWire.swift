import Foundation

// MARK: - Protobuf Wire Codec

public enum ProtobufWireError: Error, Equatable, Sendable {
    case unexpectedEOF
    case malformedVarint
    case invalidWireType(UInt8)
    case invalidUTF8
    case lengthExceedsRemaining(expected: Int, remaining: Int)
    case unsupportedWireType(UInt8)
}

public enum ProtobufWireType: UInt8, Sendable {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

public struct ProtobufField: Equatable, Sendable {
    public let number: UInt32
    public let wireType: ProtobufWireType
    public let varintValue: UInt64?
    public let fixed64Value: UInt64?
    public let fixed32Value: UInt32?
    public let bytesValue: Data?

    public var int64Value: Int64? {
        varintValue.map { Int64(bitPattern: $0) }
    }

    public var int32Value: Int32? {
        varintValue.map { Int32(truncatingIfNeeded: $0) }
    }

    public var boolValue: Bool? {
        varintValue.map { $0 != 0 }
    }

    public var stringValue: String? {
        bytesValue.flatMap { String(data: $0, encoding: .utf8) }
    }
}

public struct ProtobufEncoder: Sendable {
    public private(set) var data = Data()

    public init() {}

    public mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    public mutating func writeTag(fieldNumber: UInt32, wireType: ProtobufWireType) {
        let tag = (UInt64(fieldNumber) << 3) | UInt64(wireType.rawValue)
        writeVarint(tag)
    }

    public mutating func writeUInt64(_ value: UInt64, fieldNumber: UInt32, omitIfZero: Bool = true) {
        if omitIfZero && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(value)
    }

    public mutating func writeInt64(_ value: Int64, fieldNumber: UInt32, omitIfZero: Bool = true) {
        if omitIfZero && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(UInt64(bitPattern: value))
    }

    public mutating func writeInt32(_ value: Int32, fieldNumber: UInt32, omitIfZero: Bool = true) {
        if omitIfZero && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    public mutating func writeSInt64(_ value: Int64, fieldNumber: UInt32, omitIfZero: Bool = true) {
        if omitIfZero && value == 0 { return }
        let zigzag = UInt64(bitPattern: (value << 1) ^ (value >> 63))
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(zigzag)
    }

    public mutating func writeBool(_ value: Bool, fieldNumber: UInt32, omitIfFalse: Bool = true) {
        if omitIfFalse && !value { return }
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(value ? 1 : 0)
    }

    public mutating func writeFixed64(_ value: UInt64, fieldNumber: UInt32, omitIfZero: Bool = true) {
        if omitIfZero && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .fixed64)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeFixed32(_ value: UInt32, fieldNumber: UInt32, omitIfZero: Bool = true) {
        if omitIfZero && value == 0 { return }
        writeTag(fieldNumber: fieldNumber, wireType: .fixed32)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func writeBytes(_ bytes: Data, fieldNumber: UInt32, omitIfEmpty: Bool = true) {
        if omitIfEmpty && bytes.isEmpty { return }
        writeTag(fieldNumber: fieldNumber, wireType: .lengthDelimited)
        writeVarint(UInt64(bytes.count))
        data.append(bytes)
    }

    public mutating func writeString(_ string: String, fieldNumber: UInt32, omitIfEmpty: Bool = true) {
        if omitIfEmpty && string.isEmpty { return }
        writeBytes(Data(string.utf8), fieldNumber: fieldNumber, omitIfEmpty: false)
    }

    public mutating func writeMessage(_ messageData: Data, fieldNumber: UInt32, omitIfEmpty: Bool = false) {
        if omitIfEmpty && messageData.isEmpty { return }
        writeTag(fieldNumber: fieldNumber, wireType: .lengthDelimited)
        writeVarint(UInt64(messageData.count))
        data.append(messageData)
    }
}

public struct ProtobufDecoder: Sendable {
    private let bytes: [UInt8]
    private var index: Int = 0

    public init(data: Data) {
        self.bytes = Array(data)
    }

    public var isAtEnd: Bool {
        index >= bytes.count
    }

    public static func decodeZigZag64(_ value: UInt64) -> Int64 {
        Int64(bitPattern: (value >> 1) ^ (0 &- (value & 1)))
    }

    public mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if shift == 63 && byte > 1 {
                throw ProtobufWireError.malformedVarint
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 {
                throw ProtobufWireError.malformedVarint
            }
        }
        throw ProtobufWireError.unexpectedEOF
    }

    public mutating func readFixed64() throws -> UInt64 {
        guard index + 8 <= bytes.count else {
            throw ProtobufWireError.unexpectedEOF
        }
        var value: UInt64 = 0
        for offset in 0..<8 {
            value |= UInt64(bytes[index + offset]) << (UInt64(offset) * 8)
        }
        index += 8
        return value
    }

    public mutating func readFixed32() throws -> UInt32 {
        guard index + 4 <= bytes.count else {
            throw ProtobufWireError.unexpectedEOF
        }
        var value: UInt32 = 0
        for offset in 0..<4 {
            value |= UInt32(bytes[index + offset]) << (UInt32(offset) * 8)
        }
        index += 4
        return value
    }

    public mutating func readLengthDelimited() throws -> Data {
        let length64 = try readVarint()
        guard length64 <= UInt64(Int.max) else {
            throw ProtobufWireError.lengthExceedsRemaining(expected: Int.max, remaining: bytes.count - index)
        }
        let length = Int(length64)
        let remaining = bytes.count - index
        guard length <= remaining else {
            throw ProtobufWireError.lengthExceedsRemaining(expected: length, remaining: remaining)
        }
        let slice = Data(bytes[index..<(index + length)])
        index += length
        return slice
    }

    public mutating func readAllFields() throws -> [ProtobufField] {
        var fields: [ProtobufField] = []
        while !isAtEnd {
            let tag = try readVarint()
            let fieldNumber = UInt32(truncatingIfNeeded: tag >> 3)
            let rawWireType = UInt8(tag & 0x07)
            guard let wireType = ProtobufWireType(rawValue: rawWireType) else {
                throw ProtobufWireError.invalidWireType(rawWireType)
            }
            switch wireType {
            case .varint:
                let v = try readVarint()
                fields.append(ProtobufField(number: fieldNumber, wireType: wireType, varintValue: v, fixed64Value: nil, fixed32Value: nil, bytesValue: nil))
            case .fixed64:
                let v = try readFixed64()
                fields.append(ProtobufField(number: fieldNumber, wireType: wireType, varintValue: nil, fixed64Value: v, fixed32Value: nil, bytesValue: nil))
            case .lengthDelimited:
                let payload = try readLengthDelimited()
                fields.append(ProtobufField(number: fieldNumber, wireType: wireType, varintValue: nil, fixed64Value: nil, fixed32Value: nil, bytesValue: payload))
            case .fixed32:
                let v = try readFixed32()
                fields.append(ProtobufField(number: fieldNumber, wireType: wireType, varintValue: nil, fixed64Value: nil, fixed32Value: v, bytesValue: nil))
            }
        }
        return fields
    }
}

// MARK: - gRPC-Web 5-byte Frame Codec

public enum GRPCWebFrameError: Error, Equatable, Sendable {
    case compressedFrameUnsupported
    case unknownFlags(UInt8)
    case truncatedFrame
}

public enum GRPCWebFrame: Equatable, Sendable {
    case message(Data)
    case trailers([String: String])
}

public enum GRPCWebCodec {
    public static let messageFlag: UInt8 = 0x00
    public static let trailersFlag: UInt8 = 0x80

    public static func encodeMessage(_ payload: Data) -> Data {
        var out = Data(capacity: 5 + payload.count)
        out.append(messageFlag)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    public static func encodeTrailers(_ trailers: [String: String]) -> Data {
        let lines = trailers
            .sorted { $0.key < $1.key }
            .map { "\($0.key.lowercased()): \($0.value)\r\n" }
            .joined()
        let payload = Data(lines.utf8)
        var out = Data(capacity: 5 + payload.count)
        out.append(trailersFlag)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    public static func parseTrailers(_ data: Data) -> [String: String] {
        guard let text = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    public static func decodeFrames(from data: Data) throws -> [GRPCWebFrame] {
        var parser = GRPCWebStreamParser()
        parser.append(data)
        let frames = try parser.drainFrames()
        if parser.hasBufferedBytes {
            throw GRPCWebFrameError.truncatedFrame
        }
        return frames
    }
}

public struct GRPCWebStreamParser: Sendable {
    private var buffer = Data()

    public init() {}

    public var hasBufferedBytes: Bool {
        !buffer.isEmpty
    }

    public mutating func append(_ chunk: Data) {
        buffer.append(chunk)
    }

    public mutating func append(_ byte: UInt8) {
        buffer.append(byte)
    }

    public mutating func drainFrames() throws -> [GRPCWebFrame] {
        var frames: [GRPCWebFrame] = []
        while buffer.count >= 5 {
            let start = buffer.startIndex
            let flag = buffer[start]
            let b0 = UInt32(buffer[start + 1]) << 24
            let b1 = UInt32(buffer[start + 2]) << 16
            let b2 = UInt32(buffer[start + 3]) << 8
            let b3 = UInt32(buffer[start + 4])
            let payloadLength = Int(b0 | b1 | b2 | b3)

            guard buffer.count >= 5 + payloadLength else {
                break
            }

            let payloadStart = start + 5
            let payloadEnd = payloadStart + payloadLength
            let payload = Data(buffer[payloadStart..<payloadEnd])
            buffer.removeFirst(5 + payloadLength)

            if (flag & 0x01) != 0 {
                throw GRPCWebFrameError.compressedFrameUnsupported
            }
            if (flag & 0x80) != 0 {
                frames.append(.trailers(GRPCWebCodec.parseTrailers(payload)))
            } else if flag == 0x00 {
                frames.append(.message(payload))
            } else {
                throw GRPCWebFrameError.unknownFlags(flag)
            }
        }
        return frames
    }
}
