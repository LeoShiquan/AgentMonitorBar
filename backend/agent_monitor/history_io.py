"""Bounded readers for read-only JSONL history. No persistent body index."""
import base64
import datetime as dt
import hashlib
import json
from pathlib import Path
import re

MAX_RECORD_BYTES = 1024 * 1024
PAGE_SCAN_BYTES = 2 * 1024 * 1024
PAGE_ITEMS = 50
PREVIEW_BYTES = 4096
DETAIL_BYTES = 16 * 1024


def clipped(text, limit):
    data = str(text).encode("utf-8")
    return data[:limit].decode("utf-8", errors="ignore")


def signature(path):
    stat = Path(path).stat()
    return (stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)


class JsonlTail:
    """Read bounded batches; leave incomplete small lines on disk, skip huge lines."""

    def __init__(self, path):
        self.path = Path(path)
        self.offset = 0
        self.identity = None
        self.pending = b""
        self.dropping = False
        self.skipped = 0
        self.last_stat = None

    def read(self):
        stamp = signature(self.path)
        identity = stamp[:2]
        reset = self.identity is not None and (
            identity != self.identity
            or stamp[2] < self.offset
            or (
                self.last_stat
                and stamp[2] == self.last_stat[2]
                and stamp[3:] != self.last_stat[3:]
            )
        )
        if reset:
            self.offset = 0
            self.dropping = False
            self.skipped = 0
        self.identity, self.last_stat = identity, stamp
        records = []
        consumed = 0
        with self.path.open("rb") as stream:
            stream.seek(self.offset)
            while len(records) < 64 and consumed < 512 * 1024:
                start = stream.tell()
                line = stream.readline(MAX_RECORD_BYTES + 1)
                if not line:
                    break
                consumed += len(line)
                if self.dropping:
                    self.offset = stream.tell()
                    self.dropping = not line.endswith(b"\n")
                    continue
                if len(line) > MAX_RECORD_BYTES:
                    self.skipped += 1
                    self.dropping = not line.endswith(b"\n")
                    self.offset = stream.tell()
                    continue
                if not line.endswith(b"\n"):
                    self.offset = start
                    break
                self.offset = stream.tell()
                try:
                    record = json.loads(line)
                    if isinstance(record, dict):
                        records.append(record)
                except (ValueError, UnicodeDecodeError, RecursionError):
                    continue
        return records, reset


def file_token(path):
    stamp = signature(path)
    with Path(path).open("rb") as stream:
        first = stream.readline(4096)
    return "%s:%s:%s" % (stamp[0], stamp[1], hashlib.sha256(first).hexdigest()[:16])


def encode_cursor(path, offset, floor):
    return (
        base64.urlsafe_b64encode(
            json.dumps([file_token(path), offset, floor]).encode()
        )
        .decode()
        .rstrip("=")
    )


def decode_cursor(path, cursor):
    try:
        if len(cursor) > 512:
            raise ValueError()
        token, offset, floor = json.loads(
            base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4))
        )
        if (
            token != file_token(path)
            or type(offset) is not int
            or type(floor) is not int
            or not 0 <= offset <= floor <= Path(path).stat().st_size
        ):
            raise ValueError()
        return offset, floor
    except (ValueError, TypeError, OSError, UnicodeError) as exc:
        raise ValueError("记录已变化，请返回最新内容。") from exc


def reverse_window(path, end=None):
    """Return complete lines newest first, bounded by a single 2 MiB window."""
    size = Path(path).stat().st_size
    end = size if end is None else min(end, size)
    start = max(0, end - PAGE_SCAN_BYTES)
    with Path(path).open("rb") as stream:
        stream.seek(max(0, start - 1))
        prefix = stream.read(1) if start else b"\n"
        raw = stream.read(end - start)
    skipped = False
    if start and prefix != b"\n":
        cut = raw.find(b"\n")
        if cut < 0:
            return [], start, True
        start += cut + 1
        raw = raw[cut + 1 :]
    cut = raw.rfind(b"\n")
    if cut < 0:
        return [], max(0, end - PAGE_SCAN_BYTES), bool(raw)
    raw = raw[: cut + 1]

    def records():
        position = len(raw)
        while position:
            previous = raw.rfind(b"\n", 0, position - 1) + 1
            line = (
                raw[previous:position]
                if position - previous <= MAX_RECORD_BYTES
                else None
            )
            yield start + previous, line
            position = previous

    return records(), start, skipped


def record_at(path, offset):
    if type(offset) is not int or offset < 0:
        raise ValueError("无效记录位置。")
    with Path(path).open("rb") as stream:
        if offset:
            stream.seek(offset - 1)
            if stream.read(1) != b"\n":
                raise ValueError("无效记录位置。")
        stream.seek(offset)
        line = stream.readline(MAX_RECORD_BYTES + 1)
    if len(line) > MAX_RECORD_BYTES or not line.endswith(b"\n"):
        raise ValueError("该记录过大或尚未写完，暂时无法展开。")
    try:
        record = json.loads(line)
        if not isinstance(record, dict):
            raise ValueError()
        return record
    except (ValueError, UnicodeError, RecursionError) as exc:
        raise ValueError("无法读取该记录。") from exc


def timestamp(value):
    if isinstance(value, (int, float)):
        return value / 1000 if value > 100000000000 else value
    try:
        return dt.datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp()
    except (ValueError, TypeError):
        return 0


def text_content(content):
    if isinstance(content, str):
        return content
    result = []
    for part in content or []:
        if not isinstance(part, dict):
            continue
        part_type = str(part.get("type", "")).lower()
        if part_type in ("text", "input_text", "output_text"):
            result.append(part.get("text", ""))
        elif "image" in part_type:
            result.append("[图片附件]")
    return "\n".join(result)


def extract_agy_user_text(raw):
    if not isinstance(raw, str):
        return ""
    match = re.search(r"<USER_REQUEST>\s*([\s\S]*?)\s*</USER_REQUEST>", raw)
    if match:
        return match.group(1).strip()
    sys_match = re.search(
        r"<SYSTEM_MESSAGE>[\s\S]*?\bcontent=([\s\S]*?)\s*</SYSTEM_MESSAGE>", raw
    )
    if sys_match:
        return sys_match.group(1).strip()
    cleaned = re.sub(
        r"<(ADDITIONAL_METADATA|USER_SETTINGS_CHANGE|CONTEXT_SUMMARY|SYSTEM_MESSAGE)>[\s\S]*?</\1>",
        "",
        raw,
    )
    return cleaned.strip()


def extract_project_cwd(raw_str):
    if not raw_str:
        return ""
    for m in re.finditer(r"(/(?:Users|Volumes|home)/[a-zA-Z0-9_\u4e00-\u9fa5/.-]+)", str(raw_str)):
        candidate = Path(m.group(1))
        parts = candidate.parts
        for marker in ("projects", "project", "workspace", "workspaces", "repos", "code", "dev"):
            if marker in parts:
                idx = parts.index(marker)
                if len(parts) >= idx + 2:
                    return str(Path(*parts[: idx + 2]))
    return ""


def conversation_title(prompt):
    cleaned = extract_agy_user_text(prompt) if "<USER_REQUEST>" in str(prompt) else str(prompt)
    for line in cleaned.splitlines():
        if re.match(r"^#{1,3}\s*你的任务", line.strip()):
            return re.sub(r"^#+\s*你的", "", line.strip())[:90]
    first = next((ln.strip() for ln in cleaned.splitlines() if ln.strip()), "")
    return re.sub(r"^#+\s*", "", first)[:90]
