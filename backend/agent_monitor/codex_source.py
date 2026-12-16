"""Read Codex desktop/CLI threads, Claude attribution and request/approval events."""
from collections import OrderedDict
from contextlib import closing
import heapq
import json
from pathlib import Path
import re
import shlex
import sqlite3
import time

from .history_io import clipped, conversation_title, extract_project_cwd, reverse_window, signature, text_content, timestamp
from .telemetry import count_codex_event, enrich_telemetry, finish_interval, start_codex_interval, summarize_task_title


UUID = re.compile(r"\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b")


def clean_codex_user_text(raw):
    text = str(raw or "").strip()
    match = re.search(r"<send_user_message_question_reply>\s*([\s\S]*?)\s*</send_user_message_question_reply>", text)
    if not match:
        return text, False
    try:
        items = json.loads(match.group(1))
        if isinstance(items, list):
            answers = [str(it.get("answer") or "").strip() for it in items if isinstance(it, dict) and str(it.get("answer") or "").strip()]
            if answers:
                return "用户确认：" + "；".join(answers), True
    except (ValueError, TypeError):
        pass
    return text, True


def is_injected_codex_user_text(text):
    s = str(text or "").lstrip()
    return s.startswith(("# AGENTS.md", "<environment_context>", "<permissions instructions>", "<INSTRUCTIONS>", "<external_codex_apps", "<codex_apps"))


class ClaudeIndex:
    """Bounded attribution hints from recent source files, rebuilt on changes."""
    def __init__(self, root):
        self.root = Path(root)
        self.files = {}
        self.ids = set()
        self.calls = []
        self.next_scan = 0

    def update(self):
        if time.monotonic() < self.next_scan: return
        self.next_scan = time.monotonic() + 4
        def candidates():
            for path in self.root.glob('**/*.jsonl'):
                try: yield (path.stat().st_mtime_ns, str(path), path)
                except OSError: continue
        paths = [entry[2] for entry in heapq.nlargest(32, candidates())]
        keep = {}
        for path in paths:
            try:
                stamp = signature(path)
                cached = self.files.get(path)
                if cached and cached[0] == stamp:
                    keep[path] = cached
                    continue
                ids, calls = set(), []
                records, _, _ = reverse_window(path)
                for _, line in records:
                    if line is None: continue
                    try: record = json.loads(line)
                    except (ValueError, UnicodeError, RecursionError): continue
                    if not isinstance(record, dict): continue
                    message = record.get('message', {})
                    if not isinstance(message, dict): continue
                    content = message.get('content', [])
                    if not isinstance(content, list): continue
                    for block in content:
                        if not isinstance(block, dict): continue
                        if block.get('type') == 'tool_result':
                            ids.update(UUID.findall(text_content(block.get('content')))[:128])
                        data = block.get('input', {})
                        command = data.get('command', '') if isinstance(data, dict) else ''
                        if block.get('type') == 'tool_use' and isinstance(command, str) and re.search(r"\bcodex\s+(?:exec|e)\b", command):
                            calls.append((timestamp(record.get('timestamp')), clipped(record.get('cwd',''),1024), clipped(command,2048)))
                            ids.update(UUID.findall(command)[:128])
                    if len(ids) >= 256 or len(calls) >= 64: break
                keep[path] = (stamp, set(sorted(ids)[:256]), calls[:64])
            except OSError: continue
        self.files = keep
        self.ids = set().union(*(value[1] for value in keep.values())) if keep else set()
        self.calls = sorted((call for value in keep.values() for call in value[2]), key=lambda x:x[0])

    def classify(self, row):
        if row['id'] in self.ids:
            return 'confirmed', 'Claude 记录中找到会话 ID'
        cwd = row.get('cwd', '')
        if re.search(r'(?:^|/)claude-\d+(?:/|$)', cwd):
            return 'confirmed', '来自 Claude 临时工作目录'
        created = row.get('created_at', 0)
        for when, root, command in reversed(self.calls):
            if -5 <= created - when <= 60 and ((root and (cwd == root or cwd.startswith(root.rstrip('/') + '/'))) or (cwd and cwd in command)):
                return 'probable', '根据 Claude 调用时间与目录匹配，来源为推断'
        if row.get('is_subagent'):
            return 'codex_subagent', 'Codex 多智能体协同子代理'
        if row.get('source') == 'vscode' or row.get('originator') == 'Codex Desktop':
            return 'codex_desktop', 'Codex Desktop 本机直接会话'
        return 'unknown', '近期来源记录未找到匹配，来源待确认'


def parse_codex_source(raw_source, thread_source='', model=''):
    """Return (allowed, is_subagent, parent_id, nickname, agent_path)."""
    t_src = str(thread_source or '').strip().lower()
    mdl = str(model or '').strip().lower()
    if t_src == 'guardian_review' or mdl == 'codex-auto-review':
        return False, False, '', '', ''
    if isinstance(raw_source, dict):
        sub = raw_source.get('subagent')
        if isinstance(sub, dict):
            if 'guardian' in sub or sub.get('other') == 'guardian':
                return False, False, '', '', ''
            spawn = sub.get('thread_spawn')
            if isinstance(spawn, dict):
                return (
                    True,
                    True,
                    str(spawn.get('parent_thread_id') or ''),
                    str(spawn.get('agent_nickname') or ''),
                    str(spawn.get('agent_path') or ''),
                )
            return False, False, '', '', ''
        return True, False, '', '', ''
    s = str(raw_source or '').strip()
    if not s or 'guardian' in s.lower():
        return False, False, '', '', ''
    if s.startswith('{'):
        try:
            parsed = json.loads(s)
            if isinstance(parsed, dict):
                return parse_codex_source(parsed, thread_source=thread_source, model=model)
        except ValueError:
            pass
        return False, False, '', '', ''
    if s in ('exec', 'vscode', 'cli', 'desktop'):
        return True, (t_src == 'subagent'), '', '', ''
    return False, False, '', '', ''


def format_codex_subagent_title(row, parent_titles):
    slug = str(row.get('agent_path') or '').rsplit('/', 1)[-1].strip()
    nick = str(row.get('agent_nickname') or '').strip()
    p_raw = parent_titles.get(str(row.get('parent_id') or ''), '')
    p_short = summarize_task_title(p_raw) if p_raw else ''
    sub_tag = f'子代理 {nick} ({slug})' if (nick and slug) else (f'子代理 {nick}' if nick else (f'子代理 ({slug})' if slug else '协同子代理'))
    return f'{p_short} · {sub_tag}' if p_short else f'Codex {sub_tag}'


def consume(conv, record):
    payload = record.get("payload", {})
    if not isinstance(payload, dict):
        return
    when = timestamp(record.get("timestamp"))
    conv.last_update = max(conv.last_update, when)
    rtype, ptype = record.get("type"), payload.get("type", "")
    if rtype == "session_meta":
        conv.canonical = payload.get("history_mode") == "paginated"
    elif rtype == "turn_context":
        conv.model = payload.get("model") or conv.model
        conv.effort = payload.get("effort") or payload.get("reasoning_effort") or conv.effort
    elif rtype == "event_msg":
        if ptype in ("task_started", "turn_started"):
            conv.status = "运行中"
            conv.run_started = when
        elif ptype in ("task_complete", "turn_complete", "turn_completed"):
            conv.status = "已完成"
        elif ptype in ("turn_aborted", "task_aborted"):
            conv.status = "已中断"
        elif ptype in ("task_failed", "turn_failed", "error"):
            conv.status = "发生错误"
            conv.put("error-" + str(conv.sequence), "activity", str(payload.get("message") or payload.get("error") or "执行错误"), when, "执行错误", "error")
        elif ptype in ("item_started", "item_completed", "item_updated"):
            conv.canonical = True
            conv.legacy.clear()
            conv.consume_item(payload.get("item", {}), when)
        elif ptype in ("user_message", "agent_message"):
            conv.put("legacy-" + str(conv.sequence + 1), "legacy-message", payload.get("message", ""), when,
                     "Claude 的任务" if ptype == "user_message" else "Codex", phase="user" if ptype == "user_message" else "assistant")
    elif rtype == "response_item":
        key = payload.get("id") or payload.get("call_id") or "legacy-" + str(conv.sequence + 1)
        if ptype == "message" and payload.get("role") in ("user", "assistant"):
            role = payload["role"]
            text = text_content(payload.get("content"))
            # Legacy model context also contains injected instructions: these are not conversation.
            if role == "user" and text.lstrip().startswith(("# AGENTS.md", "<environment_context>", "<permissions instructions>", "<INSTRUCTIONS>")):
                return
            conv.put(key, "legacy-message", text, when, "Claude 的任务" if role == "user" else "Codex",
                     phase="user" if role == "user" else payload.get("phase", "assistant"))
        elif ptype in ("function_call", "custom_tool_call"):
            conv.put(key, "legacy-activity", payload.get("input") or payload.get("arguments", ""), when, payload.get("name", "工具调用"), "started")
        elif ptype in ("function_call_output", "custom_tool_call_output"):
            output = payload.get("output", "")
            conv.put(key + "-output", "legacy-activity", output if isinstance(output, str) else json.dumps(output, ensure_ascii=False), when, "工具返回", "completed")


def consume_item(conv, item, when):
    if not isinstance(item, dict):
        return
    kind = re.sub(r"[_-]", "", item.get("type", "")).lower()
    key = item.get("id") or "event-" + str(conv.sequence + 1)
    if kind in ("usermessage", "agentmessage"):
        text = text_content(item.get("content")) or item.get("text", "")
        user = kind == "usermessage"
        is_reply = False
        if user:
            if is_injected_codex_user_text(text):
                return
            text, is_reply = clean_codex_user_text(text)
        phase = item.get("phase", "assistant") or "assistant"
        if phase == "FinalAnswer":
            phase = "final_answer"
        conv.put(key, "message", text, when, "Claude 的任务" if user else "Codex",
                 phase="user" if user else phase)
        if user and not is_reply and not conv.prompt:
            conv.prompt = text
    elif kind == "commandexecution":
        command = item.get("command", "")
        if isinstance(command, list):
            command = shlex.join(command)
        output = item.get("aggregated_output") or item.get("formatted_output") or "\n".join(x for x in (item.get("stdout"), item.get("stderr")) if x)
        detail = str(command) + ("\n\n" + output if output else "")
        conv.put(key, "activity", detail, when, "执行命令", item.get("status", "completed"))
    elif kind == "subagentactivity":
        apath = str(item.get("agent_path") or "").strip()
        akind = str(item.get("kind") or "activity").strip()
        label = {"started": "启动子代理", "completed": "子代理完成", "interacted": "子代理通信"}.get(akind, "子代理活动")
        title = f"{label}: {apath}" if apath else label
        safe = {k: v for k, v in item.items() if k not in ("id", "type") and v is not None}
        conv.put(key, "activity", json.dumps(safe, ensure_ascii=False, indent=2), when, title, "completed" if akind == "completed" else "in_progress")
    elif kind == "collabagenttoolcall":
        ctool = str(item.get("tool") or "wait").strip()
        title = "等待子代理汇总" if ctool == "wait" else f"子代理协同: {ctool}"
        safe = {k: v for k, v in item.items() if k not in ("id", "type") and v is not None}
        conv.put(key, "activity", json.dumps(safe, ensure_ascii=False, indent=2), when, title, item.get("status", "completed"))
    elif kind in ("websearch", "extension"):
        query = item.get("query") or item.get("action", {}).get("query") or ""
        conv.put(key, "activity", str(query), when, "搜索 / 扩展" if kind == "extension" else "搜索", item.get("status", "completed"))
    elif kind in ("mcptoolcall", "dynamictoolcall", "toolcall", "filechange", "plan", "error"):
        title = item.get("tool") or item.get("name") or {"filechange": "文件变更", "plan": "执行计划", "error": "执行错误"}.get(kind, "工具调用")
        safe = {k: v for k, v in item.items() if k not in ("id", "type")}
        conv.put(key, "activity", json.dumps(safe, ensure_ascii=False, indent=2), when, title, item.get("status", "completed"))
    # Reasoning/encrypted model context, system prompts and auth are deliberately excluded.


def consume_summary(summary, record):
    p = record.get('payload', {})
    if not isinstance(p, dict):
        return
    when = timestamp(record.get('timestamp'))
    count_codex_event(summary, when)
    summary.last_update = max(summary.last_update, when)
    kind, subtype = record.get('type'), p.get('type')
    if kind == 'session_meta':
        summary.canonical = p.get('history_mode') == 'paginated'
    elif kind == 'turn_context':
        summary.model = clipped(p.get('model') or summary.model, 256)
        summary.effort = clipped(p.get('effort') or p.get('reasoning_effort') or summary.effort, 128)
    elif kind == 'event_msg':
        if subtype in ('task_started', 'turn_started'):
            summary.has_lifecycle_events = True
            prev_status = summary.status
            summary.status, summary.run_started = '运行中', when
            summary.step_count += 1
            start_codex_interval(summary, when, prev_status)
        elif subtype in ('task_complete', 'turn_complete', 'turn_completed'):
            summary.has_lifecycle_events = True
            summary.status = '已完成'
            if summary.attention_reason != '等待回答提问':
                summary._clear_attention()
            finish_interval(summary, when)
        elif subtype in ('turn_aborted', 'task_aborted'):
            summary.has_lifecycle_events = True
            summary.status = '已中断'
            summary._clear_attention()
            finish_interval(summary, when)
        elif subtype in ('task_failed', 'turn_failed', 'error'):
            summary.status = '发生错误'
            if subtype in ('task_failed', 'turn_failed'):
                summary._clear_attention()
                summary.has_lifecycle_events = True
                finish_interval(summary, when)
        elif subtype in (
            'exec_approval_request',
            'apply_patch_approval_request',
            'mcp_tool_call_approval_request',
            'elicitation_request',
            'request_user_input',
        ):
            is_q = subtype in ('request_user_input', 'elicitation_request')
            reason_txt = '等待回答提问' if is_q else '等待审批命令或修改'
            cmd_val = p.get('command') or ''
            if isinstance(cmd_val, list):
                cmd_val = ' '.join(str(x) for x in cmd_val[:3])
            detail_txt = p.get('reason') or p.get('message') or cmd_val or p.get('call_id') or ''
            summary._set_attention(reason_txt, detail_txt or ('请回答智能体提问' if is_q else '请确认是否批准执行'))
        elif subtype == 'thread_settings_applied':
            ts = p.get('thread_settings')
            if isinstance(ts, dict):
                summary.model = clipped(ts.get('model') or summary.model, 256)
                summary.effort = clipped(ts.get('reasoning_effort') or summary.effort, 128)
        elif subtype in ('item_started', 'item_completed', 'item_updated'):
            summary.canonical = True
            item = p.get('item', {})
            if isinstance(item, dict):
                itype = re.sub(r'[_-]', '', str(item.get('type') or '')).lower()
                if itype == 'usermessage':
                    utext = (text_content(item.get('content')) or item.get('text', '')).strip()
                    if utext and not is_injected_codex_user_text(utext):
                        summary._clear_attention()
                        cleaned_u, is_reply = clean_codex_user_text(utext)
                        if not is_reply and cleaned_u:
                            if not summary.first_prompt:
                                summary.first_prompt = clipped(cleaned_u, 512)
                            summary.prompt = clipped(cleaned_u, 512)
                elif itype == 'agentmessage' and subtype == 'item_completed':
                    summary.step_count += 1
                    atext = (text_content(item.get('content')) or item.get('text', '')).strip()
                    if atext:
                        summary.agent_summary = clipped(atext, 360)
                elif itype == 'commandexecution':
                    if summary.attention_reason == '等待审批命令或修改':
                        summary._clear_attention()
                    if subtype == 'item_started':
                        summary.tool_count += 1
                    cmd = item.get('command', '')
                    if isinstance(cmd, list):
                        if len(cmd) >= 3 and str(cmd[1]) == '-lc':
                            first_ln = next((ln.strip() for ln in str(cmd[2]).splitlines() if ln.strip()), '')
                            cmd = first_ln or ' '.join(str(x) for x in cmd[:3])
                        else:
                            cmd = ' '.join(str(x) for x in cmd[:3])
                    summary.last_cmd = str(cmd).strip()
                    summary.last_tool = clipped('执行命令: ' + summary.last_cmd, 96)
                    det_cmd = extract_project_cwd(summary.last_cmd) or extract_project_cwd(item.get('cwd', ''))
                    if det_cmd and not summary.detected_cwd:
                        summary.detected_cwd = det_cmd
                elif itype == 'subagentactivity':
                    apath = str(item.get('agent_path') or '').strip()
                    akind = str(item.get('kind') or '').strip()
                    label = {'started': '启动子代理', 'completed': '子代理完成', 'interacted': '子代理通信'}.get(akind, '子代理活动')
                    summary.last_tool = clipped(f'{label}: {apath}' if apath else label, 96)
                elif itype == 'collabagenttoolcall':
                    ctool = str(item.get('tool') or 'wait').strip()
                    summary.last_tool = clipped('等待子代理汇总结果…' if ctool == 'wait' else f'子代理协同: {ctool}', 96)
                elif itype in ('websearch', 'mcptoolcall', 'dynamictoolcall', 'toolcall', 'filechange', 'plan', 'extension'):
                    if summary.attention_reason == '等待审批命令或修改':
                        summary._clear_attention()
                    if subtype == 'item_started':
                        summary.tool_count += 1
                    summary.last_tool = clipped(str(item.get('tool') or item.get('name') or item.get('query') or item.get('type') or '工具调用'), 96)
    elif kind == 'response_item':
        if subtype == 'configuration_update':
            r_eff = (p.get('reasoning') or {}).get('effort') if isinstance(p.get('reasoning'), dict) else ''
            if r_eff:
                summary.effort = clipped(r_eff, 128)
        elif subtype == 'message' and p.get('role') == 'user':
            utext = text_content(p.get('content')).strip()
            if utext and not is_injected_codex_user_text(utext):
                summary._clear_attention()
                cleaned_u, is_reply = clean_codex_user_text(utext)
                if not is_reply and cleaned_u:
                    if not summary.first_prompt:
                        summary.first_prompt = clipped(cleaned_u, 512)
                    if not summary.prompt:
                        summary.prompt = clipped(cleaned_u, 512)
        elif subtype in ('function_call', 'custom_tool_call'):
            summary.tool_count += 1
            tname = str(p.get('name') or '工具调用')
            if tname in ('request_user_input', 'request_user_input_async'):
                q_title = ''
                raw_args = p.get('arguments') or p.get('input') or ''
                try:
                    arg_obj = json.loads(raw_args) if isinstance(raw_args, str) else (raw_args if isinstance(raw_args, dict) else {})
                    qs = arg_obj.get('questions') if isinstance(arg_obj, dict) else None
                    if isinstance(qs, list) and qs and isinstance(qs[0], dict):
                        q_title = str(qs[0].get('title') or qs[0].get('header') or qs[0].get('question') or '')
                except (ValueError, TypeError):
                    q_title = ''
                summary._set_attention('等待回答提问', q_title or '请回答智能体发起的选择题')
                summary.last_tool = clipped('等待回答提问: ' + (q_title or '请确认选项'), 96)
            elif tname == 'exec':
                if summary.attention_reason == '等待审批命令或修改':
                    summary._clear_attention()
                inp = str(p.get('input') or '')
                cmd_m = re.search(r'cmd\s*:\s*"([^"\\]*(?:\\.[^"\\]*)*)"', inp)
                if cmd_m:
                    raw_c = cmd_m.group(1).replace('\\n', '\n').replace('\\"', '"')
                    first_ln = next((ln.strip() for ln in raw_c.splitlines() if ln.strip()), '')
                    if first_ln:
                        summary.last_cmd = first_ln
                        summary.last_tool = clipped('执行命令: ' + first_ln, 96)
                elif not summary.last_tool:
                    summary.last_tool = '执行命令'
            elif tname in ('wait_agent', 'send_message', 'spawn_agent'):
                summary.last_tool = {'wait_agent': '等待子代理完成…', 'send_message': '向子代理派发任务', 'spawn_agent': '派生并行子代理'}.get(tname, tname)
            else:
                summary.last_tool = clipped(tname, 96)
    if when > 0:
        summary.prev_event_ts = max(summary.prev_event_ts, when)


def database_rows(home):
    paths = list(home.glob('state_*.sqlite'))
    if not paths: return None
    path = max(paths, key=lambda p: int(re.search(r'state_(\d+)', p.name).group(1)))
    def read():
        with closing(sqlite3.connect(path.as_uri() + '?mode=ro', uri=True, timeout=1)) as conn:
            conn.row_factory = sqlite3.Row
            conn.execute('PRAGMA query_only=ON')
            columns = {r[1] for r in conn.execute('PRAGMA table_info(threads)')}
            wanted = ('id', 'rollout_path', 'cwd', 'title', 'name', 'first_user_message',
                      'source', 'thread_source', 'originator', 'agent_nickname', 'agent_path',
                      'model', 'reasoning_effort', 'created_at', 'updated_at', 'archived')
            fields = [x for x in wanted if x in columns]
            for r in conn.execute('SELECT ' + ','.join(fields) + ' FROM threads'):
                row = dict(r)
                allowed, is_sub, parent_id, nick, apath = parse_codex_source(
                    row.get('source', 'exec'), row.get('thread_source', ''), row.get('model', '')
                )
                if not allowed:
                    continue
                row['is_subagent'] = is_sub
                row['parent_id'] = parent_id
                row['agent_nickname'] = row.get('agent_nickname') or nick
                row['agent_path'] = row.get('agent_path') or apath
                yield row
    return read()

def file_rows(home):
    for directory in ('sessions', 'archived_sessions'):
        for path in (home / directory).glob('**/*.jsonl'):
            try:
                with path.open('rb') as stream:
                    record = json.loads(stream.readline(64 * 1024))
                p = record.get('payload', {})
                if record.get('type') != 'session_meta' or not isinstance(p, dict): continue
                allowed, is_sub, parent_id, nick, apath = parse_codex_source(
                    p.get('source'), p.get('thread_source', ''), p.get('model', '')
                )
                if not allowed: continue
                yield {'id': p.get('id') or p.get('session_id'), 'rollout_path': str(path),
                       'cwd': p.get('cwd',''), 'title': p.get('title', ''),
                       'source': p.get('source') if isinstance(p.get('source'), str) else 'subagent',
                       'originator': p.get('originator', ''),
                       'is_subagent': is_sub, 'parent_id': parent_id,
                       'agent_nickname': p.get('agent_nickname') or nick,
                       'agent_path': p.get('agent_path') or apath,
                       'created_at': timestamp(p.get('timestamp')),
                       'archived': directory == 'archived_sessions'}
            except (OSError, ValueError, AttributeError): continue


def select_rows(rows, home, exec_paths, shared_paths, pending, settled_shared):
    all_rows = list(rows)
    parent_titles = OrderedDict()
    for row in all_rows:
        sid = row.get('id')
        if not sid or row.get('is_subagent'):
            continue
        p_txt = str(row.get('name') or row.get('title') or row.get('first_user_message') or '').strip()
        if p_txt:
            parent_titles[sid] = clipped(p_txt, 160)
            while len(parent_titles) > 64:
                parent_titles.popitem(last=False)

    # Large thread tables (thousands of historical sessions) only need stat/resolve
    # on active/pending paths plus the newest inactive candidates; small tables keep full scans.
    if len(all_rows) > 64:
        active_paths = exec_paths | shared_paths
        active_names = {Path(p).name for p in active_paths}
        hot_rows = []
        cold_candidates = []
        for idx, row in enumerate(all_rows):
            sid = row.get('id')
            raw_path = row.get('rollout_path')
            if not sid or not raw_path:
                continue
            raw_str = str(raw_path)
            base_name = raw_str.rsplit('/', 1)[-1]
            if sid in pending or raw_str in active_paths or base_name in active_names:
                hot_rows.append(row)
            elif not row.get('is_subagent'):
                db_ts = max(timestamp(row.get('updated_at', 0)), timestamp(row.get('created_at', 0)))
                cold_candidates.append((db_ts, str(sid), idx, row))
        top_cold = [item[3] for item in heapq.nlargest(32, cold_candidates, key=lambda x: (x[0], x[1]))]
        candidate_rows = hot_rows + top_cold
    else:
        candidate_rows = all_rows

    active, recent = [], []
    for row in candidate_rows:
        sid = row.get('id')
        if not sid: continue
        path = Path(row['rollout_path']).resolve()
        if home not in path.parents or path.suffix != '.jsonl': continue
        try: modified = path.stat().st_mtime
        except OSError: modified = 0
        row['recent_at'] = max(modified, timestamp(row.get('updated_at',0)), timestamp(row.get('created_at',0)))
        row['rollout_path'] = str(path)
        is_sub = bool(row.get('is_subagent'))
        path_str = str(path)
        in_exec = path_str in exec_paths or sid in pending
        in_shared = not in_exec and path_str in shared_paths
        if in_shared:
            settled = settled_shared.get(path_str)
            if settled is not None:
                try:
                    if settled == signature(path):
                        in_shared = False
                except OSError:
                    in_shared = False
        if in_exec or in_shared:
            active.append(row)
        elif not is_sub:
            recent.append(row)
            recent.sort(key=lambda r:(r['recent_at'],r['id']), reverse=True)
            del recent[10:]
    return active + recent, parent_titles


def summarize_session(row, conv, only_shared, settled_shared, parent_titles, claude, controller):
    sid, path = row['id'], Path(row['rollout_path'])
    path_str = str(path)
    codex_waiting_input = bool(conv.ready and conv.pending_attention and (time.time() - row['recent_at']) < 7200)
    if only_shared and conv.ready and not conv.tail.skipped:
        if conv.status in ('已完成', '已中断', '发生错误') and not codex_waiting_input:
            settled_shared[path_str] = conv.stamp
            settled_shared.move_to_end(path_str)
        elif not codex_waiting_input and row.get('source', 'exec') != 'exec' and conv.status in ('运行中', '等待输出') and 0 < row['recent_at'] < time.time() - 1800:
            conv.status = '已完成'
            settled_shared[path_str] = conv.stamp
            settled_shared.move_to_end(path_str)
        while len(settled_shared) > 256:
            settled_shared.popitem(last=False)
    attribution, reason = claude.classify(row)
    is_sub = bool(row.get('is_subagent'))
    raw_name = str(row.get('name') or '').strip()
    if is_sub and not raw_name and not str(row.get('title') or '').strip():
        resolved_title = format_codex_subagent_title(row, parent_titles)
        db_title = resolved_title
    else:
        resolved_title = raw_name or conversation_title(conv.prompt or row.get('title','') or row.get('first_user_message','')) or '新的 Codex 调用'
        db_title = raw_name if (raw_name and len(raw_name) <= 28) else ''
    row_cwd = row.get('cwd') or ''
    if conv.detected_cwd and (not row_cwd or re.search(r'/Documents/(?:Codex|ChatGPT)/', row_cwd)):
        best_cwd = conv.detected_cwd
    else:
        best_cwd = row_cwd or conv.detected_cwd
    summary = {'id':sid, 'title':clipped(resolved_title,512), 'db_title':clipped(db_title,256),
               'cwd':clipped(best_cwd,2048), 'model':conv.model or clipped(row.get('model') or '等待模型信息',256),
               'effort':conv.effort or clipped(row.get('reasoning_effort') or '',128),
               'created_at':row.get('created_at',0), 'updated_at':conv.last_update, 'recent_at':row['recent_at'],
               'status':conv.status, 'attribution':attribution, 'attribution_reason':reason,
               'is_subagent':is_sub, 'parent_id':clipped(row.get('parent_id') or '', 128),
               'archived':bool(row.get('archived')), 'warning':conv.warning,
               'needs_attention':False, 'attention_reason':'', 'attention_detail':''}
    if not codex_waiting_input and conv.status == '运行中' and time.time()-conv.last_update > 90:
        summary['status']='等待输出'
    ctrl_status = '运行中' if codex_waiting_input else (conv.status if conv.ready else '等待输出')
    summary.update(controller.inspect(sid,path,conv.run_started,ctrl_status))
    if not conv.ready:
        summary['status'] = '等待输出'
    if not conv.ready or conv.tail.skipped:
        summary.update(can_stop=False, stop_token='', stop_reason='记录状态尚未完整核对，暂不能安全停止 Agent。')
    if summary['stop_state'] in ('pending','stopped'):
        summary['status']='正在停止' if summary['stop_state']=='pending' else '已停止'
    elif summary['process_state'] in ('missing','unknown'):
        summary['status']='未找到进程' if summary['process_state']=='missing' else '状态待确认'
    elif codex_waiting_input and summary['process_state']=='present':
        summary['status']='待人工确认'
        summary['needs_attention']=True
        summary['attention_reason']=conv.attention_reason or '等待人工确认'
        summary['attention_detail']=conv.attention_detail
    summary['is_running'] = summary['status'] in ('运行中','等待输出','正在停止','待人工确认') and (summary['process_state']=='present' or summary['stop_state']=='pending')
    enrich_telemetry(summary, conv, engine='codex')
    return summary
