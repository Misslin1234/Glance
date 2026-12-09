import Compression
import Darwin
import Foundation

extension LocalDictionary {
    struct SQLiteError: Error {}

    struct RawRow {
        let word: String
        let phonetic: String
        let definition: String
        let translation: String
        let collins: Int
        let oxford: Int
        let tag: String
        let exchange: String
    }

    final class CompressedCoreDictionary {
        private struct BlockMeta {
            let firstKey: [UInt8]
            let offset: Int64
            let compressedLen: Int
            let uncompressedLen: Int
        }

        static let magic: [UInt8] = [0x47, 0x44, 0x43, 0x31]
        private var fd: Int32
        let entryCount: Int
        private let dataStart: Int64
        private let blocks: [BlockMeta]

        private static let maxBlockBytes = 4 * 1024 * 1024

        init?(path: String) {
            let descriptor = Darwin.open(path, O_RDONLY)
            guard descriptor >= 0 else { return nil }
            var statBuf = stat()
            guard Darwin.fstat(descriptor, &statBuf) == 0, statBuf.st_size >= 16 else {
                Darwin.close(descriptor)
                return nil
            }
            let fileSize = Int64(statBuf.st_size)
            var header = [UInt8](repeating: 0, count: 16)
            guard Self.readExact(fd: descriptor, offset: 0, buffer: &header),
                  header.starts(with: Self.magic) else {
                Darwin.close(descriptor)
                return nil
            }
            let entryCount = Int(Self.readUInt32(header, at: 4))
            let blockCount = Int(Self.readUInt32(header, at: 8))
            let indexByteLen = Int(Self.readUInt32(header, at: 12))
            let dataStartOffset = Int64(16) + Int64(indexByteLen)
            guard blockCount > 0,
                  indexByteLen > 0,
                  indexByteLen < 16 * 1024 * 1024,
                  blockCount <= indexByteLen / 14,
                  dataStartOffset <= fileSize else {
                Darwin.close(descriptor)
                return nil
            }
            var indexData = [UInt8](repeating: 0, count: indexByteLen)
            guard Self.readExact(fd: descriptor, offset: 16, buffer: &indexData) else {
                Darwin.close(descriptor)
                return nil
            }
            var parsed: [BlockMeta] = []
            parsed.reserveCapacity(blockCount)
            var cursor = 0
            for _ in 0..<blockCount {
                guard cursor + 2 <= indexData.count else { Darwin.close(descriptor); return nil }
                let keyLen = Int(UInt16(indexData[cursor]) | (UInt16(indexData[cursor + 1]) << 8))
                cursor += 2
                guard keyLen > 0, cursor + keyLen + 12 <= indexData.count else { Darwin.close(descriptor); return nil }
                let key = Array(indexData[cursor..<(cursor + keyLen)])
                cursor += keyLen
                let offset = Int64(Self.readUInt32(indexData, at: cursor))
                let compressedLen = Int(Self.readUInt32(indexData, at: cursor + 4))
                let uncompressedLen = Int(Self.readUInt32(indexData, at: cursor + 8))
                cursor += 12
                guard compressedLen > 0, compressedLen <= Self.maxBlockBytes,
                      uncompressedLen > 0, uncompressedLen <= Self.maxBlockBytes,
                      offset >= 0,
                      dataStartOffset <= fileSize - offset,
                      Int64(compressedLen) <= fileSize - dataStartOffset - offset else {
                    Darwin.close(descriptor)
                    return nil
                }
                if let previousKey = parsed.last?.firstKey, key.lexicographicallyPrecedes(previousKey) {
                    Darwin.close(descriptor)
                    return nil
                }
                parsed.append(BlockMeta(
                    firstKey: key, offset: offset,
                    compressedLen: compressedLen, uncompressedLen: uncompressedLen
                ))
            }
            guard cursor == indexData.count else {
                Darwin.close(descriptor)
                return nil
            }
            self.fd = descriptor
            self.entryCount = entryCount
            self.dataStart = dataStartOffset
            self.blocks = parsed
        }

        deinit { close() }

        func close() {
            if fd >= 0 {
                Darwin.close(fd)
                fd = -1
            }
        }

        func fetchRow(for word: String) throws -> RawRow? {
            guard fd >= 0, !blocks.isEmpty else { throw SQLiteError() }
            let target = Array(word.lowercased().utf8)
            var low = 0
            var high = blocks.count - 1
            var candidate = -1
            while low <= high {
                let mid = low + (high - low) / 2
                if target.lexicographicallyPrecedes(blocks[mid].firstKey) {
                    high = mid - 1
                } else {
                    candidate = mid
                    low = mid + 1
                }
            }
            guard candidate >= 0 else { return nil }
            let block = blocks[candidate]
            guard block.compressedLen > 0, block.uncompressedLen > 0 else { throw SQLiteError() }
            var compressed = [UInt8](repeating: 0, count: block.compressedLen)
            guard Self.readExact(fd: fd, offset: dataStart + block.offset, buffer: &compressed) else {
                throw SQLiteError()
            }
            var raw = [UInt8](repeating: 0, count: block.uncompressedLen)
            let decodedCount = raw.withUnsafeMutableBufferPointer { dst in
                compressed.withUnsafeBufferPointer { src in
                    guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase, block.uncompressedLen,
                        srcBase, block.compressedLen,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            guard decodedCount == block.uncompressedLen else { throw SQLiteError() }

            var recordStart = 0
            while recordStart <= raw.count {
                var recordEnd = recordStart
                while recordEnd < raw.count && raw[recordEnd] != 0x1E { recordEnd += 1 }
                var firstSep = recordStart
                while firstSep < recordEnd && raw[firstSep] != 0x1F { firstSep += 1 }
                if Self.equalsCaseInsensitiveASCII(raw[recordStart..<firstSep], lowerTarget: target) {
                    return Self.parseRecord(raw[recordStart..<recordEnd])
                }
                recordStart = recordEnd + 1
            }
            return nil
        }

        private static func equalsCaseInsensitiveASCII(_ slice: ArraySlice<UInt8>, lowerTarget: [UInt8]) -> Bool {
            guard slice.count == lowerTarget.count else { return false }
            var idx = slice.startIndex
            for byte in lowerTarget {
                var ch = slice[idx]
                if ch >= 65 && ch <= 90 { ch &+= 32 }
                if ch != byte { return false }
                idx += 1
            }
            return true
        }

        private static func parseRecord(_ slice: ArraySlice<UInt8>) -> RawRow? {
            let text = String(decoding: slice, as: UTF8.self)
            let fields = text.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            guard fields.count == 8 else { return nil }
            return RawRow(
                word: String(fields[0]),
                phonetic: String(fields[1]),
                definition: String(fields[2]),
                translation: String(fields[3]),
                collins: Int(fields[4]) ?? 0,
                oxford: Int(fields[5]) ?? 0,
                tag: String(fields[6]),
                exchange: String(fields[7])
            )
        }

        private static func readExact(fd: Int32, offset: Int64, buffer: inout [UInt8]) -> Bool {
            var remaining = buffer.count
            var currentOffset = offset
            var writePos = 0
            return buffer.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return false }
                while remaining > 0 {
                    let n = Darwin.pread(fd, base.advanced(by: writePos), remaining, currentOffset)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    if n == 0 { return false }
                    remaining -= n
                    writePos += n
                    currentOffset += Int64(n)
                }
                return true
            }
        }

        private static func readUInt32(_ bytes: [UInt8], at i: Int) -> UInt32 {
            UInt32(bytes[i])
                | (UInt32(bytes[i + 1]) << 8)
                | (UInt32(bytes[i + 2]) << 16)
                | (UInt32(bytes[i + 3]) << 24)
        }
    }
}
