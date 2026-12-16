#!/usr/bin/env python3
"""Local viewer and explicit process control for persisted Codex & Antigravity sessions."""
from collections import OrderedDict
import hashlib
import json
from pathlib import Path
import sqlite3
import threading
import time

from . import agy_source, codex_source
from .controller import AgentController, ControlError
from .history_io import (
    DETAIL_BYTES,
    PAGE_ITEMS,
    PREVIEW_BYTES,
    JsonlTail,
    clipped,
    conversation_title,
    decode_cursor,
    encode_cursor,
    extract_agy_user_text,
    extract_project_cwd,
    record_at,
    reverse_window,
    signature,
    text_content,
    timestamp,
)
from .session_state import Conversation, SessionSummary
from .telemetry import (
    ROLE_PROFILES,
    classify_role,
    enrich_telemetry,
    short_task_title,
    summarize_task_title,
    target_badge,
)
from .viewer_http import APP_ID, ASSETS, ViewerHandler, ViewerServer

RECENT_CODEX_LIMIT = 10


class Catalogue:
    CACHE_BUDGET = 32 * 1024 * 1024
    CACHE_ENTRIES = 128

    def __init__(self, codex_home, claude_home, controller=None, agy_home=None, state_dir=None):
        self.home = Path(codex_home).expanduser().resolve()
        self.claude = codex_source.ClaudeIndex(Path(claude_home).expanduser() / "projects")
        self.agy_home = Path(agy_home).expanduser().resolve() if agy_home else None
        self.state_dir = Path(state_dir).expanduser().resolve() if state_dir else None
        self.conversations = {}
        self.settled_shared = OrderedDict()
        self.rows = {}
        self.lock = threading.RLock()
        self.error = ""
        self.synced_at = 0
        self.stop = threading.Event()
        self.controller = controller or AgentController(self.home)
        self.cache = OrderedDict()
        self.cache_bytes = 0

        # Track seen completion anchors so newly completed Codex sessions show unread badges
        # until clicked in the menu bar or monitor wall.
        self._seen_completions = {}
        self._observed_running_codex = set()
        self._initial_poll_done = False
        self._load_seen_state()

    def _seen_file(self):
        if self.state_dir is None:
            return None
        return self.state_dir / "seen_completions.json"

    def _load_seen_state(self):
        path = self._seen_file()
        if path is None or not path.is_file():
            return
        try:
            raw = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                self._seen_completions = {
                    str(k): float(v)
                    for k, v in raw.items()
                    if isinstance(v, (int, float)) and v > 0
                }
        except (OSError, ValueError):
            pass

    def _save_seen_state(self):
        path = self._seen_file()
        if path is None:
            return
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            trimmed = dict(
                sorted(self._seen_completions.items(), key=lambda kv: kv[1], reverse=True)[:512]
            )
            tmp = path.with_suffix(".tmp")
            tmp.write_text(json.dumps(trimmed, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            tmp.replace(path)
        except OSError:
            pass

    def mark_seen(self, sid, anchor=None):
        sid = str(sid or "").strip()
        if not sid:
            return False
        with self.lock:
            now_ts = time.time()
            resolved = float(anchor) if isinstance(anchor, (int, float)) and anchor > 0 else 0.0
            if sid in self.rows:
                summary = self.rows[sid][0]
                resolved = max(
                    resolved,
                    float(summary.get("db_last_modified_at") or 0),
                    float(summary.get("ended_at") or 0),
                    float(summary.get("recent_at") or 0),
                )
                summary["has_unread_completion"] = False
                summary["last_user_view_at"] = now_ts
            self._seen_completions[sid] = max(resolved, now_ts)
            self._save_seen_state()
            return True

    def agy_rows(self):
        return agy_source.agy_rows(self.agy_home)

    def database_rows(self):
        return codex_source.database_rows(self.home)

    def file_rows(self):
        yield from codex_source.file_rows(self.home)

    def _summary_for(self, sid, path):
        conv = self.conversations.get((sid, str(path)))
        if conv is None:
            conv = SessionSummary(path)
        try:
            conv.update()
        except OSError:
            conv.warning = "记录文件暂时不可读；恢复后会继续更新。"
        return conv

    def _apply_codex_unread(self, summary):
        sid = summary["id"]
        if summary.get("is_subagent"):
            return
        if summary.get("is_running"):
            self._observed_running_codex.add(sid)
            summary["has_unread_completion"] = False
            return
        if summary.get("status") != "已完成":
            summary["has_unread_completion"] = False
            return
        completion_ts = float(summary.get("ended_at") or summary.get("recent_at") or 0)
        summary["db_last_modified_at"] = completion_ts
        seen_ts = float(self._seen_completions.get(sid) or 0)
        summary["last_user_view_at"] = seen_ts
        if not self._initial_poll_done:
            # On cold start, treat Codex sessions completed within the last 10 minutes
            # as unread unless already seen.
            recent_window = (time.time() - completion_ts) <= 600 if completion_ts > 0 else False
            summary["has_unread_completion"] = bool(recent_window and completion_ts > seen_ts + 0.5)
        else:
            transitioned = sid in self._observed_running_codex
            recent_finish = completion_ts > 0 and (time.time() - completion_ts) <= 3600
            summary["has_unread_completion"] = bool(
                (transitioned or recent_finish) and completion_ts > seen_ts + 0.5
            )

    def poll(self):
        try:
            self.controller.refresh()
            rows = self.database_rows()
            if rows is None:
                rows = self.file_rows()
            with self.controller.lock:
                exec_paths = {
                    path
                    for target in self.controller.targets
                    if target.kind == "exec"
                    for path in target.paths
                }
                shared_paths = {
                    path
                    for target in self.controller.targets
                    if target.kind != "exec"
                    for path in target.paths
                }
                pending = {
                    sid
                    for sid, op in self.controller.operations.items()
                    if op["state"] == "pending"
                }
            selected, parent_titles = codex_source.select_rows(
                rows, self.home, exec_paths, shared_paths, pending, self.settled_shared
            )
            self.claude.update()
            collected = {}
            with self.lock:
                for row in selected:
                    sid, path = row["id"], Path(row["rollout_path"])
                    conv = self._summary_for(sid, path)
                    only_shared = (
                        str(path) in shared_paths
                        and str(path) not in exec_paths
                        and sid not in pending
                    )
                    summary = codex_source.summarize_session(
                        row,
                        conv,
                        only_shared,
                        self.settled_shared,
                        parent_titles,
                        self.claude,
                        self.controller,
                    )
                    self._apply_codex_unread(summary)
                    collected[sid] = (summary, conv)
                agy_trees = agy_source.probe_agy_process_trees() if self.agy_home else []
                agy_root = self.agy_home.parent if self.agy_home else None
                for row in self.agy_rows():
                    sid, path = row["id"], Path(row["rollout_path"])
                    conv = self._summary_for(sid, path)
                    summary = agy_source.summarize_session(row, conv, agy_trees, agy_root)
                    seen_ts = float(self._seen_completions.get(sid) or 0)
                    if seen_ts > 0 and summary.get("has_unread_completion"):
                        anchor = float(
                            summary.get("db_last_modified_at")
                            or summary.get("ended_at")
                            or summary.get("recent_at")
                            or 0
                        )
                        if seen_ts >= anchor - 0.5:
                            summary["has_unread_completion"] = False
                            summary["last_user_view_at"] = max(
                                float(summary.get("last_user_view_at") or 0), seen_ts
                            )
                    collected[sid] = (summary, conv)

                running = {
                    sid: value for sid, value in collected.items() if value[0]["is_running"]
                }
                inactive_codex = sorted(
                    (
                        v
                        for v in collected.values()
                        if not v[0]["is_running"]
                        and v[0].get("engine") != "agy"
                        and not v[0].get("is_subagent")
                    ),
                    key=lambda v: (v[0]["recent_at"], v[0]["id"]),
                    reverse=True,
                )[:RECENT_CODEX_LIMIT]
                inactive_agy = sorted(
                    (
                        v
                        for v in collected.values()
                        if not v[0]["is_running"]
                        and v[0].get("engine") == "agy"
                        and not v[0].get("is_subagent")
                    ),
                    key=lambda v: (v[0]["recent_at"], v[0]["id"]),
                    reverse=True,
                )[: agy_source.RECENT_MAIN_LIMIT]
                inactive = inactive_codex + inactive_agy
                self.rows = {**running, **{value[0]["id"]: value for value in inactive}}
                self.conversations = {
                    (sid, str(value[1].tail.path)): value[1]
                    for sid, value in self.rows.items()
                }
                for key in list(self.cache):
                    if key[0] not in self.rows:
                        self.cache_bytes -= len(self.cache.pop(key))
                with self.controller.lock:
                    for sid, op in list(self.controller.operations.items()):
                        if sid not in self.rows and op["state"] != "pending":
                            del self.controller.operations[sid]
                self.error = ""
                self.synced_at = time.time()
                self._initial_poll_done = True
        except (sqlite3.Error, OSError, ValueError) as exc:
            self.error = "暂时无法读取本地会话，正在重试（%s）。" % type(exc).__name__

    def run(self):
        while not self.stop.is_set():
            self.poll()
            self.stop.wait(1)

    def list_sessions(self):
        with self.lock:
            return {
                "sessions": sorted(
                    (x[0] for x in self.rows.values()),
                    key=lambda r: (r["is_running"], bool(r.get("needs_attention")), r["recent_at"]),
                    reverse=True,
                ),
                "error": self.error,
                "synced_at": self.synced_at,
            }

    def session(self, sid, cursor=""):
        with self.lock:
            if sid not in self.rows:
                return None
            summary, meta = self.rows[sid]
            path = meta.tail.path
            end, floor = decode_cursor(path, cursor) if cursor else (None, path.stat().st_size)
            records, boundary, skipped = reverse_window(path, end)
            selected, seen = [], set()
            for offset, line in records:
                boundary = offset
                if line is None:
                    skipped = True
                    continue
                try:
                    record = json.loads(line)
                except (ValueError, UnicodeError, RecursionError):
                    continue
                if not isinstance(record, dict):
                    continue
                parser = Conversation(path)
                parser.canonical = meta.canonical
                parser.consume(record)
                values = parser.items if parser.canonical else parser.legacy
                for item in values.values():
                    if item["id"].startswith(("legacy-", "event-", "error-")):
                        item["id"] = "record-%d" % offset
                    if len(str(item["id"])) > 256:
                        item["id"] = "item-" + hashlib.sha256(str(item["id"]).encode()).hexdigest()
                    if item["id"] in seen:
                        continue
                    seen.add(item["id"])
                    item["detail_cursor"] = encode_cursor(path, offset, offset + len(line))
                    item["revision"] = hashlib.sha256(line).hexdigest()[:20]
                    item["status"] = clipped(item["status"], 128)
                    item["phase"] = clipped(item["phase"], 128)
                    item["truncated"] = len(item["text"].encode()) > PREVIEW_BYTES
                    item["text"] = clipped(item["text"], PREVIEW_BYTES)
                    item["title"] = clipped(item["title"], 256)
                    item["id"] = clipped(item["id"], 256)
                    selected.append(item)
                if len(selected) >= PAGE_ITEMS:
                    break
            selected.reverse()
            warning = meta.warning
            if skipped:
                warning = "本页跨过超大或尚未写完的记录；原始文件仍完整保留。"
            return {
                "messages": [x for x in selected if x["kind"] == "message"],
                "activity": [x for x in selected if x["kind"] == "activity"],
                "activity_omitted": 0,
                "older_cursor": encode_cursor(path, boundary, floor) if boundary > 0 else "",
                "status": meta.status,
                "last_update": meta.last_update,
                "warning": warning,
                "session": summary,
                "error": self.error,
                "synced_at": self.synced_at,
            }

    def detail(self, sid, cursor, part=0):
        with self.lock:
            if sid not in self.rows:
                return None
            _summary, meta = self.rows[sid]
            offset, _ = decode_cursor(meta.tail.path, cursor)
            parser = Conversation(meta.tail.path)
            parser.canonical = meta.canonical
            parser.consume(record_at(meta.tail.path, offset))
            values = parser.items if parser.canonical else parser.legacy
            if not values or part < 0:
                raise ValueError("该记录不可展开。")
            text = next(iter(values.values()))["text"]
            start = part * DETAIL_BYTES
            if start > len(text):
                raise ValueError("无效正文页。")
            return {
                "text": text[start : start + DETAIL_BYTES],
                "part": part,
                "has_more": start + DETAIL_BYTES < len(text),
            }

    def response(self, sid, cursor="", if_none_match=""):
        with self.lock:
            if sid not in self.rows:
                return None, ""
            summary, meta = self.rows[sid]
            stamp = signature(meta.tail.path)
            stable_summary = {
                k: v for k, v in summary.items() if k not in ("elapsed_sec", "elapsed_synced_at")
            }
            version = json.dumps(
                [sid, cursor, stamp, stable_summary, self.error],
                sort_keys=True,
                ensure_ascii=False,
            ).encode()
            tag = '"' + hashlib.sha256(version).hexdigest()[:24] + '"'
            if tag == if_none_match:
                return None, tag
            key = (sid, tag)
            if key in self.cache:
                self.cache.move_to_end(key)
                return self.cache[key], tag
            result = self.session(sid, cursor)
            result.pop("synced_at", None)
            body = json.dumps(result, ensure_ascii=False).encode()
            if not cursor:
                for old in list(self.cache):
                    if old[0] == sid:
                        self.cache_bytes -= len(self.cache.pop(old))
            if len(body) <= self.CACHE_BUDGET:
                self.cache[key] = body
                self.cache_bytes += len(body)
                while self.cache_bytes > self.CACHE_BUDGET or len(self.cache) > self.CACHE_ENTRIES:
                    _, old = self.cache.popitem(last=False)
                    self.cache_bytes -= len(old)
            return body, tag

    def stop_agent(self, sid, token):
        with self.lock:
            if sid not in self.rows:
                raise ControlError("会话不存在。", 404)
            _, conv = self.rows[sid]
            conv.update()
            if not conv.ready or conv.tail.skipped:
                raise ControlError("记录状态尚未完整核对，暂不能安全停止 Agent。")
            return self.controller.request(
                sid, conv.tail.path.resolve(), conv.run_started, conv.status, token
            )
