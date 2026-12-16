"""Read AGY transcripts, process activity, Swarm lineage and pending approvals."""
from contextlib import closing
import heapq
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import threading
import time
from urllib.parse import unquote, urlsplit

from .history_io import clipped, conversation_title, extract_agy_user_text, extract_project_cwd, timestamp
from .telemetry import enrich_telemetry, finish_interval, start_agy_interval


RECENT_MAIN_LIMIT = 10


def extract_agy_model(raw):
    if not isinstance(raw, str):
        return ""
    match = re.search(r"Model Selection`?\s+from\s+[^\n]+?\s+to\s+([^\n.]+)", raw)
    return match.group(1).strip() if match else ""


def is_agy_waiting_response(text, bg_pending=False):
    raw = str(text or "")
    if "sidecar://swarm/" in raw or "Open the Swarm UI" in raw:
        return True
    s = re.sub(r"\[([^\]]+)\]\(file://[^)]+\)", r"\1", raw).strip()
    if not s:
        return True
    if len(s) < 360 and re.search(
        r"(?:等待.{0,24}(?:完成|通知|结果|返回|唤醒|子代理|输出)|待.{0,28}(?:完成后|结束后)|目前正在后台|正在后台.{0,30}(?:重渲|渲染|运行|执行)|已启动.{0,30}等待|正在.{0,60}(?:完成后将继续|等待)|完成后(?:将|会)(?:继续|自动)|后台(?:运行|执行)中|已拉起\s*Swarm|task-\d+)",
        s,
    ):
        return True
    if bg_pending and len(s) < 360 and re.search(r"正在|等待|后台|继续|稍候|测试|渲染|扫描|验收|终审|汇报|待.+完成", s):
        return True
    return False


def extract_cmd_signature(raw_cmd):
    if not raw_cmd:
        return ""
    segs = [s.strip() for s in re.split(r"&&|;", str(raw_cmd)) if s.strip()]
    if not segs:
        return ""
    last = segs[-1]
    last = re.sub(r"^(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*(?:\S*python[0-9.]*|\bnode\b|\bbash\b|\bzsh\b|\bsh\b)\s+", "", last).strip()
    return last[:80] if len(last) >= 10 else ""


def summarize_live_proc_tree(cmds):
    for cmd in cmds:
        if "ffmpeg" in cmd or "render.mjs" in cmd:
            mp4_m = re.search(r"(/(?:Users|Volumes|tmp|var)/[^\s\"']+?\.(?:mp4|mov|wav|m4a|mkv))", cmd)
            if mp4_m:
                out_path = Path(mp4_m.group(1))
                if out_path.parent.name == "partial":
                    plan_file = out_path.parent / "plan.json"
                    done_count = len(list(out_path.parent.glob("seg*_patch.mp4")))
                    total_count = 0
                    if plan_file.is_file():
                        try:
                            pdata = json.loads(plan_file.read_text(encoding="utf-8", errors="ignore"))
                            total_count = sum(1 for s in pdata.get("segments", ()) if s.get("kind") == "patch")
                        except (OSError, ValueError):
                            total_count = 0
                    if total_count > 0:
                        return f"并行补丁渲染 ({done_count}/{total_count} 段): 正在压制 {out_path.name}"
                try:
                    mb = out_path.stat().st_size / (1024 * 1024)
                    return f"ffmpeg 实时渲染: {out_path.name} ({mb:.0f} MB)"
                except OSError:
                    return f"ffmpeg 实时渲染: {out_path.name}"
    for cmd in cmds:
        scr_m = re.search(r"([a-zA-Z0-9_.-]+\.(?:mjs|py|sh))\b", cmd)
        if scr_m and scr_m.group(1) not in ("viewer.py", "serve.py"):
            return f"后台进程执行中: {scr_m.group(1)}"
    return ""


def _is_agy_infra_daemon_cmd(cmd):
    """识别 Antigravity 宿主常驻基础设施进程（定时调度器、插件 Sidecar、MCP 服务），不计入会话命令树。"""
    s = str(cmd or "")
    if "language_server" in s and " multicall " in s:
        return True
    if "Antigravity Helper.app" in s or "sidecar_sdk/register_loader.js" in s:
        return True
    if "mcp-entry." in s or ("/.gemini/config/plugins/" in s and "/sidecars/" in s):
        return True
    return False


def probe_agy_process_trees():
    try:
        proc = subprocess.run(
            ["/bin/ps", "-axo", "pid=,ppid=,command="],
            capture_output=True,
            text=True,
            timeout=1.5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return []
    cmd_by_pid = {}
    children = {}
    lang_servers = set()
    brain_roots = set()
    for line in proc.stdout.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 3:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        cmd = parts[2]
        if "/bin/ps -axo" in cmd or "unittest" in cmd:
            continue
        cmd_by_pid[pid] = cmd
        children.setdefault(ppid, []).append(pid)
        if "Antigravity.app" in cmd and "language_server" in cmd and " multicall " not in cmd:
            lang_servers.add(pid)
        elif ".gemini/antigravity/brain/" in cmd and not _is_agy_infra_daemon_cmd(cmd):
            brain_roots.add(pid)
    roots = set()
    for ls_pid in lang_servers:
        for child_pid in children.get(ls_pid, ()):
            if not _is_agy_infra_daemon_cmd(cmd_by_pid.get(child_pid, "")):
                roots.add(child_pid)
    for b_pid in brain_roots:
        roots.add(b_pid)
    trees = []
    for root_pid in roots:
        queue = [root_pid]
        seen = set()
        cmds = []
        while queue:
            curr = queue.pop(0)
            if curr in seen:
                continue
            seen.add(curr)
            c = cmd_by_pid.get(curr, "")
            if c:
                cmds.append(c)
            queue.extend(children.get(curr, ()))
        if cmds:
            trees.append(cmds)
    return trees


def _decode_proto_varint(data, pos):
    """解码 Protobuf 变长整数，返回 (value, next_pos)；越界返回 (0, -1)。"""
    val, shift, size = 0, 0, len(data)
    while pos < size and shift < 64:
        b = data[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
    return 0, -1


def _iter_proto_fields(data):
    """遍历 Protobuf 消息顶层字段，产出 (field_num, wire_type, value)。"""
    if not data:
        return
    buf = bytes(data)
    pos, size = 0, len(buf)
    while pos < size:
        tag, next_pos = _decode_proto_varint(buf, pos)
        if next_pos < 0 or tag == 0:
            break
        pos = next_pos
        field_num = tag >> 3
        wire_type = tag & 0x07
        if wire_type == 0:
            val, pos = _decode_proto_varint(buf, pos)
            if pos < 0:
                break
            yield field_num, wire_type, val
        elif wire_type == 1:
            if pos + 8 > size:
                break
            yield field_num, wire_type, buf[pos:pos + 8]
            pos += 8
        elif wire_type == 5:
            if pos + 4 > size:
                break
            yield field_num, wire_type, buf[pos:pos + 4]
            pos += 4
        elif wire_type == 2:
            length, next_pos = _decode_proto_varint(buf, pos)
            if next_pos < 0 or length < 0 or next_pos + length > size:
                break
            chunk = buf[next_pos:next_pos + length]
            pos = next_pos + length
            yield field_num, wire_type, chunk
        else:
            break


def parse_proto_waiting_chunks(blob):
    """扫描 CascadeTrajectorySummary Protobuf，提取 field 8 (waiting_steps) 的非空块。"""
    return [val for fnum, wtype, val in _iter_proto_fields(blob) if fnum == 8 and wtype == 2 and val]


def parse_proto_last_user_view_time(blob):
    """从 CascadeTrajectorySummary Protobuf 提取 annotations(15).last_user_view_time(7)。"""
    best = 0.0
    for fnum, wtype, val in _iter_proto_fields(blob):
        if fnum != 15 or wtype != 2 or not val:
            continue
        for afnum, awtype, aval in _iter_proto_fields(val):
            if afnum != 7 or awtype != 2 or not aval:
                continue
            seconds, nanos = 0, 0
            for tfnum, twtype, tval in _iter_proto_fields(aval):
                if twtype != 0:
                    continue
                if tfnum == 1:
                    seconds = int(tval)
                elif tfnum == 2:
                    nanos = int(tval)
            if seconds > 0:
                best = max(best, float(seconds) + max(0, nanos) / 1e9)
    return best


_PBTXT_VIEW_BLOCK_RE = re.compile(r"last_user_view_time\s*:\s*\{([^}]*)\}")
_PBTXT_SECONDS_RE = re.compile(r"\bseconds\s*:\s*(\d+)")
_PBTXT_NANOS_RE = re.compile(r"\bnanos\s*:\s*(\d+)")


def parse_annotation_last_user_view_time(pb_text):
    """从 annotations/<cid>.pbtxt 解析 last_user_view_time 时间戳（秒）。"""
    if not pb_text:
        return 0.0
    m = _PBTXT_VIEW_BLOCK_RE.search(str(pb_text))
    if not m:
        return 0.0
    block = m.group(1)
    sec_m = _PBTXT_SECONDS_RE.search(block)
    if not sec_m:
        return 0.0
    seconds = int(sec_m.group(1))
    if seconds <= 0:
        return 0.0
    nanos_m = _PBTXT_NANOS_RE.search(block)
    nanos = int(nanos_m.group(1)) if nanos_m else 0
    return float(seconds) + max(0, nanos) / 1e9


def read_agy_annotation_view_time(ann_dir, cid):
    """只读读取单会话 annotations/<cid>.pbtxt 中的 last_user_view_time。"""
    if not ann_dir or not cid:
        return 0.0
    pb = Path(ann_dir) / f"{cid}.pbtxt"
    if not pb.is_file():
        return 0.0
    try:
        return parse_annotation_last_user_view_time(pb.read_text(encoding="utf-8", errors="ignore"))
    except OSError:
        return 0.0


def is_agy_completion_unread(
    status,
    is_running,
    is_subagent,
    db_last_modified_at,
    last_user_view_at,
    now=None,
    settle_sec=2.0,
    view_tolerance_sec=0.5,
):
    """依据 AGY 原生 last_modified_time 与 last_user_view_time 判定是否已完成且未读。"""
    if is_running or is_subagent or status != "已完成":
        return False
    mod_ts = float(db_last_modified_at or 0.0)
    if mod_ts <= 0:
        return False
    now_ts = time.time() if now is None else float(now)
    if settle_sec > 0 and (now_ts - mod_ts) < settle_sec:
        return False
    view_ts = float(last_user_view_at or 0.0)
    if view_ts <= 0:
        return True
    return mod_ts > (view_ts + view_tolerance_sec)


_SENSITIVE_KV_RE = re.compile(
    r"(?:api[_-]?key|token|secret|password|cookie|authorization)\s*[:=]\s*\S+|Bearer\s+[A-Za-z0-9._-]+",
    re.I,
)


def _clean_attention_detail(text):
    """规整确认详情文本、过滤控制字符并脱敏潜在凭据参数。"""
    s = re.sub(r"[\x00-\x1f\x7f]+", " ", str(text or "")).strip()
    s = re.sub(r"\s+", " ", s)
    if not s:
        return ""
    s = _SENSITIVE_KV_RE.sub("[已脱敏]", s)
    return clipped(s, 80)


def _detect_agy_waiting_tool(step_type, step_payload_head, render_head, perm_head):
    """结合 step_type 与头部文本判断等待确认的工具类别，避免被长参数正文误导。"""
    if step_type == 138:
        return "ask_question"
    if step_type in (21, 100):
        return "run_command"
    if step_type in (5, 126, 128):
        return "edit_file"
    if step_type == 38:
        return "mcp_tool"
    if (56 <= step_type <= 97 and step_type != 82) or step_type in (113, 120, 121):
        return "browser"

    call_m = re.search(r"call_[0-9]+[^A-Za-z0-9_]{1,16}([a-zA-Z0-9_:-]{3,40})", step_payload_head)
    primary = call_m.group(1).lower() if call_m else ""
    probe = f"{primary}\n{step_payload_head}\n{render_head}\n{perm_head}".lower()
    if "ask_question" in probe:
        return "ask_question"
    if "exit_plan_mode" in probe:
        return "exit_plan_mode"
    if "requestfeedback" in probe:
        return "exit_plan_mode"
    if "run_command" in probe or "send_command_input" in probe or "terminal:" in render_head.lower() or '"commandline"' in probe:
        return "run_command"
    if "edit_file" in probe or "write_file" in probe or "edit_notebook" in probe or "write_to_file" in probe:
        return "edit_file"
    if "browser" in probe or "webview" in probe or "open_url" in probe or "read_url_content" in probe:
        return "browser"
    if "mcp" in probe:
        return "mcp_tool"
    return "generic"


def classify_agy_waiting_blob(step_type, step_payload=b"", render_info=b"", permissions=b"", task_details=b""):
    """将 Antigravity CORTEX_STEP_STATUS_WAITING 步骤解析为 (reason, detail)。"""
    sp_head = bytes(step_payload or b"")[:360].decode("utf-8", errors="ignore")
    ri_head = bytes(render_info or b"")[:360].decode("utf-8", errors="ignore")
    pm_head = bytes(permissions or b"")[:360].decode("utf-8", errors="ignore")
    tool_kind = _detect_agy_waiting_tool(int(step_type or 0), sp_head, ri_head, pm_head)

    joined = "\n".join(
        bytes(b)[:16384].decode("utf-8", errors="ignore")
        for b in (step_payload, render_info, permissions, task_details)
        if b
    )

    def first_match(patterns):
        for pat in patterns:
            m = re.search(pat, joined)
            if m:
                cleaned = _clean_attention_detail(m.group(1))
                if cleaned:
                    return cleaned
        return ""

    summary_val = first_match((r'"toolSummary"\s*:\s*"([^"\\]{2,80})"',))
    if tool_kind == "ask_question":
        q_val = first_match((r'"question"\s*:\s*"([^"\\]{2,90})"', r'"title"\s*:\s*"([^"\\]{2,80})"'))
        return "等待回答提问", q_val or summary_val or "请回答智能体提出的问题"
    if tool_kind == "exit_plan_mode":
        plan_title = first_match((r'"plan"\s*:\s*"(?:#+\s*)?([^"\\]{2,72})',))
        return "等待审阅方案", summary_val or plan_title or "请审阅实施计划并确认继续"
    if tool_kind == "run_command":
        cmd_val = first_match((r'"CommandLine"\s*:\s*"([^"\\]{2,90})"',))
        return "等待确认运行命令", summary_val or (cmd_val.split("\\n", 1)[0] if cmd_val else "") or "请确认是否允许执行命令"
    if tool_kind == "edit_file":
        path_val = first_match((r'"(?:Path|TargetFile)"\s*:\s*"([^"\\]{2,180})"',))
        file_name = Path(path_val).name if path_val else ""
        return "等待确认文件修改", summary_val or file_name or "请确认是否允许修改文件"
    if tool_kind == "browser":
        return "等待浏览器确认", summary_val or "请在浏览器面板确认权限或完成操作"
    if tool_kind == "mcp_tool":
        return "等待确认工具调用", summary_val or "请确认是否执行外部工具调用"
    return "等待人工确认", summary_val or "请在对话窗口确认后继续"


def probe_agy_waiting_step(agy_root, conv_id):
    """只读探测单会话 SQLite DB 是否存在 status = 9 (CORTEX_STEP_STATUS_WAITING) 步骤。"""
    if not agy_root or not conv_id:
        return False, "", ""
    db_file = Path(agy_root) / "conversations" / f"{conv_id}.db"
    if not db_file.is_file():
        return False, "", ""
    try:
        with closing(sqlite3.connect(db_file.as_uri() + "?mode=ro", uri=True, timeout=0.5)) as conn:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA query_only=ON")
            row = conn.execute(
                "SELECT step_type, permissions, task_details, render_info, step_payload "
                "FROM steps WHERE status = 9 ORDER BY idx DESC LIMIT 1"
            ).fetchone()
            if not row:
                return False, "", ""
            reason, detail = classify_agy_waiting_blob(
                row["step_type"],
                row["step_payload"],
                row["render_info"],
                row["permissions"],
                row["task_details"],
            )
            return True, reason, detail
    except sqlite3.Error:
        return False, "", ""


_SUMMARY_DB_LOCK = threading.Lock()
_SUMMARY_DB_CACHE = {}


def _file_stamp(path):
    try:
        st = path.stat()
        return (st.st_ino, st.st_mtime_ns, st.st_size)
    except OSError:
        return None


def _clone_summary_entries(entries):
    cloned = {}
    for cid, meta in entries.items():
        copy_meta = dict(meta)
        if "active_child_names" in copy_meta:
            copy_meta["active_child_names"] = list(copy_meta["active_child_names"])
        cloned[cid] = copy_meta
    return cloned


def read_agy_summaries_db(agy_home, title_cache_path=None):
    if not agy_home:
        return {}
    agy_root = Path(agy_home).parent
    db_path = agy_root / "conversation_summaries.db"
    wal_path = agy_root / "conversation_summaries.db-wal"
    ann_dir = agy_root / "annotations"
    cache_file = Path(title_cache_path) if title_cache_path is not None else (Path(__file__).resolve().parents[2] / "local" / "monitor" / "title_summaries.json")
    cache_key = (str(db_path), str(cache_file))
    base_stamp = (_file_stamp(db_path), _file_stamp(wal_path), _file_stamp(cache_file), _file_stamp(ann_dir))

    with _SUMMARY_DB_LOCK:
        cached = _SUMMARY_DB_CACHE.get(cache_key)
    if cached is not None and cached[0] == base_stamp:
        pb_stamps, base_entries, active_child_probes = cached[1], cached[2], cached[3]
        if all(_file_stamp(pb_path) == pb_st for pb_path, pb_st in pb_stamps):
            entries = _clone_summary_entries(base_entries)
            for pid, cid in active_child_probes:
                p_meta = entries.get(pid)
                if not p_meta or p_meta.get("has_waiting") or p_meta.get("child_waiting"):
                    continue
                ok, c_reason, c_detail = probe_agy_waiting_step(agy_root, cid)
                if ok:
                    p_meta["child_waiting"] = (f"子代理{c_reason or '等待确认'}", c_detail)
            return entries

    entries = {}
    if db_path.is_file():
        try:
            with closing(sqlite3.connect(db_path.as_uri() + "?mode=ro", uri=True, timeout=1)) as conn:
                conn.row_factory = sqlite3.Row
                conn.execute("PRAGMA query_only=ON")
                cols = {r[1] for r in conn.execute("PRAGMA table_info(conversation_summaries)")}
                select_cols = [
                    "conversation_id", "title", "preview", "step_count", "last_modified_time",
                    "workspace_uris", "status", "not_fully_idle", "killed", "parent_conversation_id", "agent_name",
                ]
                has_raw_col = "raw_summary" in cols
                if has_raw_col:
                    select_cols.append("raw_summary")
                for r in conn.execute(f"SELECT {','.join(select_cols)} FROM conversation_summaries"):
                    cid = str(r["conversation_id"] or "").strip()
                    if not cid:
                        continue
                    title = str(r["title"] or "").strip()
                    cwd = ""
                    try:
                        uris = json.loads(r["workspace_uris"] or "[]")
                        if isinstance(uris, list) and uris:
                            u0 = str(uris[0] or "")
                            if u0.startswith("file://"):
                                cwd = unquote(urlsplit(u0).path)
                    except (ValueError, TypeError):
                        cwd = ""
                    status_raw = str(r["status"] or "")
                    not_idle = bool(r["not_fully_idle"])
                    killed = bool(r["killed"])
                    raw_blob = r["raw_summary"] if has_raw_col and r["raw_summary"] else b""
                    waiting_chunks = parse_proto_waiting_chunks(raw_blob) if raw_blob else []
                    raw_view_ts = parse_proto_last_user_view_time(raw_blob) if raw_blob else 0.0
                    has_waiting = bool(waiting_chunks) and not killed
                    waiting_reason, waiting_detail = ("", "")
                    if has_waiting:
                        waiting_reason, waiting_detail = classify_agy_waiting_blob(0, waiting_chunks[0])
                    is_active = (status_raw == "CASCADE_RUN_STATUS_RUNNING" or not_idle or has_waiting) and not killed
                    own_mtime = timestamp(r["last_modified_time"])
                    entries[cid] = {
                        "title": title,
                        "preview": str(r["preview"] or "").strip(),
                        "step_count": int(r["step_count"] or 0),
                        "mtime": own_mtime,
                        "db_last_modified_at": own_mtime,
                        "last_user_view_at": raw_view_ts,
                        "cwd": cwd,
                        "status_raw": status_raw,
                        "is_active": is_active,
                        "killed": killed,
                        "has_waiting": has_waiting,
                        "waiting_reason": waiting_reason,
                        "waiting_detail": waiting_detail,
                        "child_waiting": None,
                        "parent_id": str(r["parent_conversation_id"] or "").strip(),
                        "agent_name": str(r["agent_name"] or "").strip(),
                    }
        except sqlite3.Error:
            pass
    active_child_probes = []
    for cid, meta in entries.items():
        pid = meta.get("parent_id") or ""
        if not pid or pid not in entries:
            continue
        p_meta = entries[pid]
        if p_meta.get("killed"):
            continue
        c_mtime = float(meta.get("mtime") or 0)
        if c_mtime > float(p_meta.get("mtime") or 0):
            p_meta["mtime"] = c_mtime
        if c_mtime > float(p_meta.get("child_mtime") or 0):
            p_meta["child_mtime"] = c_mtime
        if not meta.get("is_active"):
            continue
        p_meta["is_active"] = True
        p_meta["active_children"] = int(p_meta.get("active_children") or 0) + 1
        c_agent = str(meta.get("agent_name") or "").strip()
        if c_agent:
            names = p_meta.setdefault("active_child_names", [])
            if c_agent not in names:
                names.append(c_agent)
        if p_meta.get("has_waiting") or p_meta.get("child_waiting"):
            continue
        if meta.get("has_waiting"):
            p_meta["child_waiting"] = (f"子代理{meta['waiting_reason'] or '等待确认'}", meta.get("waiting_detail") or "")
        else:
            active_child_probes.append((pid, cid))
    cached_zh = {}
    if cache_file.is_file():
        try:
            cdata = json.loads(cache_file.read_text(encoding="utf-8", errors="ignore"))
            if isinstance(cdata.get("titles"), dict):
                cached_zh = cdata["titles"]
        except (OSError, ValueError):
            cached_zh = {}
    pb_stamps = []
    ann_exists = ann_dir.is_dir()
    for cid, meta in entries.items():
        if not meta["title"] and ann_exists:
            pb = ann_dir / f"{cid}.pbtxt"
            pb_st = _file_stamp(pb)
            if pb_st is not None:
                pb_stamps.append((pb, pb_st))
                try:
                    pb_text = pb.read_text(encoding="utf-8", errors="ignore")
                    m = re.search(r'title:\s*"([^"\\]+)"', pb_text)
                    if m:
                        meta["title"] = m.group(1).strip()
                    pb_view_ts = parse_annotation_last_user_view_time(pb_text)
                    if pb_view_ts > float(meta.get("last_user_view_at") or 0.0):
                        meta["last_user_view_at"] = pb_view_ts
                except OSError:
                    pass
        meta["raw_title"] = meta["title"]
        if (not meta["title"] or not re.search(r"[\u4e00-\u9fff]", meta["title"])) and cid in cached_zh:
            meta["title"] = str(cached_zh[cid]).strip()
    for cid, meta in entries.items():
        if not meta["title"] and meta["parent_id"] in entries:
            p_title = entries[meta["parent_id"]].get("title", "")
            if p_title:
                meta["title"] = f"{p_title} (子任务)"

    with _SUMMARY_DB_LOCK:
        if len(_SUMMARY_DB_CACHE) >= 8:
            _SUMMARY_DB_CACHE.clear()
        _SUMMARY_DB_CACHE[cache_key] = (base_stamp, tuple(pb_stamps), _clone_summary_entries(entries), tuple(active_child_probes))

    for pid, cid in active_child_probes:
        p_meta = entries.get(pid)
        if not p_meta or p_meta.get("has_waiting") or p_meta.get("child_waiting"):
            continue
        ok, c_reason, c_detail = probe_agy_waiting_step(agy_root, cid)
        if ok:
            p_meta["child_waiting"] = (f"子代理{c_reason or '等待确认'}", c_detail)
    return entries


def consume_agy(conv, record):
    conv.canonical = True
    when = timestamp(record.get("created_at"))
    conv.last_update = max(conv.last_update, when)
    step = record.get("step_index", conv.sequence)
    rtype = record.get("type", "")
    raw_content = str(record.get("content") or "")
    if rtype in ("USER_INPUT", "SYSTEM_MESSAGE"):
        conv.status = "运行中"
        conv.bg_pending = False
        conv.run_started = when or conv.run_started
        model = extract_agy_model(raw_content)
        if model:
            conv.model = model
        text = extract_agy_user_text(raw_content)
        if text:
            if not conv.prompt:
                conv.prompt = text
            conv.put(f"agy-user-{step}", "message", text, when, "子代理任务" if rtype == "SYSTEM_MESSAGE" else "用户任务", phase="user")
    elif rtype == "PLANNER_RESPONSE":
        tool_calls = record.get("tool_calls") or []
        for idx, tc in enumerate(tool_calls):
            if not isinstance(tc, dict):
                continue
            tname = str(tc.get("name") or "tool")
            if tname in ("invoke_subagent", "schedule", "swarm"):
                conv.bg_pending = True
            targs = tc.get("args") if isinstance(tc.get("args"), dict) else {}
            summary_text = str(targs.get("toolSummary") or "").strip('"')
            path_arg = str(targs.get("Path") or "").strip('"')
            if not summary_text and tname in ("read_file", "write_file", "edit_file") and path_arg:
                summary_text = f"{tname}: {Path(path_arg).name}"
            elif not summary_text:
                summary_text = tname
            conv.put(f"agy-tool-{step}-{idx}", "activity", json.dumps(targs, ensure_ascii=False, indent=2), when, summary_text, "completed")
        text = raw_content.strip()
        waiting = bool(tool_calls) or is_agy_waiting_response(text, conv.bg_pending)
        if text:
            conv.put(f"agy-agent-{step}", "message", text, when, "Agy", phase="assistant" if waiting else "final_answer")
        if waiting:
            conv.status = "运行中"
        else:
            conv.status = "已完成"
            conv.bg_pending = False
    elif rtype == "GENERIC":
        if record.get("status") == "ERROR":
            conv.status = "发生错误"
            conv.put(f"agy-err-{step}", "activity", raw_content[:2000], when, "工具错误", "error")
        else:
            conv.status = "运行中"
            if (
                record.get("status") == "RUNNING"
                or "Tool is running as a background task" in raw_content
                or "running in the background" in raw_content
                or "Command is still running" in raw_content
            ):
                conv.bg_pending = True
    elif rtype == "CHECKPOINT":
        conv.status = "运行中"


def consume_agy_summary(summary, record):
    when = timestamp(record.get("created_at"))
    if when > 0 and not summary.first_ts:
        summary.first_ts = when
    summary.last_update = max(summary.last_update, when)
    summary.canonical = True
    rtype = record.get("type", "")
    raw_content = str(record.get("content") or "")
    if rtype in ("USER_INPUT", "SYSTEM_MESSAGE"):
        if not summary.first_input_type:
            summary.first_input_type = rtype
        summary._clear_attention()
        summary.status = "运行中"
        finished_ids = re.findall(r"\b(task-\d+)\b", raw_content)
        for tid in finished_ids:
            summary.bg_tasks.discard(tid)
        if rtype == "SYSTEM_MESSAGE" and not finished_ids:
            summary.bg_tasks.clear()
        summary.bg_pending = bool(summary.bg_tasks)
        start_agy_interval(summary, when, rtype, finished_ids)
        summary.run_started = summary.first_ts or when or summary.run_started
        summary.step_count += 1
        model = extract_agy_model(raw_content)
        if model:
            summary.model = clipped(model, 256)
        user_text = extract_agy_user_text(raw_content)
        if user_text:
            if not summary.first_prompt:
                summary.first_prompt = clipped(user_text, 512)
            is_question = bool(re.search(r"[？?]|^(?:我有个疑问|为什么|怎么回事|现在都|可以$|对$)", user_text.strip()))
            if not summary.prompt or (rtype == "USER_INPUT" and len(user_text) >= 10 and not is_question):
                summary.prompt = clipped(user_text, 512)
    elif rtype == "PLANNER_RESPONSE":
        summary._clear_attention()
        if summary.active_since == 0 and when > 0:
            summary.active_since = when
        summary.step_count += 1
        tool_calls = record.get("tool_calls") or []
        for tc in tool_calls:
            if not isinstance(tc, dict):
                continue
            summary.tool_count += 1
            tname = str(tc.get("name") or "tool")
            if tname in ("invoke_subagent", "schedule", "swarm"):
                summary.bg_pending = True
            targs = tc.get("args") if isinstance(tc.get("args"), dict) else {}
            tsummary = str(targs.get("toolSummary") or "").strip('"')
            path_arg = str(targs.get("Path") or "").strip('"')
            cmd_arg = str(targs.get("CommandLine") or "").strip('"')
            if tname == "ask_question":
                questions = targs.get("questions") if isinstance(targs.get("questions"), list) else []
                q0 = questions[0] if questions and isinstance(questions[0], dict) else {}
                q_text = str(q0.get("question") or q0.get("title") or tsummary or "请回答智能体提出的问题")
                summary._set_attention("等待回答提问", q_text)
            elif tname == "exit_plan_mode":
                plan_text = str(targs.get("plan") or "")
                first_line = next((re.sub(r"^#+\s*", "", ln.strip()) for ln in plan_text.splitlines() if ln.strip()), "")
                summary._set_attention("等待审阅方案", first_line or "请审阅实施计划并确认继续")
            elif tname in ("write_file", "edit_file"):
                art = targs.get("ArtifactMetadata")
                if isinstance(art, dict) and art.get("RequestFeedback") is True:
                    target_name = Path(path_arg).name if path_arg else ""
                    summary._set_attention("等待审阅方案", tsummary or target_name or "请审阅文档并确认继续")
            if cmd_arg:
                summary.last_cmd = cmd_arg
            if tname in ("edit_file", "write_file") and path_arg and len(summary.edited_paths) < 16:
                summary.edited_paths.append(path_arg[-80:])
            det_path = extract_project_cwd(path_arg)
            if det_path and (not summary.detected_cwd or len(Path(det_path).parts) > len(Path(summary.detected_cwd).parts)):
                summary.detected_cwd = det_path
            elif not summary.detected_cwd and cmd_arg:
                det_cmd = extract_project_cwd(cmd_arg)
                if det_cmd:
                    summary.detected_cwd = det_cmd
            if not tsummary and tname in ("read_file", "write_file", "edit_file") and path_arg:
                tsummary = f"{tname}: {Path(path_arg).name}"
            summary.last_tool = clipped(tsummary or tname, 96)
        text = raw_content.strip()
        if text and re.search(r"已完成|已将|已按|已修|目前正在|正在后台|正在对|正在测试|全部\s*\d+\s*部|两部.*长片", text):
            summary.agent_summary = clipped(text, 360)
        if not tool_calls and summary.bg_tasks and re.search(r"(?:全部|均已|现已|100%).{0,16}(?:完成|通过|核对无误)", text) and not re.search(r"正在|等待|待.+完成", text):
            summary.bg_tasks.clear()
            summary.bg_pending = False
        waiting = bool(tool_calls) or bool(summary.bg_tasks) or is_agy_waiting_response(text, summary.bg_pending)
        if waiting:
            summary.status = "运行中"
            if not tool_calls and text:
                summary.last_tool = clipped(re.sub(r"\[([^\]]+)\]\(file://[^)]+\)", r"\1", text), 96)
        else:
            summary.status = "已完成"
            summary.bg_pending = False
            finish_interval(summary, when)
    elif rtype == "GENERIC":
        summary._clear_attention()
        if summary.active_since == 0 and when > 0:
            summary.active_since = when
        if record.get("status") == "ERROR":
            summary.status = "发生错误"
        else:
            summary.status = "运行中"
            if (
                record.get("status") == "RUNNING"
                or "Tool is running as a background task" in raw_content
                or "running in the background" in raw_content
                or "Command is still running" in raw_content
            ):
                summary.bg_pending = True
                for tid in re.findall(r"\b(task-\d+)\b", raw_content):
                    summary.bg_tasks.add(tid)
                task_m = re.search(r"Task Description:\s*([^\n]+)", raw_content)
                if task_m:
                    summary.last_cmd = task_m.group(1).strip()
                    summary.last_tool = clipped("后台执行: " + summary.last_cmd, 96)
    elif rtype == "CHECKPOINT":
        summary._clear_attention()
        if summary.active_since == 0 and when > 0:
            summary.active_since = when
        summary.status = "运行中"
    if when > 0:
        summary.prev_event_ts = max(summary.prev_event_ts, when)


def agy_rows(agy_home):
    if not agy_home or not agy_home.is_dir():
        return []
    db_meta = read_agy_summaries_db(agy_home)
    active_candidates, inactive_candidates = [], []
    try:
        brain_entries = list(os.scandir(agy_home))
    except OSError:
        return []
    for dirent in brain_entries:
        try:
            if not dirent.is_dir():
                continue
            conv_id = dirent.name
            meta = db_meta.get(conv_id, {})
            is_sub = bool(meta.get('parent_id') or meta.get('agent_name'))
            if is_sub and not meta.get('is_active'):
                continue
            log_path_str = os.path.join(dirent.path, '.system_generated', 'logs', 'transcript.jsonl')
            stat = os.stat(log_path_str)
            if stat.st_size <= 0:
                continue
            swarm_dir = os.path.join(dirent.path, '.system_generated', 'swarm')
            swarm_mtime = 0
            if os.path.isdir(swarm_dir):
                for sf in ('board.jsonl', 'members.json'):
                    try:
                        swarm_mtime = max(swarm_mtime, os.stat(os.path.join(swarm_dir, sf)).st_mtime)
                    except OSError:
                        pass
            mtime = max(stat.st_mtime, meta.get('mtime') or 0, swarm_mtime)
            is_active = 1 if meta.get('is_active') else 0
            entry = (is_active, mtime, log_path_str, conv_id, meta, swarm_mtime)
            if is_active:
                active_candidates.append(entry)
            else:
                inactive_candidates.append(entry)
        except OSError:
            continue
    active_candidates.sort(reverse=True)
    # Some transcripts only prove to be live or subagents after summary parsing.
    selected_candidates = active_candidates + heapq.nlargest(RECENT_MAIN_LIMIT + 3, inactive_candidates)
    ann_dir = Path(agy_home).parent / 'annotations'
    ann_exists = ann_dir.is_dir()
    result = []
    for _, mtime, log_path_str, conv_id, meta, swarm_mtime in selected_candidates:
        try:
            path = Path(log_path_str).resolve()
        except OSError:
            continue
        is_sub = bool(meta.get('parent_id') or meta.get('agent_name'))
        pb_view_ts = read_agy_annotation_view_time(ann_dir, conv_id) if (not is_sub and ann_exists) else 0.0
        last_user_view_at = max(float(meta.get('last_user_view_at') or 0.0), pb_view_ts)
        result.append({
            'id': 'agy-' + conv_id,
            'rollout_path': str(path),
            'cwd': meta.get('cwd', ''),
            'title': meta.get('title', ''),
            'db_title': meta.get('title', ''),
            'raw_title': meta.get('raw_title', '') or meta.get('title', ''),
            'db_has_state': bool(meta),
            'db_active': bool(meta.get('is_active')),
            'db_killed': bool(meta.get('killed')),
            'db_last_modified_at': float(meta.get('db_last_modified_at') or 0.0),
            'last_user_view_at': last_user_view_at,
            'is_subagent': is_sub,
            'parent_id': meta.get('parent_id', ''),
            'agent_name': meta.get('agent_name', ''),
            'active_children': int(meta.get('active_children') or 0),
            'active_child_names': list(meta.get('active_child_names') or ()),
            'child_mtime': max(float(meta.get('child_mtime') or 0), float(swarm_mtime or 0)),
            'has_waiting': bool(meta.get('has_waiting')),
            'waiting_reason': meta.get('waiting_reason', ''),
            'waiting_detail': meta.get('waiting_detail', ''),
            'child_waiting': meta.get('child_waiting'),
            'model': 'Gemini (Agy)',
            'reasoning_effort': 'high',
            'created_at': mtime,
            'updated_at': mtime,
            'recent_at': mtime,
            'archived': False,
            'engine': 'agy',
        })
    return result


def summarize_session(row, conv, agy_trees, agy_root):
    sid, path = row["id"], Path(row["rollout_path"])
    brain_dir = str(path.parents[2])
    conv_uuid = path.parents[2].name
    ep_cwd = conv.detected_cwd if conv.detected_cwd and len(Path(conv.detected_cwd).parts) >= 6 else ''
    ep_short = '/'.join(Path(ep_cwd).parts[-2:]) if ep_cwd else ''
    cmd_sig = extract_cmd_signature(conv.last_cmd)
    can_match_proc = not row.get('db_killed') and bool(
        row.get('db_active')
        or conv.status == '运行中'
        or conv.bg_pending
        or conv.bg_tasks
    )
    matched_tree = None
    if can_match_proc:
        for tree in agy_trees:
            joined = '\n'.join(tree)
            if (
                brain_dir in joined
                or (cmd_sig and cmd_sig in joined)
                or (conv.status == '运行中' and ep_short and ep_short in joined)
            ):
                matched_tree = tree
                break
    has_live_proc = matched_tree is not None
    proc_beat = summarize_live_proc_tree(matched_tree) if matched_tree else ''
    if not proc_beat and row.get('active_children'):
        c_names = row.get('active_child_names') or ()
        if c_names:
            proc_beat = f"Swarm 子代理运行中 ({', '.join(c_names[:3])})"
        else:
            proc_beat = f"Swarm 子代理协同执行中 ({row['active_children']} 个)"
    effective_last_update = max(conv.last_update or 0, float(row.get('child_mtime') or 0))
    recent_at = max(row['recent_at'], effective_last_update)
    if has_live_proc:
        recent_at = max(recent_at, time.time())
    if row.get('db_has_state'):
        is_live = (
            has_live_proc
            or (row.get('db_active') and (time.time() - recent_at) < 7200)
            or (conv.status == '运行中' and (time.time() - conv.last_update) < 10)
        )
    else:
        is_live = has_live_proc or (conv.status == '运行中' and (time.time() - recent_at) < 1800)

    needs_attention, att_reason, att_detail = False, '', ''
    recent_window = (time.time() - recent_at) < 7200
    if not row.get('db_killed') and (is_live or row.get('db_active') or row.get('has_waiting') or row.get('child_waiting') or recent_window):
        db_waiting, db_reason, db_detail = probe_agy_waiting_step(agy_root, conv_uuid)
        if db_waiting:
            needs_attention, att_reason, att_detail = True, db_reason, db_detail
        elif row.get('has_waiting') and recent_window:
            needs_attention = True
            att_reason = row.get('waiting_reason') or '等待人工确认'
            att_detail = row.get('waiting_detail') or ''
        elif row.get('child_waiting') and is_live:
            needs_attention = True
            att_reason, att_detail = row['child_waiting']
        elif conv.pending_attention and (is_live or (conv.attention_reason == '等待回答提问' and recent_window and conv.status == '运行中')):
            needs_attention = True
            att_reason = conv.attention_reason or '等待人工确认'
            att_detail = conv.attention_detail or ''

    if needs_attention:
        is_live = True
    status = '待人工确认' if needs_attention else ('运行中' if is_live else ('已完成' if conv.status in ('运行中', '已完成', '等待输出') else conv.status))
    row_cwd = row.get('cwd') or ''
    if conv.detected_cwd and (not row_cwd or conv.detected_cwd.startswith(row_cwd.rstrip('/') + '/')):
        best_cwd = conv.detected_cwd
    else:
        best_cwd = row_cwd or conv.detected_cwd
    is_agy_sub = bool(row.get('is_subagent')) or (not row.get('db_has_state') and conv.first_input_type == 'SYSTEM_MESSAGE')
    db_last_modified_at = float(row.get('db_last_modified_at') or 0.0)
    last_user_view_at = float(row.get('last_user_view_at') or 0.0)
    has_unread_completion = is_agy_completion_unread(
        status=status,
        is_running=is_live,
        is_subagent=is_agy_sub,
        db_last_modified_at=db_last_modified_at,
        last_user_view_at=last_user_view_at,
    )
    summary = {
        'id': sid,
        'title': clipped(row.get('db_title') or conversation_title(conv.prompt) or 'Agy 智能体任务', 512),
        'db_title': clipped(row.get('db_title') or '', 256),
        'raw_title': clipped(row.get('raw_title') or row.get('db_title') or '', 256),
        'cwd': clipped(best_cwd, 2048),
        'model': conv.model or 'Gemini (Agy)',
        'effort': conv.effort or 'high',
        'created_at': conv.run_started or row['created_at'],
        'updated_at': effective_last_update or recent_at,
        'recent_at': recent_at,
        'status': status,
        'attribution': 'agy',
        'attribution_reason': 'Antigravity 子代理会话' if is_agy_sub else 'Antigravity 本机智能体会话',
        'is_subagent': is_agy_sub,
        'parent_id': clipped(row.get('parent_id') or '', 128),
        'archived': False,
        'warning': conv.warning,
        'can_stop': False,
        'stop_token': '',
        'stop_reason': 'Agy 会话请在 Antigravity 窗口内管理。',
        'process_state': 'present' if is_live else 'exited',
        'stop_state': '',
        'is_running': is_live,
        'proc_beat': proc_beat,
        'needs_attention': needs_attention,
        'attention_reason': att_reason,
        'attention_detail': att_detail,
        'has_unread_completion': has_unread_completion,
        'last_user_view_at': last_user_view_at,
        'db_last_modified_at': db_last_modified_at,
    }
    enrich_telemetry(summary, conv, engine='agy')
    return summary
