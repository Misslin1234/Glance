import Foundation

struct SSEEvent: Equatable, Sendable {
    var data: String
}

struct SSEParser {
    static let maxBufferedBytes = 2 * 1024 * 1024

    private let maxBufferedBytes: Int
    private var buffer: [UInt8] = []
    private var pendingData: [String] = []
    private var pendingDataBytes = 0
    private var sawCarriageReturn = false

    init(maxBufferedBytes: Int = SSEParser.maxBufferedBytes) {
        self.maxBufferedBytes = maxBufferedBytes
    }

    mutating func appendByte(_ byte: UInt8) throws -> SSEEvent? {
        if sawCarriageReturn {
            sawCarriageReturn = false
            if byte == UInt8(ascii: "\n") { return nil }
        }
        if byte == UInt8(ascii: "\r") {
            sawCarriageReturn = true
            return try processLine(consumeLine())
        }
        if byte == UInt8(ascii: "\n") {
            return try processLine(consumeLine())
        }
        buffer.append(byte)
        if buffer.count > maxBufferedBytes {
            throw LLMError(.provider("服务端流事件过大，已中止读取"))
        }
        return nil
    }

    mutating func append(contentsOf bytes: some Sequence<UInt8>) throws -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in bytes {
            if let event = try appendByte(byte) { events.append(event) }
        }
        return events
    }

    mutating func finish() throws -> [SSEEvent] {
        sawCarriageReturn = false
        var events: [SSEEvent] = []
        if !buffer.isEmpty, let event = try processLine(consumeLine()) {
            events.append(event)
        }
        if let trailing = dispatchEventIfReady() {
            events.append(trailing)
        }
        return events
    }

    private mutating func consumeLine() -> String {
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll(keepingCapacity: true)
        return line
    }

    private mutating func processLine(_ line: String) throws -> SSEEvent? {
        if line.isEmpty { return dispatchEventIfReady() }
        if line.hasPrefix(":") { return nil }
        guard let colon = line.firstIndex(of: ":"), line[..<colon] == "data" else { return nil }
        var rest = line[line.index(after: colon)...]
        if rest.hasPrefix(" ") { rest = rest.dropFirst() }
        let value = String(rest)
        pendingDataBytes += value.utf8.count + 1
        if pendingDataBytes > maxBufferedBytes {
            throw LLMError(.provider("服务端流事件过大，已中止读取"))
        }
        pendingData.append(value)
        return nil
    }

    private mutating func dispatchEventIfReady() -> SSEEvent? {
        defer {
            pendingData = []
            pendingDataBytes = 0
        }
        guard !pendingData.isEmpty else { return nil }
        return SSEEvent(data: pendingData.joined(separator: "\n"))
    }
}
