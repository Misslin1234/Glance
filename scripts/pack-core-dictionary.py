#!/usr/bin/env python3
"""Pack Glance's core ECDICT SQLite database into a block-compressed GDictV1 (.gdict) file.

Format (little-endian):
  Header (16 bytes):
    magic:           4B   b"GDC1"
    entry_count:     u32  total entries
    block_count:     u32  number of compressed blocks
    index_byte_len:  u32  size in bytes of the index table immediately following header

  Index table (block_count entries, sorted by lowercase UTF-8 first_key):
    key_len:         u16
    first_key:       key_len bytes (UTF-8 lowercased headword of first entry in block)
    offset:          u32  byte offset from start of block data section
    compressed_len:  u32  raw-deflate (COMPRESSION_ZLIB) payload length
    uncompressed_len:u32  uncompressed block payload length

  Block data:
    Concatenated raw-deflate blocks (wbits=-15, compatible with Apple Compression COMPRESSION_ZLIB).
    Each decompressed block contains records separated by 0x1E (RS).
    Each record contains 8 UTF-8 fields separated by 0x1F (US):
      word, phonetic, definition, translation, collins, oxford, tag, exchange.

Usage:
    python3 scripts/pack-core-dictionary.py Glance/Resources/ecdict-core.sqlite Glance/Resources/ecdict-core.gdict
"""

from __future__ import annotations

import sqlite3
import struct
import sys
import zlib
from pathlib import Path

MAGIC = b"GDC1"
BLOCK_SIZE = 256
FIELD_SEP = "\x1f"
RECORD_SEP = b"\x1e"


def compress_raw_deflate(payload: bytes) -> bytes:
    compressor = zlib.compressobj(level=9, method=zlib.DEFLATED, wbits=-15)
    return compressor.compress(payload) + compressor.flush()


def decompress_raw_deflate(payload: bytes) -> bytes:
    return zlib.decompress(payload, wbits=-15)


def pack(sqlite_path: Path, output_path: Path) -> None:
    conn = sqlite3.connect(str(sqlite_path))
    try:
        rows = conn.execute(
            """
            SELECT word, COALESCE(phonetic, ''), COALESCE(definition, ''), COALESCE(translation, ''),
                   COALESCE(collins, 0), COALESCE(oxford, 0), COALESCE(tag, ''), COALESCE(exchange, '')
            FROM stardict
            """
        ).fetchall()
    finally:
        conn.close()

    rows.sort(key=lambda r: r[0].lower().encode("utf-8"))

    index_chunks: list[bytes] = []
    block_chunks: list[bytes] = []
    offset = 0

    for start in range(0, len(rows), BLOCK_SIZE):
        chunk = rows[start : start + BLOCK_SIZE]
        serialized_records = []
        for word, phonetic, definition, translation, collins, oxford, tag, exchange in chunk:
            fields = (
                word,
                phonetic,
                definition,
                translation,
                str(collins) if collins else "",
                str(oxford) if oxford else "",
                tag,
                exchange,
            )
            record = FIELD_SEP.join(fields)
            if "\x1e" in record:
                raise ValueError(f"Unexpected record separator in {word!r}")
            serialized_records.append(record.encode("utf-8"))

        raw_block = RECORD_SEP.join(serialized_records)
        compressed = compress_raw_deflate(raw_block)
        if decompress_raw_deflate(compressed) != raw_block:
            raise RuntimeError(f"Round-trip verification failed at block {start // BLOCK_SIZE}")

        first_key = chunk[0][0].lower().encode("utf-8")
        index_chunks.append(
            struct.pack("<H", len(first_key))
            + first_key
            + struct.pack("<III", offset, len(compressed), len(raw_block))
        )
        block_chunks.append(compressed)
        offset += len(compressed)

    index_bytes = b"".join(index_chunks)
    header = struct.pack("<4sIII", MAGIC, len(rows), len(block_chunks), len(index_bytes))
    tmp_path = output_path.with_name(f".{output_path.name}.tmp")
    tmp_path.write_bytes(header + index_bytes + b"".join(block_chunks))
    tmp_path.replace(output_path)

    src_mb = sqlite_path.stat().st_size / (1024 * 1024)
    dst_mb = output_path.stat().st_size / (1024 * 1024)
    print(
        f"Packed {len(rows)} entries into {len(block_chunks)} blocks "
        f"(index {len(index_bytes)/1024:.1f} KB): {src_mb:.2f} MB -> {dst_mb:.2f} MB "
        f"({(dst_mb - src_mb) / src_mb * 100:.1f}%)"
    )


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: pack-core-dictionary.py <input.sqlite> <output.gdict>", file=sys.stderr)
        return 1
    pack(Path(sys.argv[1]), Path(sys.argv[2]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
