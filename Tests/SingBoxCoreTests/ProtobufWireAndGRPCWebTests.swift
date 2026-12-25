import Foundation
import Testing
@testable import SingBoxCore

@Suite("Protobuf Wire & gRPC-Web Codec")
struct ProtobufWireAndGRPCWebTests {
    @Test("Encodes and decodes primitive wire types and submessages")
    func roundTripWireTypes() throws {
        var inner = ProtobufEncoder()
        inner.writeString("HK-01", fieldNumber: 1)
        inner.writeInt32(42, fieldNumber: 4)

        var enc = ProtobufEncoder()
        enc.writeUInt64(50_331_648, fieldNumber: 1)
        enc.writeBool(true, fieldNumber: 5)
        enc.writeFixed64(0x1122_3344_5566_7788, fieldNumber: 6)
        enc.writeFixed32(0xAABB_CCDD, fieldNumber: 7)
        enc.writeMessage(inner.data, fieldNumber: 8)
        enc.writeSInt64(-12345, fieldNumber: 9)

        var dec = ProtobufDecoder(data: enc.data)
        let fields = try dec.readAllFields()
        #expect(fields.count == 6)
        #expect(fields[0].number == 1 && fields[0].varintValue == 50_331_648)
        #expect(fields[1].number == 5 && fields[1].boolValue == true)
        #expect(fields[2].number == 6 && fields[2].fixed64Value == 0x1122_3344_5566_7788)
        #expect(fields[3].number == 7 && fields[3].fixed32Value == 0xAABB_CCDD)
        #expect(fields[4].number == 8)
        #expect(ProtobufDecoder.decodeZigZag64(fields[5].varintValue ?? 0) == -12345)

        let subData = try #require(fields[4].bytesValue)
        var subDec = ProtobufDecoder(data: subData)
        let subFields = try subDec.readAllFields()
        #expect(subFields.count == 2)
        #expect(subFields[0].stringValue == "HK-01")
        #expect(subFields[1].int32Value == 42)
    }

    @Test("Decodes StartedService Version, Status, Groups, and ClashMode (field 3)")
    func decodeStartedServiceMessages() throws {
        // Version
        var verEnc = ProtobufEncoder()
        verEnc.writeString("1.14.8", fieldNumber: 1)
        verEnc.writeInt32(1, fieldNumber: 2)
        let ver = try SingBoxGRPCWebClient.decodeVersion(verEnc.data)
        #expect(ver == CoreVersion(version: "1.14.8", apiVersion: 1))

        // Status
        var statusEnc = ProtobufEncoder()
        statusEnc.writeUInt64(48 * 1024 * 1024, fieldNumber: 1)
        statusEnc.writeInt32(64, fieldNumber: 2)
        statusEnc.writeInt32(12, fieldNumber: 3)
        statusEnc.writeInt32(15, fieldNumber: 4)
        statusEnc.writeBool(true, fieldNumber: 5)
        statusEnc.writeInt64(204_800, fieldNumber: 6)
        statusEnc.writeInt64(2_097_152, fieldNumber: 7)
        statusEnc.writeInt64(10_000_000, fieldNumber: 8)
        statusEnc.writeInt64(90_000_000, fieldNumber: 9)
        let status = try SingBoxGRPCWebClient.decodeStatus(statusEnc.data, intervalSeconds: 2.0)
        #expect(status.memory == 48 * 1024 * 1024)
        #expect(status.goroutines == 64)
        #expect(status.connectionsOut == 15)
        #expect(status.trafficAvailable == true)
        #expect(status.uplinkBytesPerSecond == 102_400)
        #expect(status.downlinkBytesPerSecond == 1_048_576)

        // Groups -> Group -> GroupItem
        var itemEnc = ProtobufEncoder()
        itemEnc.writeString("JP-Tokyo-01", fieldNumber: 1)
        itemEnc.writeString("vless", fieldNumber: 2)
        itemEnc.writeInt64(1_735_100_000, fieldNumber: 3)
        itemEnc.writeInt32(68, fieldNumber: 4)

        var groupEnc = ProtobufEncoder()
        groupEnc.writeString("Proxy", fieldNumber: 1)
        groupEnc.writeString("selector", fieldNumber: 2)
        groupEnc.writeBool(true, fieldNumber: 3)
        groupEnc.writeString("JP-Tokyo-01", fieldNumber: 4)
        groupEnc.writeBool(true, fieldNumber: 5)
        groupEnc.writeMessage(itemEnc.data, fieldNumber: 6)

        var groupsEnc = ProtobufEncoder()
        groupsEnc.writeMessage(groupEnc.data, fieldNumber: 1)

        let groups = try SingBoxGRPCWebClient.decodeGroups(groupsEnc.data)
        #expect(groups.count == 1)
        #expect(groups[0].tag == "Proxy")
        #expect(groups[0].selectable == true)
        #expect(groups[0].selected == "JP-Tokyo-01")
        #expect(groups[0].selectedDelay == 68)
        #expect(groups[0].items.first?.type == "vless")

        // ClashMode uses field number 3 in upstream daemon/started_service.proto
        var modeEnc = ProtobufEncoder()
        modeEnc.writeString("global", fieldNumber: 3)
        let decodedMode = try SingBoxGRPCWebClient.decodeClashMode(modeEnc.data)
        #expect(decodedMode == "global")
    }

    @Test("Parses chunked gRPC-Web data and trailer frames")
    func grpcWebFramingAndTrailers() throws {
        let msgPayload = Data([0x0A, 0x06, 0x31, 0x2E, 0x31, 0x34, 0x2E, 0x38])
        let msgFrame = GRPCWebCodec.encodeMessage(msgPayload)
        let trailerFrame = GRPCWebCodec.encodeTrailers([
            "grpc-status": "0",
            "grpc-message": ""
        ])

        var combined = Data()
        combined.append(msgFrame)
        combined.append(trailerFrame)

        // Feed byte-by-byte to simulate streaming chunks
        var parser = GRPCWebStreamParser()
        var decodedFrames: [GRPCWebFrame] = []
        for byte in combined {
            parser.append(byte)
            decodedFrames.append(contentsOf: try parser.drainFrames())
        }

        #expect(!parser.hasBufferedBytes)
        #expect(decodedFrames.count == 2)
        #expect(decodedFrames[0] == .message(msgPayload))
        if case .trailers(let trailers) = decodedFrames[1] {
            #expect(trailers["grpc-status"] == "0")
            try SingBoxGRPCWebClient.validateGRPCTrailers(trailers)
        } else {
            Issue.record("Expected trailers frame")
        }
    }

    @Test("Maps gRPC UNAUTHENTICATED (16) and error trailers")
    func grpcTrailerErrors() {
        #expect(throws: ProxyBackendError.unauthorized("invalid authorization")) {
            try SingBoxGRPCWebClient.validateGRPCTrailers([
                "grpc-status": "16",
                "grpc-message": "invalid%20authorization"
            ])
        }

        #expect(throws: ProxyBackendError.grpcStatus(5, "outbound not found")) {
            try SingBoxGRPCWebClient.validateGRPCTrailers([
                "grpc-status": "5",
                "grpc-message": "outbound%20not%20found"
            ])
        }
    }
}
