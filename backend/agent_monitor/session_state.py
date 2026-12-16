"""Bounded conversation pages and incremental state shared by both history formats."""
from . import agy_source, codex_source
from .history_io import JsonlTail, clipped, signature


class Conversation:
    def __init__(self, path):
        self.tail = JsonlTail(path)
        self.reset()

    def reset(self):
        self.items = {}
        self.legacy = {}
        self.canonical = False
        self.status = "等待输出"
        self.model = ""
        self.effort = ""
        self.prompt = ""
        self.last_update = 0
        self.warning = ""
        self.sequence = 0
        self.run_started = 0
        self.bg_pending = False

    def put(self, key, kind, text, when, title="", status="", phase=""):
        if not text and kind == "message":
            return
        if self.canonical and kind.startswith("legacy-"):
            return
        target = self.legacy if kind.startswith("legacy-") else self.items
        if key not in target:
            self.sequence += 1
        previous = target.get(key, {})
        target[key] = {"id": key, "kind": kind.replace("legacy-", ""),
                       "text": text, "time": when, "title": title,
                       "status": status, "phase": phase,
                       "order": previous.get("order", self.sequence)}

    def consume(self, record):
        if "step_index" in record:
            self.consume_agy(record)
            return
        codex_source.consume(self, record)

    def consume_agy(self, record):
        agy_source.consume_agy(self, record)

    def consume_item(self, item, when):
        codex_source.consume_item(self, item, when)

    def update(self):
        records, reset = self.tail.read()
        if reset:
            self.reset()
        for record in records:
            self.consume(record)
        self.warning = ""

    def snapshot(self):
        values = self.items if self.canonical else self.legacy
        items = sorted(values.values(), key=lambda item: item["order"])
        messages = [x for x in items if x["kind"] == "message"]
        activity = [x for x in items if x["kind"] == "activity"]
        return {"messages": messages, "activity": activity[-500:],
                "activity_omitted": max(0, len(activity) - 500),
                "status": self.status, "last_update": self.last_update, "warning": self.warning}


class SessionSummary:
    """Incremental metadata only; never retains messages or tool output."""
    def __init__(self, path):
        self.tail = JsonlTail(path)
        self.stamp = None
        self.reset()

    def reset(self):
        self.status = "等待输出"
        self.model = self.effort = self.prompt = self.warning = ""
        self.first_prompt = ""
        self.first_input_type = ""
        self.agent_summary = ""
        self.edited_paths = []
        self.last_update = self.run_started = 0
        self.first_ts = 0
        self.turn_started = 0
        self.active_since = 0
        self.last_end_ts = 0
        self.accum_elapsed = 0.0
        self.legacy_elapsed = 0.0
        self.prev_event_ts = 0
        self.has_lifecycle_events = False
        self.canonical = False
        self.ready = False
        self.step_count = 0
        self.tool_count = 0
        self.last_tool = ""
        self.last_cmd = ""
        self.detected_cwd = ""
        self.bg_pending = False
        self.bg_tasks = set()
        self.pending_attention = False
        self.attention_reason = ""
        self.attention_detail = ""

    def _set_attention(self, reason="", detail=""):
        self.pending_attention = True
        self.attention_reason = clipped(str(reason or "等待人工确认"), 48)
        self.attention_detail = agy_source._clean_attention_detail(detail)

    def _clear_attention(self):
        self.pending_attention = False
        self.attention_reason = ""
        self.attention_detail = ""

    def consume_agy_summary(self, record):
        agy_source.consume_agy_summary(self, record)

    def update(self):
        stamp = signature(self.tail.path)
        if self.stamp == stamp:
            return
        consumed = 0
        while True:
            before = self.tail.offset
            records, reset = self.tail.read()
            if reset:
                self.reset()
            consumed += max(0, self.tail.offset - (0 if reset else before))
            for record in records:
                if "step_index" in record:
                    self.consume_agy_summary(record)
                else:
                    codex_source.consume_summary(self, record)
            if self.tail.offset == before or self.tail.offset >= stamp[2]:
                self.ready = True
                self.stamp = stamp
                break
            if consumed >= 8 * 1024 * 1024:
                self.ready = False
                break
        self.warning = '部分记录超过 1 MiB，已跳过；原始文件仍完整保留。' if self.tail.skipped else ''
        if not self.ready: self.warning = '正在读取任务状态，可先查看最新内容。'
