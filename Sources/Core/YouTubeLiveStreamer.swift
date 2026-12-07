import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Network
import Observation
import UIKit
import VideoToolbox

// MARK: - Minimal AMF0 Encoder & Decoder (RTMP 1.0)

private enum AMF0Value {
    case number(Double)
    case boolean(Bool)
    case string(String)
    case object([(String, AMF0Value)])
    case ecmaArray([(String, AMF0Value)])
    case null

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var numberValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    func property(_ key: String) -> AMF0Value? {
        switch self {
        case .object(let pairs), .ecmaArray(let pairs):
            return pairs.first(where: { $0.0 == key })?.1
        default:
            return nil
        }
    }
}

private enum AMF0 {
    static func encode(_ value: AMF0Value) -> Data {
        var out = Data()
        append(value, to: &out)
        return out
    }

    static func encodeList(_ values: [AMF0Value]) -> Data {
        var out = Data()
        for v in values { append(v, to: &out) }
        return out
    }

    private static func append(_ value: AMF0Value, to out: inout Data) {
        switch value {
        case .number(let n):
            out.append(0x00)
            var bits = n.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        case .boolean(let b):
            out.append(0x01)
            out.append(b ? 0x01 : 0x00)
        case .string(let s):
            let utf8 = Data(s.utf8)
            out.append(0x02)
            var len = UInt16(utf8.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(utf8)
        case .object(let pairs):
            out.append(0x03)
            for (k, v) in pairs {
                appendKey(k, to: &out)
                append(v, to: &out)
            }
            out.append(contentsOf: [0x00, 0x00, 0x09])
        case .ecmaArray(let pairs):
            out.append(0x08)
            var count = UInt32(pairs.count).bigEndian
            withUnsafeBytes(of: &count) { out.append(contentsOf: $0) }
            for (k, v) in pairs {
                appendKey(k, to: &out)
                append(v, to: &out)
            }
            out.append(contentsOf: [0x00, 0x00, 0x09])
        case .null:
            out.append(0x05)
        }
    }

    private static func appendKey(_ key: String, to out: inout Data) {
        let utf8 = Data(key.utf8)
        var len = UInt16(utf8.count).bigEndian
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(utf8)
    }

    static func decodeAll(_ data: Data) -> [AMF0Value] {
        var offset = 0
        var values: [AMF0Value] = []
        while offset < data.count {
            guard let v = decodeOne(data, offset: &offset) else { break }
            values.append(v)
        }
        return values
    }

    private static func decodeOne(_ data: Data, offset: inout Int) -> AMF0Value? {
        guard offset < data.count else { return nil }
        let marker = data[offset]
        offset += 1
        switch marker {
        case 0x00: // Number
            guard offset + 8 <= data.count else { return nil }
            var raw: UInt64 = 0
            for i in 0..<8 { raw = (raw << 8) | UInt64(data[offset + i]) }
            offset += 8
            return .number(Double(bitPattern: raw))
        case 0x01: // Boolean
            guard offset < data.count else { return nil }
            let b = data[offset] != 0
            offset += 1
            return .boolean(b)
        case 0x02: // String
            guard offset + 2 <= data.count else { return nil }
            let len = Int(data[offset]) << 8 | Int(data[offset + 1])
            offset += 2
            guard offset + len <= data.count else { return nil }
            let s = String(data: data[offset..<(offset + len)], encoding: .utf8) ?? ""
            offset += len
            return .string(s)
        case 0x03: // Object
            return .object(decodeProperties(data, offset: &offset))
        case 0x05, 0x06: // Null / Undefined
            return .null
        case 0x08: // ECMA Array
            guard offset + 4 <= data.count else { return nil }
            offset += 4
            return .ecmaArray(decodeProperties(data, offset: &offset))
        case 0x0A: // Strict array
            guard offset + 4 <= data.count else { return nil }
            let count = Int(data[offset]) << 24 | Int(data[offset + 1]) << 16 | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
            offset += 4
            for _ in 0..<count {
                _ = decodeOne(data, offset: &offset)
            }
            return .null
        default:
            return nil
        }
    }

    private static func decodeProperties(_ data: Data, offset: inout Int) -> [(String, AMF0Value)] {
        var pairs: [(String, AMF0Value)] = []
        while offset + 2 <= data.count {
            let len = Int(data[offset]) << 8 | Int(data[offset + 1])
            offset += 2
            if len == 0 {
                if offset < data.count && data[offset] == 0x09 {
                    offset += 1
                }
                break
            }
            guard offset + len <= data.count else { break }
            let key = String(data: data[offset..<(offset + len)], encoding: .utf8) ?? ""
            offset += len
            guard let val = decodeOne(data, offset: &offset) else { break }
            pairs.append((key, val))
        }
        return pairs
    }
}

// MARK: - Low-Level RTMP / RTMPS Connection

private struct RTMPMessage {
    let typeID: UInt8
    let timestamp: UInt32
    let streamID: UInt32
    let payload: Data
}

private final class RTMPClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cloud.tsbp.canondrop.rtmp", qos: .userInitiated)
    private var connection: NWConnection?
    private var readBuffer = Data()
    private var inChunkSize: Int = 128
    private let outChunkSize: Int = 4096
    private var streamID: UInt32 = 1
    private var isClosed = false

    // Chunk reassembly state per CSID
    private struct InChunkHeader {
        var timestamp: UInt32 = 0
        var timestampDelta: UInt32 = 0
        var length: Int = 0
        var typeID: UInt8 = 0
        var streamID: UInt32 = 0
        var buffer = Data()
    }
    private var inChunks: [Int: InChunkHeader] = [:]

    var onBytesSent: ((Int) -> Void)?
    var onError: ((String) -> Void)?

    struct ParsedEndpoint {
        let host: String
        let port: UInt16
        let useTLS: Bool
        let app: String
        let tcUrl: String
    }

    static func parseEndpoint(serverURL: String) throws -> ParsedEndpoint {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "rtmp" || scheme == "rtmps"),
              let host = url.host, !host.isEmpty else {
            throw NSError(domain: "RTMP", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "URL RTMP inválida. Use rtmps://a.rtmps.youtube.com/live2 ou rtmp://..."
            ])
        }
        let useTLS = (scheme == "rtmps")
        let port = UInt16(url.port ?? (useTLS ? 443 : 1935))
        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let app = rawPath.isEmpty ? "live2" : rawPath
        let cleanTcUrl = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        return ParsedEndpoint(host: host, port: port, useTLS: useTLS, app: app, tcUrl: cleanTcUrl)
    }

    func connectAndPublish(serverURL: String, streamKey: String, width: Int, height: Int, bitrateKbps: Int) async throws {
        let ep = try Self.parseEndpoint(serverURL: serverURL)
        let cleanKey = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw NSError(domain: "RTMP", code: 0, userInfo: [
                NSLocalizedDescriptionKey: "Cole sua Chave de Transmissão (Stream Key) do YouTube Studio."
            ])
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.connectionTimeout = 10

        let params: NWParameters = ep.useTLS
            ? NWParameters(tls: NWProtocolTLS.Options(), tcp: tcpOptions)
            : NWParameters(tls: nil, tcp: tcpOptions)
        // Explicitly allow cellular/5G so YouTube uploads work even if Wi-Fi is camera-only!
        params.prohibitedInterfaceTypes = []

        guard let nwPort = NWEndpoint.Port(rawValue: ep.port) else {
            throw NSError(domain: "RTMP", code: 0, userInfo: [NSLocalizedDescriptionKey: "Porta RTMP inválida."])
        }
        let conn = NWConnection(host: NWEndpoint.Host(ep.host), port: nwPort, using: params)
        self.connection = conn

        try await waitForReady(conn)

        // 1. RTMP Handshake (C0 + C1 -> S0 + S1 + S2 -> C2)
        var c0c1 = Data(count: 1 + 1536)
        c0c1[0] = 0x03
        for i in 9..<c0c1.count {
            c0c1[i] = UInt8.random(in: 0...255)
        }
        try await sendRaw(c0c1)

        let s0 = try await readExact(1)
        guard s0.first == 0x03 else {
            throw NSError(domain: "RTMP", code: 0, userInfo: [NSLocalizedDescriptionKey: "Servidor RTMP respondeu versão incompatível."])
        }
        let s1 = try await readExact(1536)
        _ = try await readExact(1536) // S2
        try await sendRaw(s1) // C2 = echo of S1

        // 2. Set Outbound Chunk Size = 4096
        var chunkPayload = Data(count: 4)
        var csBE = UInt32(outChunkSize).bigEndian
        withUnsafeBytes(of: &csBE) { chunkPayload.replaceSubrange(0..<4, with: $0) }
        try await sendMessage(csid: 2, typeID: 1, timestamp: 0, streamID: 0, payload: chunkPayload)

        // 3. AMF0 connect (tx 1)
        let connectPayload = AMF0.encodeList([
            .string("connect"),
            .number(1.0),
            .object([
                ("app", .string(ep.app)),
                ("type", .string("nonprivate")),
                ("flashVer", .string("FMLE/3.0 (compatible; CanonDrop/1.0)")),
                ("tcUrl", .string(ep.tcUrl)),
                ("fpad", .boolean(false)),
                ("capabilities", .number(15)),
                ("audioCodecs", .number(0x0400)), // AAC
                ("videoCodecs", .number(0x0080)), // H.264
                ("videoFunction", .number(1))
            ])
        ])
        try await sendMessage(csid: 3, typeID: 20, timestamp: 0, streamID: 0, payload: connectPayload)
        _ = try await waitForCommandResult(transactionID: 1.0)

        // 4. releaseStream (tx 2), FCPublish (tx 3), createStream (tx 4)
        try await sendMessage(csid: 3, typeID: 20, timestamp: 0, streamID: 0, payload: AMF0.encodeList([
            .string("releaseStream"), .number(2.0), .null, .string(cleanKey)
        ]))
        try await sendMessage(csid: 3, typeID: 20, timestamp: 0, streamID: 0, payload: AMF0.encodeList([
            .string("FCPublish"), .number(3.0), .null, .string(cleanKey)
        ]))
        try await sendMessage(csid: 3, typeID: 20, timestamp: 0, streamID: 0, payload: AMF0.encodeList([
            .string("createStream"), .number(4.0), .null
        ]))

        let createResult = try await waitForCommandResult(transactionID: 4.0)
        if createResult.count >= 4, let sid = createResult[3].numberValue, sid > 0 {
            self.streamID = UInt32(sid)
        } else {
            self.streamID = 1
        }

        // 5. publish
        try await sendMessage(csid: 8, typeID: 20, timestamp: 0, streamID: streamID, payload: AMF0.encodeList([
            .string("publish"),
            .number(0.0),
            .null,
            .string(cleanKey),
            .string("live")
        ]))
        try await waitForPublishStart()

        // 6. @setDataFrame / onMetaData
        let meta = AMF0.encodeList([
            .string("@setDataFrame"),
            .string("onMetaData"),
            .ecmaArray([
                ("width", .number(Double(width))),
                ("height", .number(Double(height))),
                ("videodatarate", .number(Double(bitrateKbps))),
                ("framerate", .number(30)),
                ("videocodecid", .number(7)), // AVC
                ("audiodatarate", .number(128)),
                ("audiosamplerate", .number(44100)),
                ("audiosamplesize", .number(16)),
                ("stereo", .boolean(true)),
                ("audiocodecid", .number(10)), // AAC
                ("encoder", .string("CanonDrop iOS"))
            ])
        ])
        try await sendMessage(csid: 4, typeID: 18, timestamp: 0, streamID: streamID, payload: meta)

        // Start passive reader loop to handle server pings & detect disconnects cleanly
        startPassiveReadLoop()
    }

    func sendVideoPacket(timestampMs: UInt32, flvPayload: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            let packet = self.buildChunks(csid: 6, typeID: 9, timestamp: timestampMs, streamID: self.streamID, payload: flvPayload)
            self.sendAsyncNoWait(packet)
        }
    }

    func sendAudioPacket(timestampMs: UInt32, flvPayload: Data) {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            let packet = self.buildChunks(csid: 4, typeID: 8, timestamp: timestampMs, streamID: self.streamID, payload: flvPayload)
            self.sendAsyncNoWait(packet)
        }
    }

    func close() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isClosed = true
            self.connection?.cancel()
            self.connection = nil
        }
    }

    // MARK: - Internal Helpers

    private func waitForReady(_ conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            conn.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    cont.resume()
                case .failed(let err):
                    resumed = true
                    cont.resume(throwing: NSError(domain: "RTMP", code: 0, userInfo: [
                        NSLocalizedDescriptionKey: "Falha ao conectar no servidor RTMP: \(err.localizedDescription)"
                    ]))
                case .cancelled:
                    resumed = true
                    cont.resume(throwing: NSError(domain: "RTMP", code: 0, userInfo: [
                        NSLocalizedDescriptionKey: "Conexão RTMP cancelada."
                    ]))
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private func sendRaw(_ data: Data) async throws {
        guard let conn = connection else {
            throw NSError(domain: "RTMP", code: 0, userInfo: [NSLocalizedDescriptionKey: "Conexão RTMP fechada."])
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err {
                    cont.resume(throwing: err)
                } else {
                    self.onBytesSent?(data.count)
                    cont.resume()
                }
            })
        }
    }

    private func sendAsyncNoWait(_ data: Data) {
        guard let conn = connection, !isClosed else { return }
        conn.send(content: data, completion: .contentProcessed { [weak self] err in
            guard let self else { return }
            if let err {
                if !self.isClosed {
                    self.isClosed = true
                    self.onError?("Conexão com o YouTube caiu: \(err.localizedDescription)")
                }
            } else {
                self.onBytesSent?(data.count)
            }
        })
    }

    private func readExact(_ count: Int) async throws -> Data {
        while readBuffer.count < count {
            let chunk = try await receiveChunk()
            readBuffer.append(chunk)
        }
        let result = Data(readBuffer.prefix(count))
        readBuffer.removeFirst(count)
        return result
    }

    private func receiveChunk() async throws -> Data {
        guard let conn = connection else {
            throw NSError(domain: "RTMP", code: 0, userInfo: [NSLocalizedDescriptionKey: "Conexão RTMP encerrada."])
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                if let err {
                    cont.resume(throwing: err)
                } else if let data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(throwing: NSError(domain: "RTMP", code: 0, userInfo: [
                        NSLocalizedDescriptionKey: "Servidor encerrou a conexão RTMP (verifique sua Chave de Transmissão)."
                    ]))
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
    }

    private func sendMessage(csid: UInt8, typeID: UInt8, timestamp: UInt32, streamID: UInt32, payload: Data) async throws {
        let bytes = buildChunks(csid: csid, typeID: typeID, timestamp: timestamp, streamID: streamID, payload: payload)
        try await sendRaw(bytes)
    }

    private func buildChunks(csid: UInt8, typeID: UInt8, timestamp: UInt32, streamID: UInt32, payload: Data) -> Data {
        var out = Data()
        out.reserveCapacity(payload.count + 32)

        // Format 0 header (12 bytes) + optional 4-byte extended timestamp
        let useExtTS = timestamp >= 0xFFFFFF
        let tsField: UInt32 = useExtTS ? 0xFFFFFF : timestamp

        out.append(csid & 0x3F) // fmt = 0
        out.append(UInt8((tsField >> 16) & 0xFF))
        out.append(UInt8((tsField >> 8) & 0xFF))
        out.append(UInt8(tsField & 0xFF))

        let len = payload.count
        out.append(UInt8((len >> 16) & 0xFF))
        out.append(UInt8((len >> 8) & 0xFF))
        out.append(UInt8(len & 0xFF))

        out.append(typeID)

        // Message Stream ID is LITTLE-ENDIAN in RTMP!
        out.append(UInt8(streamID & 0xFF))
        out.append(UInt8((streamID >> 8) & 0xFF))
        out.append(UInt8((streamID >> 16) & 0xFF))
        out.append(UInt8((streamID >> 24) & 0xFF))

        if useExtTS {
            var extBE = timestamp.bigEndian
            withUnsafeBytes(of: &extBE) { out.append(contentsOf: $0) }
        }

        var offset = 0
        while offset < payload.count {
            if offset > 0 {
                out.append(0xC0 | (csid & 0x3F)) // fmt = 3 continuation
                if useExtTS {
                    var extBE = timestamp.bigEndian
                    withUnsafeBytes(of: &extBE) { out.append(contentsOf: $0) }
                }
            }
            let end = min(offset + outChunkSize, payload.count)
            out.append(payload[offset..<end])
            offset = end
        }
        return out
    }

    private func readNextMessage() async throws -> RTMPMessage {
        while true {
            let b0 = try await readExact(1)[0]
            let fmt = (b0 >> 6) & 0x03
            var csid = Int(b0 & 0x3F)
            if csid == 0 {
                csid = 64 + Int(try await readExact(1)[0])
            } else if csid == 1 {
                let b = try await readExact(2)
                csid = 64 + Int(b[0]) + 256 * Int(b[1])
            }

            var state = inChunks[csid] ?? InChunkHeader()

            switch fmt {
            case 0:
                let hdr = try await readExact(11)
                let ts = (UInt32(hdr[0]) << 16) | (UInt32(hdr[1]) << 8) | UInt32(hdr[2])
                let len = (Int(hdr[3]) << 16) | (Int(hdr[4]) << 8) | Int(hdr[5])
                let typeID = hdr[6]
                let sid = UInt32(hdr[7]) | (UInt32(hdr[8]) << 8) | (UInt32(hdr[9]) << 16) | (UInt32(hdr[10]) << 24)
                state.timestamp = ts
                state.timestampDelta = 0
                state.length = len
                state.typeID = typeID
                state.streamID = sid
                state.buffer.removeAll(keepingCapacity: true)
                if ts == 0xFFFFFF {
                    let ext = try await readExact(4)
                    state.timestamp = (UInt32(ext[0]) << 24) | (UInt32(ext[1]) << 16) | (UInt32(ext[2]) << 8) | UInt32(ext[3])
                }
            case 1:
                let hdr = try await readExact(7)
                var delta = (UInt32(hdr[0]) << 16) | (UInt32(hdr[1]) << 8) | UInt32(hdr[2])
                let len = (Int(hdr[3]) << 16) | (Int(hdr[4]) << 8) | Int(hdr[5])
                let typeID = hdr[6]
                if delta == 0xFFFFFF {
                    let ext = try await readExact(4)
                    delta = (UInt32(ext[0]) << 24) | (UInt32(ext[1]) << 16) | (UInt32(ext[2]) << 8) | UInt32(ext[3])
                }
                state.timestampDelta = delta
                state.timestamp &+= delta
                state.length = len
                state.typeID = typeID
                state.buffer.removeAll(keepingCapacity: true)
            case 2:
                let hdr = try await readExact(3)
                var delta = (UInt32(hdr[0]) << 16) | (UInt32(hdr[1]) << 8) | UInt32(hdr[2])
                if delta == 0xFFFFFF {
                    let ext = try await readExact(4)
                    delta = (UInt32(ext[0]) << 24) | (UInt32(ext[1]) << 16) | (UInt32(ext[2]) << 8) | UInt32(ext[3])
                }
                state.timestampDelta = delta
                state.timestamp &+= delta
                state.buffer.removeAll(keepingCapacity: true)
            default:
                if state.buffer.isEmpty {
                    state.timestamp &+= state.timestampDelta
                }
            }

            let remaining = max(0, state.length - state.buffer.count)
            let toRead = min(inChunkSize, remaining)
            if toRead > 0 {
                let chunkData = try await readExact(toRead)
                state.buffer.append(chunkData)
            }

            if state.buffer.count >= state.length {
                let msg = RTMPMessage(
                    typeID: state.typeID,
                    timestamp: state.timestamp,
                    streamID: state.streamID,
                    payload: state.buffer
                )
                state.buffer = Data()
                inChunks[csid] = state

                // Handle protocol control messages transparently
                if msg.typeID == 1 && msg.payload.count >= 4 {
                    let newSize = (Int(msg.payload[0]) << 24) | (Int(msg.payload[1]) << 16) | (Int(msg.payload[2]) << 8) | Int(msg.payload[3])
                    if newSize > 0 && newSize <= 16_777_216 {
                        inChunkSize = newSize
                    }
                    continue
                }
                if msg.typeID == 4 && msg.payload.count >= 6 {
                    let eventType = (UInt16(msg.payload[0]) << 8) | UInt16(msg.payload[1])
                    if eventType == 6 { // PingRequest -> respond with PingResponse (7)
                        var pong = msg.payload
                        pong[0] = 0x00
                        pong[1] = 0x07
                        try? await sendMessage(csid: 2, typeID: 4, timestamp: 0, streamID: 0, payload: pong)
                    }
                    continue
                }
                if msg.typeID == 5 || msg.typeID == 6 || msg.typeID == 3 {
                    continue
                }
                return msg
            } else {
                inChunks[csid] = state
            }
        }
    }

    private func waitForCommandResult(transactionID: Double) async throws -> [AMF0Value] {
        for _ in 0..<25 {
            let msg = try await readNextMessage()
            guard msg.typeID == 20 else { continue }
            let vals = AMF0.decodeAll(msg.payload)
            guard vals.count >= 2,
                  let cmd = vals[0].stringValue,
                  let tx = vals[1].numberValue else { continue }
            if tx == transactionID {
                if cmd == "_result" {
                    return vals
                } else if cmd == "_error" {
                    let desc = vals.dropFirst(2).compactMap { $0.property("description")?.stringValue }.first
                    throw NSError(domain: "RTMP", code: 0, userInfo: [
                        NSLocalizedDescriptionKey: "YouTube recusou a conexão: \(desc ?? "erro no comando RTMP")."
                    ])
                }
            }
        }
        throw NSError(domain: "RTMP", code: 0, userInfo: [NSLocalizedDescriptionKey: "Tempo esgotado aguardando resposta do YouTube."])
    }

    private func waitForPublishStart() async throws {
        for _ in 0..<25 {
            let msg = try await readNextMessage()
            guard msg.typeID == 20 else { continue }
            let vals = AMF0.decodeAll(msg.payload)
            guard let cmd = vals.first?.stringValue else { continue }
            if cmd == "onStatus" {
                let infoObj = vals.count >= 4 ? vals[3] : vals.last
                let code = infoObj?.property("code")?.stringValue ?? ""
                let desc = infoObj?.property("description")?.stringValue ?? code
                if code == "NetStream.Publish.Start" {
                    return
                }
                if code.contains("Failed") || code.contains("BadName") || code.contains("Rejected") {
                    throw NSError(domain: "RTMP", code: 0, userInfo: [
                        NSLocalizedDescriptionKey: "Chave recusada pelo YouTube (\(desc)). Confira sua Stream Key no YouTube Studio."
                    ])
                }
            }
        }
        throw NSError(domain: "RTMP", code: 0, userInfo: [
            NSLocalizedDescriptionKey: "O servidor não confirmou início da publicação (NetStream.Publish.Start)."
        ])
    }

    private func startPassiveReadLoop() {
        Task { [weak self] in
            while let self, !self.isClosed {
                do {
                    _ = try await self.readNextMessage()
                } catch {
                    if !self.isClosed {
                        self.isClosed = true
                        self.onError?(error.localizedDescription)
                    }
                    break
                }
            }
        }
    }
}

// MARK: - YouTube Live Streamer (Hardware VideoToolbox H.264 + AAC + RTMP/RTMPS)

@Observable
@MainActor
final class YouTubeLiveStreamer {
    var isConnecting = false
    var isLive = false
    var isMuted = false
    var elapsedSeconds: Int = 0
    var currentBitrateKbps: Int = 0
    var framesSent: Int = 0
    var statusMessage: String = "Pronto para transmitir"
    var errorMessage: String?

    var onLog: ((String) -> Void)?

    private let videoWidth = 1280
    private let videoHeight = 720
    private let videoFPS: Double = 30.0

    private nonisolated(unsafe) var rtmpClient: RTMPClient?
    private nonisolated(unsafe) var compressionSession: VTCompressionSession?
    private nonisolated(unsafe) var pixelBufferPool: CVPixelBufferPool?
    private var frameTimer: DispatchSourceTimer?
    private var statsTimer: Task<Void, Never>?

    private var audioEngine: AVAudioEngine?
    private nonisolated(unsafe) var audioConverter: AVAudioConverter?
    private var silentAudioTimer: DispatchSourceTimer?
    private nonisolated(unsafe) var audioTargetFormat: AVAudioFormat?
    private nonisolated(unsafe) var audioSentHeader = false
    private nonisolated(unsafe) var videoSentHeader = false

    private let encodeQueue = DispatchQueue(label: "cloud.tsbp.canondrop.live.encode", qos: .userInitiated)
    private let frameLock = NSLock()
    private nonisolated(unsafe) var latestCGImage: CGImage?
    private nonisolated(unsafe) var streamStartMachTime: CFAbsoluteTime = 0
    private nonisolated(unsafe) var frameIndex: Int64 = 0
    private nonisolated(unsafe) var bytesWindowCount: Int = 0
    private let bytesLock = NSLock()
    private nonisolated(unsafe) var mutedAtomic = false

    func updateLatestFrame(_ image: UIImage?) {
        guard let cg = image?.cgImage else { return }
        frameLock.lock()
        latestCGImage = cg
        frameLock.unlock()
    }

    func toggleMute() {
        isMuted.toggle()
        mutedAtomic = isMuted
    }

    func start(serverURL: String, streamKey: String, bitrateKbps: Int, initialFrame: UIImage?) async {
        guard !isConnecting && !isLive else { return }
        errorMessage = nil
        isConnecting = true
        statusMessage = "Conectando ao YouTube Live..."
        elapsedSeconds = 0
        currentBitrateKbps = 0
        framesSent = 0
        videoSentHeader = false
        audioSentHeader = false
        mutedAtomic = isMuted
        updateLatestFrame(initialFrame)

        onLog?("YouTube Live: conectando em \(serverURL)...")

        do {
            // 1. Connect RTMP/RTMPS and authenticate publish
            let client = RTMPClient()
            client.onBytesSent = { [weak self] count in
                guard let self else { return }
                self.bytesLock.lock()
                self.bytesWindowCount += count
                self.bytesLock.unlock()
            }
            client.onError = { [weak self] msg in
                Task { @MainActor [weak self] in
                    guard let self, self.isLive || self.isConnecting else { return }
                    self.errorMessage = msg
                    self.onLog?("YouTube Live erro: \(msg)")
                    self.stop()
                }
            }
            self.rtmpClient = client

            try await client.connectAndPublish(
                serverURL: serverURL,
                streamKey: streamKey,
                width: videoWidth,
                height: videoHeight,
                bitrateKbps: bitrateKbps
            )

            // 2. Setup hardware H.264 VideoToolbox encoder
            try setupVideoEncoder(bitrateKbps: bitrateKbps)

            // 3. Setup AAC audio (real mic if permitted, silent AAC fallback so YouTube always stays green!)
            await setupAudioPipeline()

            streamStartMachTime = CFAbsoluteTimeGetCurrent()
            frameIndex = 0
            isConnecting = false
            isLive = true
            statusMessage = "AO VIVO no YouTube"
            onLog?("YouTube Live: transmissão iniciada (720p @ 30fps, \(bitrateKbps) kbps)")

            startVideoPacer()
            startStatsTimer()
        } catch {
            isConnecting = false
            isLive = false
            errorMessage = error.localizedDescription
            statusMessage = "Falha ao iniciar"
            onLog?("YouTube Live falhou: \(error.localizedDescription)")
            teardownPipelines()
        }
    }

    func stop() {
        let wasActive = isLive || isConnecting
        isConnecting = false
        isLive = false
        currentBitrateKbps = 0
        statusMessage = "Transmissão encerrada"
        teardownPipelines()
        if wasActive {
            onLog?("YouTube Live: transmissão encerrada (\(formattedElapsed))")
        }
    }

    var formattedElapsed: String {
        let h = elapsedSeconds / 3600
        let m = (elapsedSeconds % 3600) / 60
        let s = elapsedSeconds % 60
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func teardownPipelines() {
        statsTimer?.cancel()
        statsTimer = nil

        frameTimer?.cancel()
        frameTimer = nil

        silentAudioTimer?.cancel()
        silentAudioTimer = nil

        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        audioConverter = nil

        if let session = compressionSession {
            VTCompressionSessionInvalidate(session)
            compressionSession = nil
        }
        pixelBufferPool = nil

        rtmpClient?.close()
        rtmpClient = nil
    }

    // MARK: - VideoToolbox H.264 Encoder (1280x720 @ 30fps)

    private func setupVideoEncoder(bitrateKbps: Int) throws {
        var session: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { outputCallbackRefCon, _, status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let refCon = outputCallbackRefCon else { return }
            let streamer = Unmanaged<YouTubeLiveStreamer>.fromOpaque(refCon).takeUnretainedValue()
            streamer.handleEncodedVideoSample(sampleBuffer)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(videoWidth),
            height: Int32(videoHeight),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: videoWidth,
                kCVPixelBufferHeightKey as String: videoHeight
            ] as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: selfPtr,
            compressionSessionOut: &session
        )

        guard status == noErr, let session else {
            throw NSError(domain: "VideoToolbox", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Erro ao criar encoder H.264 (código \(status))."
            ])
        }

        let bps = bitrateKbps * 1000
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 60))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: 30))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bps))
        let byteLimit = Int(Double(bps) / 8.0 * 1.25)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [byteLimit, 1] as CFArray)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.compressionSession = session

        var pool: CVPixelBufferPool?
        let poolAttrs: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 4
        ]
        let pbAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: videoWidth,
            kCVPixelBufferHeightKey as String: videoHeight,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, pbAttrs as CFDictionary, &pool)
        self.pixelBufferPool = pool
    }

    private func startVideoPacer() {
        let timer = DispatchSource.makeTimerSource(queue: encodeQueue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.encodeOneVideoFrame()
        }
        timer.resume()
        self.frameTimer = timer
    }

    private nonisolated func encodeOneVideoFrame() {
        frameLock.lock()
        let img = latestCGImage
        frameLock.unlock()

        guard let session = compressionSession, let pool = pixelBufferPool else { return }

        var pbOpt: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOpt) == kCVReturnSuccess,
              let pb = pbOpt else { return }

        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            if let ctx = CGContext(
                data: base,
                width: videoWidth,
                height: videoHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: videoWidth, height: videoHeight))
                if let img {
                    let srcW = CGFloat(img.width)
                    let srcH = CGFloat(img.height)
                    let dstW = CGFloat(videoWidth)
                    let dstH = CGFloat(videoHeight)
                    let scale = min(dstW / max(1, srcW), dstH / max(1, srcH))
                    let drawW = srcW * scale
                    let drawH = srcH * scale
                    let drawRect = CGRect(x: (dstW - drawW) / 2.0, y: (dstH - drawH) / 2.0, width: drawW, height: drawH)
                    ctx.interpolationQuality = .medium
                    ctx.draw(img, in: drawRect)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        let pts = CMTime(value: frameIndex, timescale: 30)
        let duration = CMTime(value: 1, timescale: 30)
        frameIndex += 1

        var frameProps: CFDictionary? = nil
        if frameIndex == 1 {
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
        }
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pb,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: frameProps,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    private nonisolated func handleEncodedVideoSample(_ sampleBuffer: CMSampleBuffer) {
        guard let client = rtmpClient else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        let elapsedMs = UInt32(max(0, (CFAbsoluteTimeGetCurrent() - streamStartMachTime) * 1000.0))

        // Send AVC Sequence Header (SPS + PPS) before the first keyframe
        if isKeyframe && !videoSentHeader {
            if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
                var spsPtr: UnsafePointer<UInt8>?
                var spsLen = 0
                var ppsPtr: UnsafePointer<UInt8>?
                var ppsLen = 0
                let s1 = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPtr, parameterSetSizeOut: &spsLen, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                )
                let s2 = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPtr, parameterSetSizeOut: &ppsLen, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                )
                if s1 == noErr, s2 == noErr, let spsPtr, let ppsPtr, spsLen >= 4, ppsLen >= 1 {
                    let sps = Data(bytes: spsPtr, count: spsLen)
                    let pps = Data(bytes: ppsPtr, count: ppsLen)
                    var flv = Data([
                        0x17, 0x00, 0x00, 0x00, 0x00, // keyframe AVC seq header, cts=0
                        0x01, sps[1], sps[2], sps[3], 0xFF, 0xE1,
                        UInt8((sps.count >> 8) & 0xFF), UInt8(sps.count & 0xFF)
                    ])
                    flv.append(sps)
                    flv.append(contentsOf: [0x01, UInt8((pps.count >> 8) & 0xFF), UInt8(pps.count & 0xFF)])
                    flv.append(pps)
                    client.sendVideoPacket(timestampMs: 0, flvPayload: flv)
                    videoSentHeader = true
                }
            }
        }

        guard videoSentHeader else { return }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLen = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
              let dataPtr, totalLen > 0 else { return }

        var flv = Data(capacity: totalLen + 5)
        flv.append(isKeyframe ? 0x17 : 0x27)
        flv.append(0x01) // AVC NALU
        flv.append(contentsOf: [0x00, 0x00, 0x00]) // CTS = 0 (no B-frames)
        flv.append(UnsafeBufferPointer(start: UnsafeRawPointer(dataPtr).assumingMemoryBound(to: UInt8.self), count: totalLen))
        client.sendVideoPacket(timestampMs: elapsedMs, flvPayload: flv)
    }

    // MARK: - AAC Audio Pipeline (Live Mic or Silent AAC Fallback)

    private func setupAudioPipeline() async {
        // Always send AAC AudioSpecificConfig: AAC-LC (2), 44100 Hz (4), Stereo (2) -> 0x12 0x10
        // Byte0 = (2 << 3) | (4 >> 1) = 0x12; Byte1 = ((4 & 1) << 7) | (2 << 3) = 0x10
        sendAudioSequenceHeader()

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            onLog?("YouTube Live: microfone sem permissão — enviando faixa de áudio silenciosa.")
            startSilentAACFallback()
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .videoRecording,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers]
            )
            try session.setPreferredSampleRate(44100)
            try session.setActive(true)

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let hwFormat = inputNode.outputFormat(forBus: 0)
            guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
                startSilentAACFallback()
                return
            }

            var aacDesc = AudioStreamBasicDescription(
                mSampleRate: 44100,
                mFormatID: kAudioFormatMPEG4AAC,
                mFormatFlags: 0,
                mBytesPerPacket: 0,
                mFramesPerPacket: 1024,
                mBytesPerFrame: 0,
                mChannelsPerFrame: 2,
                mBitsPerChannel: 0,
                mReserved: 0
            )
            guard let targetFormat = AVAudioFormat(streamDescription: &aacDesc),
                  let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
                startSilentAACFallback()
                return
            }
            converter.bitRate = 128_000
            self.audioTargetFormat = targetFormat
            self.audioConverter = converter
            self.audioEngine = engine

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
                self?.processCapturedAudio(buffer)
            }
            engine.prepare()
            try engine.start()
            onLog?("YouTube Live: microfone ativo (AAC 44.1kHz 128kbps)")
        } catch {
            onLog?("YouTube Live: áudio do microfone indisponível (\(error.localizedDescription)) — usando silêncio.")
            startSilentAACFallback()
        }
    }

    private func sendAudioSequenceHeader() {
        guard !audioSentHeader, let client = rtmpClient else { return }
        // FLV SoundFormat=10(AAC), Rate=3(44kHz), Size=1(16bit), Type=1(Stereo) => 0xAF, PacketType=0x00
        let flv = Data([0xAF, 0x00, 0x12, 0x10])
        client.sendAudioPacket(timestampMs: 0, flvPayload: flv)
        audioSentHeader = true
    }

    private nonisolated func processCapturedAudio(_ pcmBuffer: AVAudioPCMBuffer) {
        guard let converter = audioConverter, let targetFormat = audioTargetFormat, let client = rtmpClient else { return }

        if mutedAtomic, let floatData = pcmBuffer.floatChannelData {
            let channels = Int(pcmBuffer.format.channelCount)
            let frames = Int(pcmBuffer.frameLength)
            for c in 0..<channels {
                memset(floatData[c], 0, frames * MemoryLayout<Float>.size)
            }
        }

        var provided = false
        while true {
            let compressed = AVAudioCompressedBuffer(format: targetFormat, packetCapacity: 1, maximumPacketSize: 1024)
            var convError: NSError?
            let status = converter.convert(to: compressed, error: &convError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return pcmBuffer
            }

            guard (status == .haveData || status == .inputRanDry), compressed.byteLength > 0 else { break }
            let rawAAC = Data(bytes: compressed.data, count: Int(compressed.byteLength))
            var flv = Data(capacity: rawAAC.count + 2)
            flv.append(contentsOf: [0xAF, 0x01])
            flv.append(rawAAC)
            let elapsedMs = UInt32(max(0, (CFAbsoluteTimeGetCurrent() - streamStartMachTime) * 1000.0))
            client.sendAudioPacket(timestampMs: elapsedMs, flvPayload: flv)
            if status != .haveData { break }
        }
    }

    private func startSilentAACFallback() {
        // Minimal valid silent AAC-LC stereo 44.1kHz frame (6 bytes)
        let silentAAC = Data([0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C])
        let timer = DispatchSource.makeTimerSource(queue: encodeQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(23))
        timer.setEventHandler { [weak self] in
            guard let self, let client = self.rtmpClient else { return }
            var flv = Data([0xAF, 0x01])
            flv.append(silentAAC)
            let elapsedMs = UInt32(max(0, (CFAbsoluteTimeGetCurrent() - self.streamStartMachTime) * 1000.0))
            client.sendAudioPacket(timestampMs: elapsedMs, flvPayload: flv)
        }
        timer.resume()
        self.silentAudioTimer = timer
    }

    private func startStatsTimer() {
        statsTimer?.cancel()
        statsTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isLive else { break }
                self.elapsedSeconds += 1
                self.bytesLock.lock()
                let bytes = self.bytesWindowCount
                self.bytesWindowCount = 0
                self.bytesLock.unlock()
                self.currentBitrateKbps = (bytes * 8) / 1000
                self.framesSent = Int(self.frameIndex)
            }
        }
    }
}
