#!/usr/bin/env python3
"""Build Glance's bundled core ECDICT SQLite database (ecdict-core.sqlite).

Usage:
    python3 scripts/build-core-dictionary.py /path/to/ecdict.csv Glance/Resources/ecdict-core.sqlite
"""

from __future__ import annotations

import csv
import re
import sqlite3
import sys
from pathlib import Path

SINGLE_WORD_RE = re.compile(r"^[A-Za-z][A-Za-z'-]*$")
PHRASE_RE = re.compile(r"^[A-Za-z][A-Za-z' -]*[A-Za-z]$")
INFLECTION_CODES = ("p", "d", "i", "3", "r", "t", "s")

WORD_FREQ_LIMIT = 26000
PHRASE_FREQ_LIMIT = 20000
TOP_PHRASE_TOKEN_FREQ_LIMIT = 550


def parse_int(value: str) -> int:
    try:
        return int(value.strip())
    except (ValueError, AttributeError):
        return 0


def unescape_multiline(text: str) -> str:
    if not text:
        return ""
    return text.replace("\\r\\n", "\n").replace("\\n", "\n").replace("\\r", "\n").strip()


def parse_exchange(exchange: str) -> dict[str, str]:
    result: dict[str, str] = {}
    if not exchange:
        return result
    for part in exchange.split("/"):
        if ":" not in part:
            continue
        key, val = part.split(":", 1)
        key = key.strip()
        val = val.strip()
        if key and val:
            result[key] = val
    return result


def is_selected_headword(row: dict[str, str], top_words: set[str] | None = None) -> bool:
    word = (row.get("word") or "").strip()
    translation = (row.get("translation") or "").strip()
    if not word or not translation or len(word) > 32:
        return False

    collins = parse_int(row.get("collins", "0"))
    oxford = parse_int(row.get("oxford", "0"))
    tag = (row.get("tag") or "").strip()
    bnc = parse_int(row.get("bnc", "0"))
    frq = parse_int(row.get("frq", "0"))
    definition = (row.get("definition") or "").strip()
    phonetic = (row.get("phonetic") or "").strip()

    if SINGLE_WORD_RE.match(word):
        return (
            oxford > 0
            or collins > 0
            or bool(tag)
            or (0 < bnc <= WORD_FREQ_LIMIT)
            or (0 < frq <= WORD_FREQ_LIMIT)
        )

    if " " in word and PHRASE_RE.match(word):
        tokens = word.split()
        if 2 <= len(tokens) <= 4:
            return (
                oxford > 0
                or collins > 0
                or bool(tag)
                or bool(definition)
                or bool(phonetic)
                or (0 < bnc <= PHRASE_FREQ_LIMIT)
                or (0 < frq <= PHRASE_FREQ_LIMIT)
                or (
                    top_words is not None
                    and 2 <= len(tokens) <= 3
                    and word.islower()
                    and len(word) <= 20
                    and all(token in top_words for token in tokens)
                )
            )
    return False


ESSENTIAL_PHRASES = {
    "run out",
    "take off",
    "look up",
    "give up",
    "put off",
    "turn on",
    "turn off",
    "look after",
    "depend on",
    "in front of",
    "as well as",
    "at least",
    "for example",
    "make sense",
    "by the way",
    "care about",
    "deal with",
    "figure out",
    "find out",
    "get rid of",
    "keep up with",
    "look forward to",
    "make sure",
    "point out",
    "set up",
    "show up",
    "take care of",
    "work out",
    "break down",
    "bring up",
    "call off",
    "carry on",
    "carry out",
    "catch up",
    "come across",
    "come up with",
    "cut down",
    "end up",
    "fall apart",
    "fill in",
    "get along",
    "get over",
    "give in",
    "go on",
    "grow up",
    "hand in",
    "hang on",
    "hold on",
    "keep on",
    "let down",
    "look into",
    "Look out",
    "make up",
    "pass away",
    "pick up",
    "put on",
    "put up with",
    "run into",
    "set off",
    "slow down",
    "stand out",
    "take over",
    "take place",
    "think over",
    "turn down",
    "turn out",
    "turn up",
    "wake up",
    "watch out",
}


def build_database(csv_path: Path, sqlite_path: Path) -> None:
    selected_rows: dict[str, tuple[str, str, str, str, int, int, str, str]] = {}
    all_csv_rows: dict[str, dict[str, str]] = {}
    raw_rows: list[dict[str, str]] = []
    top_words: set[str] = set()

    essential_lower = {p.lower() for p in ESSENTIAL_PHRASES}

    with csv_path.open("r", encoding="utf-8", newline="") as handle:
        reader = csv.DictReader(handle)
        for row in reader:
            word = (row.get("word") or "").strip()
            if not word:
                continue
            raw_rows.append(row)
            if SINGLE_WORD_RE.match(word) and word.islower():
                bnc = parse_int(row.get("bnc", "0"))
                frq = parse_int(row.get("frq", "0"))
                if (0 < bnc <= TOP_PHRASE_TOKEN_FREQ_LIMIT) or (0 < frq <= TOP_PHRASE_TOKEN_FREQ_LIMIT):
                    top_words.add(word)

    for row in raw_rows:
        word = (row.get("word") or "").strip()
        lower = word.lower()
        if is_selected_headword(row, top_words) or lower in essential_lower:
            selected_rows[lower] = (
                word,
                (row.get("phonetic") or "").strip(),
                unescape_multiline(row.get("definition") or ""),
                unescape_multiline(row.get("translation") or ""),
                parse_int(row.get("collins", "0")),
                parse_int(row.get("oxford", "0")),
                (row.get("tag") or "").strip(),
                (row.get("exchange") or "").strip(),
            )
        elif SINGLE_WORD_RE.match(word) and len(word) <= 32:
            ex = (row.get("exchange") or "").strip()
            if "0:" in ex:
                all_csv_rows[lower] = row

    base_headwords = {lower: entry[0] for lower, entry in selected_rows.items()}

    # Add inflection rows declared on selected headwords or pointing via 0:<lemma> to selected headwords
    derived_inflections: dict[str, tuple[str, list[str]]] = {}
    for lower, entry in list(selected_rows.items()):
        headword = entry[0]
        exchange_map = parse_exchange(entry[7])
        for code in INFLECTION_CODES:
            inflected = exchange_map.get(code)
            if not inflected:
                continue
            inflected_lower = inflected.lower()
            if inflected_lower == lower:
                continue
            lemma_and_codes = derived_inflections.setdefault(inflected_lower, (headword, []))
            if lemma_and_codes[0].lower() == lower and code not in lemma_and_codes[1]:
                lemma_and_codes[1].append(code)

    for inflected_lower, csv_row in all_csv_rows.items():
        if inflected_lower in derived_inflections:
            continue
        ex_map = parse_exchange((csv_row.get("exchange") or "").strip())
        lemma_raw = (ex_map.get("0") or "").strip()
        if not lemma_raw:
            continue
        lemma_lower = lemma_raw.lower()
        if lemma_lower in base_headwords and lemma_lower != inflected_lower:
            headword = base_headwords[lemma_lower]
            lemma_and_codes = derived_inflections.setdefault(inflected_lower, (headword, []))
            raw_codes = ex_map.get("1") or ""
            for code in INFLECTION_CODES:
                if code in raw_codes and code not in lemma_and_codes[1]:
                    lemma_and_codes[1].append(code)

    for inflected_lower, (lemma, codes) in derived_inflections.items():
        code_str = "".join(codes)
        existing = selected_rows.get(inflected_lower)
        if existing is not None:
            word, phonetic, definition, translation, collins, oxford, tag, exchange = existing
            ex_map = parse_exchange(exchange)
            existing_lemma = (ex_map.get("0") or "").lower()
            if (
                not existing_lemma
                or existing_lemma == inflected_lower
                or existing_lemma not in base_headwords
                or (existing_lemma == lemma.lower() and code_str and ex_map.get("1") != code_str)
            ):
                ex_parts = [
                    part for part in exchange.split("/")
                    if part and not part.startswith("0:") and not part.startswith("1:")
                ]
                suffix = f"0:{lemma}/1:{code_str}" if code_str else f"0:{lemma}"
                ex_parts.append(suffix)
                exchange = "/".join(ex_parts)
                selected_rows[inflected_lower] = (
                    word,
                    phonetic,
                    definition,
                    translation,
                    collins,
                    oxford,
                    tag,
                    exchange,
                )
            continue

        csv_row = all_csv_rows.get(inflected_lower)
        if csv_row is not None:
            word = (csv_row.get("word") or inflected_lower).strip()
            phonetic = (csv_row.get("phonetic") or "").strip()
        else:
            word = inflected_lower
            phonetic = ""

        exchange_value = f"0:{lemma}/1:{code_str}" if code_str else f"0:{lemma}"
        selected_rows[inflected_lower] = (
            word,
            phonetic,
            "",
            "",
            0,
            0,
            "",
            exchange_value,
        )

    sqlite_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = sqlite_path.with_name(f".{sqlite_path.name}.tmp")
    if tmp_path.exists():
        tmp_path.unlink()

    try:
        conn = sqlite3.connect(str(tmp_path))
        try:
            conn.execute("PRAGMA page_size = 4096;")
            conn.execute("PRAGMA journal_mode = OFF;")
            conn.execute("PRAGMA synchronous = OFF;")
            conn.execute(
                """
                CREATE TABLE stardict (
                    word TEXT PRIMARY KEY COLLATE NOCASE,
                    phonetic TEXT,
                    definition TEXT,
                    translation TEXT,
                    collins INTEGER DEFAULT 0,
                    oxford INTEGER DEFAULT 0,
                    tag TEXT,
                    exchange TEXT
                ) WITHOUT ROWID;
                """
            )
            conn.executemany(
                """
                INSERT OR REPLACE INTO stardict (
                    word, phonetic, definition, translation, collins, oxford, tag, exchange
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                selected_rows.values(),
            )
            conn.commit()
            conn.execute("VACUUM;")
        finally:
            conn.close()

        size_bytes = tmp_path.stat().st_size
        size_mb = size_bytes / (1024 * 1024)
        if size_bytes >= 10 * 1024 * 1024:
            raise RuntimeError(f"Database exceeds 10 MB limit: {size_mb:.2f} MB")
        tmp_path.replace(sqlite_path)
        print(f"Built {sqlite_path}: {len(selected_rows)} entries, {size_mb:.2f} MB ({size_bytes} bytes)")
    except BaseException:
        if tmp_path.exists():
            tmp_path.unlink()
        raise


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: build-core-dictionary.py <ecdict.csv> <output.sqlite>", file=sys.stderr)
        return 1
    csv_path = Path(sys.argv[1])
    sqlite_path = Path(sys.argv[2])
    build_database(csv_path, sqlite_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
