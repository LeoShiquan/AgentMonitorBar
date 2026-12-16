"""Display roles, titles, progress and active execution time for all engines."""
from pathlib import Path
import re
import time


ROLE_PROFILES = (
    (
        "文档员",
        "📝",
        ("读资料", "理脉络", "写正文", "校细节"),
        re.compile(r"readme|文档|手册|说明|总结|复盘|翻译|校对|报告|guide|docs|changelog|wiki", re.I),
    ),
    (
        "测试员",
        "🧪",
        ("建用例", "跑回归", "查失败", "出结果"),
        re.compile(r"测试|单测|回归|压测|基准|benchmark|pytest|unittest|jest|vitest|e2e|qa|ci|流水线", re.I),
    ),
    (
        "视觉师",
        "🎨",
        ("定规范", "调样式", "磨细节", "出切图"),
        re.compile(r"样式|css|主题|配色|图标|动画|ui|ux|figma|swiftui|canvas|3d|three\.js|视觉|界面|布局", re.I),
    ),
    (
        "调研员",
        "🔍",
        ("采信息", "比方案", "验可行", "出结论"),
        re.compile(r"调研|选型|对比|搜索|分析|评估|竞品|排查|诊断|定位|benchmark|research|compare", re.I),
    ),
    (
        "架构师",
        "🛠️",
        ("读上下文", "定方案", "改代码", "跑验证"),
        re.compile(r"架构|重构|接口|api|后端|前端|插件|脚本|集成|迁移|同步|数据库|sqlite|监控|性能", re.I),
    ),
)


def classify_role(title, prompt, cwd):
    combined = f"{title or ''}\n{prompt or ''}\n{cwd or ''}"
    for role, icon, stages, pattern in ROLE_PROFILES:
        if pattern.search(combined):
            return role, icon, list(stages)
    return "架构师", "🛠️", ["读上下文", "定方案", "改代码", "跑验证"]


def summarize_task_title(title, conv=None, cwd=""):
    first_p = getattr(conv, "first_prompt", "") if conv else ""
    latest_p = getattr(conv, "prompt", "") if conv else ""
    agent_s = getattr(conv, "agent_summary", "") if conv else ""
    source = str(title or latest_p or first_p or "").strip()
    if re.search(r"[？?]|^(?:我有个疑问|为什么|怎么回事|现在都|可以|对$)", source) and agent_s:
        source = agent_s
    text = re.sub(r"\[([^\]]+)\]\(file://[^)]+\)", r"\1", source)
    text = text.replace("**", "").replace("`", "")
    text = re.sub(
        r"^(?:#+\s*)?(?:任务[:：]\s*|你的任务[:：]\s*|你负责|请帮我|请核对|请你|请|我们需要|先帮我)",
        "",
        text.strip(),
    )
    text = re.sub(r"（[^）]{9,}）|\([^)]{9,}\)", "", text)
    text = re.split(r"[。；！？\n]", text)[0].strip()
    if "，" in text and len(text) > 22:
        parts = [p.strip() for p in text.split("，") if p.strip()]
        text = parts[1] if len(parts) > 1 and len(parts[0]) < 8 else parts[0]
    return (text[:25] + "…") if len(text) > 26 else (text or "未命名任务")


def short_task_title(title, conv=None, cwd=""):
    return summarize_task_title(title, conv=conv, cwd=cwd)


def target_badge(cwd):
    if not cwd:
        return "本机工作区"
    cwd_s = str(cwd)
    if re.search(r"/Documents/Codex/\d{4}-\d{2}-\d{2}/", cwd_s):
        return "Codex 工作区"
    skip = {
        "/",
        "Users",
        "home",
        Path.home().name,
        "Volumes",
        "project",
        "projects",
        "workspace",
        "workspaces",
        "repos",
    }
    parts = [p for p in Path(cwd_s).parts if p not in skip]
    if not parts:
        return Path(cwd_s).name or "本机工作区"
    if len(parts) >= 2:
        return f"{parts[-2]}/{parts[-1]}"
    return parts[-1]


def enrich_telemetry(summary, conv, engine="codex"):
    db_title = str(summary.get("db_title") or "").strip()
    if engine == "agy" and db_title:
        summary["title"] = db_title
        short_title = (
            db_title
            if len(db_title) <= 64
            else summarize_task_title(db_title, conv=conv, cwd=summary.get("cwd", ""))
        )
    elif db_title and re.search(r"[\u4e00-\u9fff]", db_title):
        short_title = db_title
        summary["title"] = db_title
    else:
        short_title = summarize_task_title(
            summary.get("title", ""), conv=conv, cwd=summary.get("cwd", "")
        )
        if engine == "agy" and short_title and not str(summary.get("title") or "").strip():
            summary["title"] = short_title
    role_ctx = f"{short_title}\n{conv.prompt}\n{getattr(conv, 'agent_summary', '')}\n{getattr(conv, 'last_cmd', '')}"
    role, role_icon, stages = classify_role(
        summary.get("title", ""), role_ctx, summary.get("cwd", "")
    )
    status = summary.get("status", "")
    if status == "已完成":
        progress = 100
        active_stage = 3
    else:
        score = conv.step_count * 7 + conv.tool_count * 5
        progress = min(94, max(12, int(15 + 79 * (1 - 1 / (1 + score / 28.0)))))
        active_stage = 0 if progress < 30 else (1 if progress < 58 else (2 if progress < 84 else 3))
    summary.setdefault("needs_attention", False)
    summary.setdefault("attention_reason", "")
    summary.setdefault("attention_detail", "")
    summary.setdefault("has_unread_completion", False)
    summary.setdefault("last_user_view_at", 0.0)
    summary.setdefault("db_last_modified_at", 0.0)
    if summary.get("needs_attention"):
        att_reason = summary.get("attention_reason") or "等待人工确认"
        att_detail = summary.get("attention_detail") or ""
        live_beat = (
            f"⚠️ {att_reason} · {att_detail}" if att_detail else f"⚠️ {att_reason} · 点击前往确认"
        )
    elif status == "已完成":
        live_beat = "任务已完成 · 输出已落盘"
    elif summary.get("proc_beat"):
        live_beat = summary["proc_beat"]
    elif conv.last_tool:
        live_beat = conv.last_tool
    elif status == "运行中":
        live_beat = "正在推理与执行任务…"
    else:
        live_beat = status or "等待输出"
    now = time.time()
    is_running = bool(summary.get("is_running"))
    first_ts = (
        getattr(conv, "first_ts", 0)
        or getattr(conv, "turn_started", 0)
        or conv.run_started
        or summary.get("created_at")
        or 0
    )
    last_ts = max(conv.last_update or 0, summary.get("updated_at") or 0) or summary.get("recent_at") or 0
    live_now = now if first_ts >= 1000000000 else max(last_ts, first_ts)

    has_lifecycle = getattr(conv, "has_lifecycle_events", False) or engine == "agy"
    if has_lifecycle:
        total_elapsed = float(getattr(conv, "accum_elapsed", 0.0))
        active_since = getattr(conv, "active_since", 0)
        if active_since > 0:
            end_point = max(live_now, last_ts) if is_running else max(active_since, last_ts)
            total_elapsed += max(0.0, end_point - active_since)
        elif is_running:
            anchor = getattr(conv, "last_end_ts", 0) or last_ts or first_ts
            if anchor > 0 and 0 <= (live_now - anchor) < 7200:
                total_elapsed += max(0.0, live_now - anchor)
    else:
        total_elapsed = float(getattr(conv, "legacy_elapsed", 0.0))
        if is_running and last_ts > 0 and 0 <= (live_now - last_ts) < 7200:
            total_elapsed += max(0.0, live_now - last_ts)

    if total_elapsed <= 0 and first_ts > 0:
        if is_running:
            total_elapsed = max(0.0, live_now - first_ts)
        elif last_ts > first_ts and (last_ts - first_ts) <= 3600:
            total_elapsed = float(last_ts - first_ts)

    if 0 < total_elapsed < 1:
        elapsed_sec = 1
    else:
        elapsed_sec = max(0, int(round(total_elapsed)))

    started_at = int(first_ts or summary.get("recent_at") or 0)
    ended_at = 0 if is_running else int(last_ts or started_at or 0)
    elapsed_synced_at = int(now) if (is_running and first_ts >= 1000000000) else 0
    summary.update(
        engine=engine,
        role=role,
        role_icon=role_icon,
        short_title=short_title,
        target=target_badge(summary.get("cwd", "")),
        progress=progress,
        stages=stages,
        active_stage=active_stage,
        live_beat=live_beat,
        elapsed_sec=elapsed_sec,
        started_at=started_at,
        ended_at=ended_at,
        elapsed_synced_at=elapsed_synced_at,
        run_started=int(started_at or 0),
        step_count=conv.step_count,
        tool_count=conv.tool_count,
    )


def count_codex_event(summary, when):
    """Accumulate nearby events in logs that lack explicit run boundaries."""
    if when > 0:
        if not summary.first_ts:
            summary.first_ts = when
        if summary.prev_event_ts > 0 and 0 <= (when - summary.prev_event_ts) <= 1800:
            summary.legacy_elapsed += when - summary.prev_event_ts


def start_codex_interval(summary, when, prev_status):
    if when > 0:
        if not summary.turn_started:
            summary.turn_started = when
        if summary.active_since > 0:
            anchor = summary.prev_event_ts or summary.active_since
            if prev_status == "发生错误" or (when - anchor) > 300:
                summary.accum_elapsed += max(0.0, anchor - summary.active_since)
                summary.active_since = when
        else:
            summary.active_since = when


def start_agy_interval(summary, when, rtype, finished_ids):
    """Join completion callbacks to their original active interval."""
    if when > 0:
        if (
            summary.active_since > 0
            and rtype == "USER_INPUT"
            and summary.prev_event_ts > 0
            and (when - summary.prev_event_ts) > 1800
        ):
            summary.accum_elapsed += max(0.0, summary.prev_event_ts - summary.active_since)
            summary.active_since = when
        elif summary.active_since == 0:
            if (
                rtype == "SYSTEM_MESSAGE"
                and finished_ids
                and summary.last_end_ts > 0
                and 0 < (when - summary.last_end_ts) < 14400
            ):
                summary.accum_elapsed += when - summary.last_end_ts
            summary.active_since = when
        if rtype == "USER_INPUT" or not summary.turn_started:
            summary.turn_started = when


def finish_interval(summary, when):
    """Accumulate only the active interval ending at this lifecycle event."""
    if summary.active_since > 0 and when >= summary.active_since:
        summary.accum_elapsed += when - summary.active_since
        summary.last_end_ts = when
        summary.active_since = 0
