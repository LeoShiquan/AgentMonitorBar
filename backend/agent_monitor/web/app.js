'use strict';
const $ = id => document.getElementById(id);
const state = {
  sessions: [],
  selected: null,
  scope: 'all',
  statusFilter: 'all',
  engineFilter: 'all',
  roleFilter: 'all',
  view: 'messages',
  snapshot: null,
  tag: null,
  stopped: false,
  stopCandidate: null,
  stopping: null,
  cursor: '',
  pageTrail: [],
  pageEpoch: 0,
  inspectorOpen: false,
  demoMode: false,
  demoStartSec: 0,
  sgMode: 'dag',
  sgScope: 'focus',
  sgSelectedSkill: '',
  sgPinnedSkill: false,
  sgData: null,
  sgTag: null,
  sgLoading: false
};

const DEMO_SESSIONS = [
  {id: 'demo-agy-1', is_running: true, engine: 'agy', role: '架构师', role_icon: '🛠️', title: '核心同步引擎重构与端到端回归测试', short_title: '核心同步引擎重构与回归测试', target: 'sync-engine', model: 'Gemini 4 Pro', effort: 'high', status: '待人工确认', needs_attention: true, attention_reason: '等待命令审批', attention_detail: '申请执行数据库迁移回归脚本', attribution: 'agy', progress: 74, stages: ['读上下文', '定方案', '改代码', '跑验证'], active_stage: 2, live_beat: '⚠️ 等待命令审批 · 申请执行数据库迁移回归脚本', elapsed_sec: 1122, tool_count: 22, recent_at: Math.floor(Date.now() / 1000)},
  {id: 'demo-codex-1', is_running: true, engine: 'codex', role: '测试员', role_icon: '🧪', title: '批量并发队列压测与内存泄漏回归验证', short_title: '并发队列压测与回归验证', target: 'worker-queue', model: 'gpt-5.4', effort: 'high', status: '运行中', attribution: 'confirmed', progress: 62, stages: ['建用例', '跑回归', '查失败', '出结果'], active_stage: 1, live_beat: 'pytest: 148/190 passed · 正在检查高并发连接池', elapsed_sec: 486, tool_count: 14, recent_at: Math.floor(Date.now() / 1000)},
  {id: 'demo-agy-2', is_running: true, engine: 'agy', role: '调研员', role_icon: '🔍', title: '开源日志采集方案对比与资源开销选型', short_title: '开源日志采集方案对比与选型', target: 'observability-lab', model: 'Gemini 4 Pro', effort: 'high', status: '运行中', attribution: 'agy', progress: 86, stages: ['采信息', '比方案', '验可行', '出结论'], active_stage: 2, live_beat: '汇总三套方案的内存占用与 P99 延迟对比表', elapsed_sec: 378, tool_count: 16, recent_at: Math.floor(Date.now() / 1000)},
  {id: 'demo-codex-2', is_running: true, engine: 'codex', role: '架构师', role_icon: '🛠️', title: 'WebSocket 断线重连状态机与退避策略优化', short_title: 'WebSocket 断线重连策略优化', target: 'realtime-gateway', model: 'gpt-5.4', effort: 'high', status: '运行中', attribution: 'confirmed', progress: 51, stages: ['读上下文', '定方案', '改代码', '跑验证'], active_stage: 2, live_beat: 'edit_file: reconnect.ts · 补齐指数退避单测', elapsed_sec: 295, tool_count: 11, recent_at: Math.floor(Date.now() / 1000)},
  {id: 'demo-agy-3', is_running: true, engine: 'agy', role: '视觉师', role_icon: '🎨', title: '深浅双主题状态徽章与高对比度圆角精修', short_title: '深浅双主题图标与状态色精修', target: 'design-system', model: 'Gemini 4 Pro', effort: 'medium', status: '运行中', attribution: 'agy', progress: 44, stages: ['定规范', '调样式', '磨细节', '出切图'], active_stage: 1, live_beat: '校准浅色与深色壁纸下的状态胶囊描边', elapsed_sec: 189, tool_count: 9, recent_at: Math.floor(Date.now() / 1000)}
];
const cards = {messages: new Map(), activity: new Map()};
let savedReading = {}, pendingReading = null, newContent = new Set(), newerRecords = false, readingTimer = null;
let layout = {width: 300, focused: false};

try {
  const saved = JSON.parse(localStorage.getItem('monitor-workspace-v1') || '{}');
  if (Number.isFinite(saved.width)) layout.width = Math.max(220, Math.min(520, saved.width));
  layout.focused = saved.focused === true;
  if (saved.reading && typeof saved.reading === 'object' && !Array.isArray(saved.reading)) savedReading = saved.reading;
} catch {}

function saveReading() {
  if (state.selected && !pendingReading) {
    savedReading[state.selected] = {
      view: state.view,
      cursor: state.cursor,
      pageTrail: state.pageTrail.slice(-100),
      scrollTop: Math.max(0, $('stream').scrollTop),
      follow: $('follow').checked,
      at: Date.now()
    };
  }
  const recent = Object.entries(savedReading).sort((a, b) => (b[1]?.at || 0) - (a[1]?.at || 0)).slice(0, 24);
  savedReading = Object.fromEntries(recent);
  try { localStorage.setItem('monitor-workspace-v1', JSON.stringify({...layout, reading: savedReading})); } catch {}
}

function applyLayout() {
  $('monitor-workspace').style.setProperty('--session-width', `${layout.width}px`);
  $('monitor-workspace').classList.toggle('reading-focus', layout.focused);
  $('session-width').value = String(layout.width);
  $('session-width-value').textContent = `${layout.width} px`;
  $('session-resizer').setAttribute('aria-valuenow', String(layout.width));
  $('focus-reading').textContent = layout.focused ? '显示会话栏' : '专注正文';
  $('focus-reading').setAttribute('aria-pressed', String(layout.focused));
}

function setInspectorOpen(open) {
  state.inspectorOpen = Boolean(open);
  if ($('hudWall')) $('hudWall').hidden = state.inspectorOpen;
  if ($('monitor-workspace')) $('monitor-workspace').hidden = !state.inspectorOpen;
  if ($('toggleInspectorBtn')) {
    $('toggleInspectorBtn').textContent = state.inspectorOpen ? '返回大屏监控墙' : '对话与日志抽屉';
  }
}

function updateNewContent() {
  $('new-content').hidden = !newContent.size && !newerRecords;
  $('new-content').textContent = newContent.size
    ? `本页新增 ${newContent.size} 条 · 返回最新查看`
    : newerRecords ? '有新记录 · 返回最新查看' : '';
}

function clearNewContent() {
  newContent.clear();
  newerRecords = false;
  updateNewContent();
}

const stamp = (time, full = false) => time
  ? new Date(time * 1000).toLocaleString('zh-CN', full
      ? {month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit'}
      : {hour: '2-digit', minute: '2-digit', second: '2-digit'})
  : '等待记录';

const badge = value => ({
  agy: '✦ Antigravity · 本机智能体',
  codex_desktop: '⌘ Codex · 桌面端会话',
  codex_subagent: '⌘ Codex · 协同子代理',
  confirmed: 'Claude · 已确认',
  probable: 'Claude · 来源推断',
  unknown: '来源待确认'
})[value] || '来源待确认';

const progressStatus = value => ({
  in_progress: '进行中',
  InProgress: '进行中',
  started: '进行中',
  completed: '已完成',
  Completed: '已完成',
  failed: '失败',
  Failed: '失败',
  error: '错误',
  declined: '未执行'
})[value] || value || '已记录';

function liveElapsedSec(s) {
  let sec = Math.max(0, Math.floor(Number(s?.elapsed_sec || 0)));
  if (s?.is_running) {
    const nowSec = Math.floor(Date.now() / 1000);
    if (s.elapsed_synced_at && s.elapsed_synced_at > 1000000000) {
      sec += Math.max(0, nowSec - Number(s.elapsed_synced_at));
    } else if (s.run_started && s.run_started > 1000000000) {
      const live = nowSec - Number(s.run_started);
      if (live > sec) sec = live;
    }
  }
  return sec;
}

function formatDuration(totalSec, compact = false) {
  const sec = Math.max(0, Math.floor(Number(totalSec || 0)));
  if (sec < 60) return `${sec}秒`;
  const pad2 = n => String(n).padStart(2, '0');
  if (sec < 3600) {
    const m = Math.floor(sec / 60);
    const s = sec % 60;
    return compact && m >= 10 && s === 0 ? `${m}分钟` : `${m}分${pad2(s)}秒`;
  }
  const h = Math.floor(sec / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  if (h >= 24) {
    const d = Math.floor(h / 24);
    const remH = h % 24;
    return compact ? `${d}天${remH}小时` : `${d}天${remH}小时${pad2(m)}分`;
  }
  return compact ? `${h}小时${pad2(m)}分` : `${h}小时${pad2(m)}分${pad2(s)}秒`;
}

function durationLabel(s, compact = false) {
  const sec = liveElapsedSec(s);
  return `${s?.is_running ? '已执行' : '耗时'} ${formatDuration(sec, compact)}`;
}

function smartStamp(ts) {
  if (!ts) return '';
  const d = new Date(ts * 1000);
  const now = new Date();
  const sameDay = d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
  return stamp(ts, !sameDay);
}

function node(tag, className, text) {
  const n = document.createElement(tag);
  if (className) n.className = className;
  if (text != null) n.textContent = text;
  return n;
}

function connection(ok, text) {
  $('connection').classList.toggle('error', !ok);
  $('connectionText').textContent = text;
}

async function request(path, options = {}) {
  const response = await fetch(path, {
    ...options,
    signal: AbortSignal.timeout(8000),
    headers: {'X-Viewer-Key': window.VIEWER_KEY, ...options.headers}
  });
  if (response.status === 304) return null;
  if (response.status === 403) {
    location.reload();
    throw new Error('查看器已重新启动，正在恢复连接。');
  }
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new Error(body.error || `读取失败（${response.status}），请刷新窗口。`);
  }
  return {data: await response.json(), tag: response.headers.get('ETag')};
}

function filtered() {
  const q = $('search').value.trim().toLowerCase();
  return state.sessions.filter(s =>
    (state.scope === 'all' || s.attribution !== 'unknown') &&
    (state.statusFilter === 'all' || (state.statusFilter === 'running' ? s.is_running : !s.is_running)) &&
    (state.engineFilter === 'all' || (s.engine || 'codex') === state.engineFilter) &&
    (state.roleFilter === 'all' || (s.role || '架构师') === state.roleFilter) &&
    `${s.title} ${s.short_title || ''} ${s.cwd} ${s.model} ${s.role || ''}`.toLowerCase().includes(q)
  );
}

function needsAttention(s) {
  return Boolean(s && (s.needs_attention || s.status === '待人工确认'));
}

function hasUnreadCompletion(s) {
  return Boolean(s && !s.is_running && s.status === '已完成' && s.has_unread_completion);
}

function buildPodNode(s) {
  const engine = s.engine || 'codex';
  const isAttention = needsAttention(s);
  const isWarn = isAttention || s.status === '发生错误' || s.status === '状态待确认';
  const podClass = `pod engine-${engine}${isWarn ? ' state-warn' : ''}${isAttention ? ' state-attention' : ''}`;
  const pod = node('article', podClass);
  const durText = durationLabel(s);
  const startClock = smartStamp(s.started_at || s.run_started);
  pod.dataset.id = s.id;
  pod.title = `${s.title}\n执行时长：${durText}${startClock ? `（${startClock} 开始）` : ''}\n目录：${s.cwd || '本机'}\n${isAttention ? `待人工确认：${s.attention_reason || '等待确认'}${s.attention_detail ? ' · ' + s.attention_detail : ''}\n` : ''}点击打开实时对话与工具抽屉`;
  pod.addEventListener('click', () => {
    if (String(s.id).startsWith('demo-')) {
      toggleDemoMode(false);
      return;
    }
    select(s.id);
    setInspectorOpen(true);
  });

  // 1. Header: Role Avatar + Role/Engine + Short Title + Target Badge
  const head = node('div', 'pod-head');
  const cluster = node('div', 'persona-cluster');
  const avatar = node('div', 'persona-avatar', s.role_icon || '🛠️');
  const info = node('div', 'persona-info');
  const roleTag = node('div', 'persona-role-tag');
  roleTag.append(
    node('span', '', s.role || '架构师'),
    node('span', 'engine-chip', engine === 'agy' ? '✦ AGY' : '⌘ CODEX'),
    node('span', 'engine-chip', s.model || 'Model')
  );
  const titleEl = node('div', 'pod-title', s.short_title || s.title || '智能体任务');
  info.append(roleTag, titleEl);
  cluster.append(avatar, info);
  const targetEl = node('span', 'pod-target', s.target || '本机工作区');
  head.append(cluster, targetEl);

  // 2. Giant Progress % + State Pill + Live Execution Duration + Step Ratio
  const pct = Number.isFinite(s.progress) ? s.progress : (s.status === '已完成' ? 100 : 48);
  const activeStage = Number.isFinite(s.active_stage) ? s.active_stage : (pct >= 100 ? 3 : Math.min(3, Math.floor(pct / 26)));
  const telemetry = node('div', 'pod-telemetry');
  const giantPct = node('div', 'pod-giant-pct');
  giantPct.append(node('span', '', String(pct)), node('span', 'sym', '%'));

  const stateCol = node('div', 'pod-state-col');
  const pillRow = node('div', 'pod-pill-row');
  const pillState = isWarn ? 'warn' : (s.is_running ? 'running' : 'done');
  const statePill = node('span', `state-pill ${pillState}`);
  const stateLabel = isAttention ? `⚠️ ${s.attention_reason || '待人工确认'}` : (s.status || '运行中');
  statePill.append(node('span', 'state-dot'), node('span', '', stateLabel));
  const durationPill = node('span', `pod-duration-pill${s.is_running ? ' live' : ''}`, `⏱ ${durText}`);
  pillRow.append(statePill, durationPill);
  const stepRatio = node('span', 'pod-step-ratio', `阶段 ${activeStage + 1}/4 · ${s.tool_count || 0} 次调用`);
  stateCol.append(pillRow, stepRatio);
  telemetry.append(giantPct, stateCol);

  // 3. 20-Segment Glowing LED Energy Bar
  const segBar = node('div', 'seg-bar');
  const filledCount = Math.max(1, Math.min(20, Math.round((pct / 100) * 20)));
  for (let i = 0; i < 20; i++) {
    const isHead = s.is_running && i === filledCount - 1 && pct < 100;
    const cls = i < filledCount ? (isHead ? 'seg on head' : 'seg on') : 'seg';
    segBar.append(node('span', cls));
  }

  // 4. Live Action Beat + Start & Update Timestamps
  const beatStrip = node('div', 'beat-strip');
  const beatAction = node('div', 'beat-action');
  beatAction.append(node('span', 'beat-chevron', '▸'), node('span', '', s.live_beat || s.status || '正在执行…'));
  const timeDetail = startClock ? `${startClock} 开始 · 更新 ${stamp(s.recent_at)}` : `${durText} · ${stamp(s.recent_at)}`;
  const beatTime = node('span', 'beat-time', timeDetail);
  beatStrip.append(beatAction, beatTime);

  // 5. 4-Stage Light Track
  const stages = Array.isArray(s.stages) && s.stages.length === 4
    ? s.stages
    : ['读上下文', '定方案', '改代码', '跑验证'];
  const stageTrack = node('div', 'stage-track');
  stages.forEach((label, idx) => {
    const isDone = pct >= 100 || idx < activeStage;
    const isActive = pct < 100 && idx === activeStage;
    const stClass = isDone ? 'st-node done' : (isActive ? 'st-node active' : 'st-node');
    const prefix = isDone ? '✓ ' : (isActive ? '● ' : '○ ');
    stageTrack.append(node('div', stClass, prefix + label));
  });

  pod.append(head, telemetry, segBar, beatStrip, stageTrack);

  const sg = s.skill_graph;
  if (sg && sg.active) {
    const sgStrip = node('div', 'pod-skill-strip');
    sgStrip.title = '点击打开抽屉并查看该任务的实时 Skill Graph 拓扑与内部步骤进度';
    const sgMain = node(
      'span',
      'pod-skill-main',
      `🗺️ ${sg.lineTitle || '技能流'} ▸ ${sg.currentStepLabel || '已激活'}`
    );
    sgStrip.append(sgMain);
    if (sg.warningCount > 0) {
      sgStrip.append(node('span', 'pod-skill-warn', `⚠️ ${sg.warningCount} 项漏读`));
    } else {
      sgStrip.append(node('span', 'pod-skill-jump', '拓扑透视 →'));
    }
    sgStrip.addEventListener('click', event => {
      event.stopPropagation();
      if (String(s.id).startsWith('demo-')) {
        toggleDemoMode(false);
        return;
      }
      select(s.id);
      setInspectorOpen(true);
      setView('skillGraph');
    });
    pod.append(sgStrip);
  }
  return pod;
}

const SQUAD_ROLES = [
  {role: '架构师', icon: '🛠️', stages: '读上下文 · 定方案 · 改代码 · 跑验证'},
  {role: '考据员', icon: '📜', stages: '读稿子 · 查史料 · 判边界 · 写报告'},
  {role: '剪辑师', icon: '🎞️', stages: '对齐词 · 排镜头 · 压音轨 · 出成片'},
  {role: '视觉师', icon: '🎨', stages: '拆镜头 · 生画面 · 检接缝 · 落素材'},
  {role: '调研员', icon: '🔍', stages: '采数据 · 生样本 · 做对比 · 出结论'}
];

function svgEl(tag, attrs = {}) {
  const el = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, String(v));
  return el;
}

function toggleDemoMode(force) {
  state.demoMode = typeof force === 'boolean' ? force : !state.demoMode;
  state.demoStartSec = state.demoMode ? Math.floor(Date.now() / 1000) : 0;
  if ($('demoModeBtn')) {
    $('demoModeBtn').textContent = state.demoMode ? '⚡ 退出满载演示' : '⚡ 满载演示';
    $('demoModeBtn').classList.toggle('primary', state.demoMode);
  }
  renderHud();
  scheduleLiveClock();
}

function buildStandbyStage(matches) {
  const stage = node('div', 'standby-stage');

  // 1. Left Wing: 5-Role Squadron Standby Roster
  const leftWing = node('div', 'standby-wing');
  const leftHead = node('div', 'wing-head');
  leftHead.append(node('span', 'wing-tag', 'SQUADRON STANDBY'), node('span', '', '5 角色编队就绪'));
  const squadList = node('div', 'squad-list');
  for (const item of SQUAD_ROLES) {
    const roleItems = state.sessions.filter(s => (s.role || '架构师') === item.role);
    const count = roleItems.length;
    const totalRoleSec = roleItems.reduce((acc, s) => acc + liveElapsedSec(s), 0);
    const card = node('div', 'squad-card');
    const left = node('div', 'squad-left');
    left.append(
      node('div', 'squad-icon', item.icon),
      (() => {
        const meta = node('div', 'squad-meta');
        meta.append(
          node('div', 'squad-name', `${item.role}${count ? ` · 近期 ${count} 项（共 ${formatDuration(totalRoleSec, true)}）` : ''}`),
          node('div', 'squad-stages', item.stages)
        );
        return meta;
      })()
    );
    const ready = node('span', 'squad-ready');
    ready.append(node('span', 'ready-dot'), node('span', '', 'STANDBY'));
    card.append(left, ready);
    squadList.append(card);
  }
  leftWing.append(leftHead, squadList);

  // 2. Center Stage: Holographic Orbital Radar Core
  const center = node('div', 'orbital-center');
  const visual = node('div', 'orbital-visual');
  const svg = svgEl('svg', {viewBox: '0 0 360 360', class: 'orbital-svg', 'aria-hidden': 'true'});
  const defs = svgEl('defs');
  const sweepGrad = svgEl('linearGradient', {id: 'orbSweepGrad', x1: '0%', y1: '0%', x2: '100%', y2: '100%'});
  sweepGrad.append(
    svgEl('stop', {offset: '0%', 'stop-color': '#00f2fe', 'stop-opacity': '0.34'}),
    svgEl('stop', {offset: '65%', 'stop-color': '#6366f1', 'stop-opacity': '0.08'}),
    svgEl('stop', {offset: '100%', 'stop-color': '#00f2fe', 'stop-opacity': '0'})
  );
  defs.append(sweepGrad);

  const ringOuter = svgEl('circle', {class: 'orb-ring-outer', cx: 180, cy: 180, r: 158});
  const ringMid = svgEl('circle', {class: 'orb-ring-mid', cx: 180, cy: 180, r: 132});
  const ringInner = svgEl('circle', {class: 'orb-ring-inner', cx: 180, cy: 180, r: 102});

  const sweepGroup = svgEl('g', {class: 'orb-sweep-group'});
  sweepGroup.append(
    svgEl('path', {d: 'M180,180 L180,22 A158,158 0 0,1 316,101 Z', fill: 'url(#orbSweepGrad)'}),
    svgEl('line', {class: 'orb-sweep-line', x1: 180, y1: 180, x2: 180, y2: 22})
  );

  const satA = svgEl('g', {class: 'orb-sat-group-a'});
  satA.append(
    svgEl('circle', {class: 'orb-sat-dot', cx: 180, cy: 48, r: 4.5}),
    svgEl('circle', {class: 'orb-sat-dot indigo', cx: 312, cy: 180, r: 4}),
    svgEl('circle', {class: 'orb-sat-dot emerald', cx: 48, cy: 180, r: 3.5})
  );

  const satB = svgEl('g', {class: 'orb-sat-group-b'});
  satB.append(
    svgEl('circle', {class: 'orb-sat-dot emerald', cx: 180, cy: 78, r: 4}),
    svgEl('circle', {class: 'orb-sat-dot', cx: 180, cy: 282, r: 4})
  );

  const coreHalo = svgEl('circle', {class: 'orb-core-halo', cx: 180, cy: 180, r: 66});
  svg.append(defs, ringOuter, ringMid, ringInner, sweepGroup, satA, satB, coreHalo);

  const overlay = node('div', 'orbital-core-overlay');
  const wave = node('div', 'idle-wave');
  for (const cls of ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7', 'w8', 'w5', 'w3', 'w2', 'w1']) {
    wave.append(node('span', cls));
  }
  overlay.append(
    node('span', 'orbital-badge', '● STANDBY ORBIT'),
    node('div', 'orbital-state-text', '星轨巡航待命中'),
    node('div', 'orbital-sub-text', '0 并发运行 · 1.0 Hz 实时监听'),
    wave
  );
  visual.append(svg, overlay);

  const caption = node('div', 'orbital-caption');
  const demoBtn = node('button', 'demo-sim-btn', '⚡ 预览满载运行大屏（6 舱并发动画）');
  demoBtn.type = 'button';
  demoBtn.addEventListener('click', () => toggleDemoMode(true));
  caption.append(
    node('p', '', '当前没有正在运行的 Agy 或 Codex 任务；一旦派发新任务，大屏将自动点亮对应的角色驾驶舱。'),
    demoBtn
  );
  center.append(visual, caption);

  // 3. Right Wing: Recent Completed Missions Quick Replay
  const rightWing = node('div', 'standby-wing');
  const rightHead = node('div', 'wing-head');
  rightHead.append(node('span', 'wing-tag', 'RECENT MISSIONS'), node('span', '', `点击回放对话 (${matches.length})`));
  const replayList = node('div', 'replay-list');
  const recentFive = matches.slice(0, 5);
  if (!recentFive.length) {
    const emptyCard = node('div', 'squad-card');
    emptyCard.append(node('span', 'squad-stages', '暂无历史归档记录，等待新任务执行。'));
    replayList.append(emptyCard);
  } else {
    for (const s of recentFive) {
      const btn = node('button', 'replay-card');
      btn.type = 'button';
      const durText = durationLabel(s);
      btn.title = `${s.title}\n${durText} · 完成于 ${stamp(s.ended_at || s.recent_at, true)}`;
      const left = node('div', 'squad-left');
      left.append(
        node('div', 'squad-icon', s.role_icon || '🛠️'),
        (() => {
          const meta = node('div', 'squad-meta');
          meta.append(
            node('div', 'squad-name', s.short_title || s.title),
            node('div', 'squad-stages', `${s.role || '架构师'} · ${s.target || '本机'} · ${stamp(s.ended_at || s.recent_at, true)}`)
          );
          return meta;
        })()
      );
      const right = node('div', 'replay-right');
      right.append(
        node('span', 'duration-chip', `⏱ ${durText}`),
        node('span', 'squad-ready', s.status === '已完成' ? '100% ✓' : s.status)
      );
      btn.append(left, right);
      btn.addEventListener('click', () => {
        select(s.id);
        setInspectorOpen(true);
      });
      replayList.append(btn);
    }
  }
  rightWing.append(rightHead, replayList);

  stage.append(leftWing, center, rightWing);
  return stage;
}

function renderHud() {
  if (!$('podGrid')) return;
  const tick = Math.floor(Date.now() / 1000);
  const demoDelta = state.demoStartSec ? Math.max(0, tick - state.demoStartSec) : 0;
  const demoList = DEMO_SESSIONS.map((d, idx) => {
    const headroom = Math.max(1, 99 - d.progress);
    const animatedPct = Math.min(99, d.progress + (Math.floor(demoDelta / 2 + idx * 2) % headroom));
    const totalDemoSec = d.elapsed_sec + demoDelta;
    return {
      ...d,
      progress: animatedPct,
      elapsed_sec: totalDemoSec,
      started_at: tick - totalDemoSec,
      recent_at: tick
    };
  });
  const all = state.demoMode ? [...demoList, ...state.sessions] : state.sessions;
  const runningList = all.filter(s => s.is_running);
  const doneList = all.filter(s => !s.is_running && s.status === '已完成');
  const warnList = all.filter(s => needsAttention(s) || s.status === '发生错误' || s.status === '状态待确认' || s.status === '未找到进程');

  const avgPct = runningList.length
    ? Math.round(runningList.reduce((acc, s) => acc + (Number.isFinite(s.progress) ? s.progress : 50), 0) / runningList.length)
    : 0;

  if ($('heroAvgPct')) $('heroAvgPct').textContent = String(avgPct);
  if ($('heroRingFill')) {
    const circumference = 339.29;
    // Keep a subtle 18% glowing standby arc when 0 tasks are running
    const visualPct = runningList.length ? Math.max(0, Math.min(100, avgPct)) : 18;
    const offset = circumference - (visualPct / 100) * circumference;
    $('heroRingFill').setAttribute('stroke-dashoffset', String(offset.toFixed(1)));
  }
  if ($('heroActiveCount')) $('heroActiveCount').textContent = String(runningList.length);
  if ($('heroDoneCount')) $('heroDoneCount').textContent = String(doneList.length);
  if ($('heroWarnCount')) $('heroWarnCount').textContent = String(warnList.length);
  if ($('heroDurationText') && $('heroDurationLabel')) {
    if (runningList.length) {
      const maxRunningSec = Math.max(0, ...runningList.map(liveElapsedSec));
      $('heroDurationText').textContent = formatDuration(maxRunningSec, true);
      $('heroDurationLabel').textContent = '当前最长已执行';
    } else if (all.length) {
      const totalRecentSec = all.reduce((acc, s) => acc + liveElapsedSec(s), 0);
      $('heroDurationText').textContent = formatDuration(totalRecentSec, true);
      $('heroDurationLabel').textContent = '近期累计耗时';
    } else {
      $('heroDurationText').textContent = '0秒';
      $('heroDurationLabel').textContent = '任务执行时长';
    }
  }

  const agyCount = all.filter(s => (s.engine || 'codex') === 'agy').length;
  const codexCount = all.filter(s => (s.engine || 'codex') === 'codex').length;
  const claudeCount = all.filter(s => s.attribution === 'confirmed' || s.attribution === 'probable').length;
  if ($('countAgy')) $('countAgy').textContent = String(agyCount);
  if ($('countCodex')) $('countCodex').textContent = String(codexCount);
  if ($('countClaude')) $('countClaude').textContent = String(claudeCount);

  const matches = state.demoMode ? demoList : filtered();
  const activeMatches = matches
    .filter(s => s.is_running)
    .sort((a, b) => Number(needsAttention(b)) - Number(needsAttention(a)));
  if (!activeMatches.length) {
    $('podGrid').replaceChildren(buildStandbyStage(matches));
  } else {
    $('podGrid').replaceChildren(...activeMatches.map(buildPodNode));
  }

  if ($('completedStrip')) {
    const completedItems = matches
      .filter(s => !s.is_running)
      .sort((a, b) => Number(hasUnreadCompletion(b)) - Number(hasUnreadCompletion(a)));
    const unreadCount = completedItems.filter(hasUnreadCompletion).length;
    const titleText = unreadCount > 0
      ? `✓ 近期非运行归档 (${completedItems.length} · ${unreadCount} 未查看)`
      : `✓ 近期非运行归档 (${completedItems.length})`;
    const title = node('div', 'c-strip-title', titleText);
    const list = node('div', 'c-strip-list');
    completedItems.slice(0, 8).forEach(s => {
      const unread = hasUnreadCompletion(s);
      const btn = node('button', unread ? 'c-pill is-unread' : 'c-pill');
      btn.type = 'button';
      const durText = durationLabel(s);
      btn.title = `${s.title}\n${durText} · 完成于 ${stamp(s.ended_at || s.recent_at, true)}${unread ? '\n有新完成结果尚未在 Agy 查看' : ''}`;
      if (unread) {
        const dot = node('span', 'c-unread-dot', '');
        dot.setAttribute('aria-hidden', 'true');
        btn.append(dot);
      }
      btn.append(
        node('span', '', s.role_icon || '🛠️'),
        node('span', 'c-title', s.short_title || s.title),
        node('span', 'c-dur', `⏱ ${durText}`),
        node('span', unread ? 'pct c-unread-badge' : 'pct', unread ? '新完成' : (s.status === '已完成' ? '100% ✓' : s.status))
      );
      btn.addEventListener('click', () => {
        select(s.id);
        setInspectorOpen(true);
      });
      list.append(btn);
    });
    if (!completedItems.length) {
      list.append(node('span', 'beat-time', '暂无近期归档记录'));
    }
    $('completedStrip').replaceChildren(title, list);
  }
}

function renderList() {
  renderHud();
  const entries = filtered();
  const existing = new Map([...$('sessions').children].map(n => [n.dataset.id, n]));
  const wanted = new Set(entries.map(s => s.id));
  for (const [id, n] of existing) if (!wanted.has(id)) n.remove();
  for (let i = 0; i < entries.length; i++) {
    const s = entries[i];
    let button = existing.get(s.id);
    if (!button) {
      button = node('button', 'session');
      button.dataset.id = s.id;
      button.addEventListener('click', () => select(s.id));
    }
    button.setAttribute('aria-current', String(state.selected === s.id));
    const durText = durationLabel(s);
    const isAtt = needsAttention(s);
    const displayStatus = isAtt ? `⚠️ ${s.attention_reason || s.status}` : s.status;
    const signature = JSON.stringify([s.title, s.model, displayStatus, s.attribution, s.recent_at, s.progress, durText]);
    if (button.dataset.signature !== signature) {
      const row = node('div', 'row');
      row.append(
        node('span', `session-duration${s.is_running ? ' live' : ''}`, `⏱ ${durText}`),
        node('span', '', `${s.progress ?? 100}% · ${displayStatus}`)
      );
      const startStamp = stamp(s.started_at || s.recent_at, true);
      button.replaceChildren(
        node('strong', '', `${s.role_icon || ''} ${s.title}`.trim()),
        node('span', 'model', `${s.role || '架构师'} · ${s.model}`),
        row,
        node('div', `origin ${s.attribution}`, `${startStamp} 开始 · ${badge(s.attribution)}`)
      );
      button.dataset.signature = signature;
    }
    const current = $('sessions').children[i];
    if (current !== button) $('sessions').insertBefore(button, current || null);
  }
  $('sessionCount').textContent = entries.length;
  $('emptyList').hidden = entries.length > 0;
  $('emptyList').textContent = $('search').value.trim()
    ? '没有同时符合搜索和筛选条件的会话。'
    : state.statusFilter !== 'all'
      ? `当前筛选范围内没有${state.statusFilter === 'running' ? '正在运行的任务' : '最近非运行记录'}的会话。`
      : state.scope === 'claude'
        ? '还没有确认来自 Claude 的会话，可切换“全部 CLI”查看。'
        : '还没有找到会话。新调用保存后会自动出现。';
}

function select(id) {
  if (id === state.selected) return;
  saveReading();
  state.selected = id; state.tag = null; state.snapshot = null;
  state.sgTag = null; state.sgData = null; state.sgPinnedSkill = false; state.sgSelectedSkill = '';
  state.cursor = ''; state.pageTrail = []; state.pageEpoch++;
  clearNewContent();
  const saved = savedReading[id];
  pendingReading = saved && Number.isFinite(saved.scrollTop) ? saved : null;
  if (pendingReading) {
    state.view = saved.view === 'activity' ? 'activity' : (saved.view === 'skillGraph' ? 'skillGraph' : 'messages');
    state.cursor = typeof saved.cursor === 'string' ? saved.cursor : '';
    state.pageTrail = Array.isArray(saved.pageTrail) ? saved.pageTrail.filter(v => typeof v === 'string').slice(-100) : [];
    $('follow').checked = saved.follow === true && !state.cursor;
  } else {
    $('follow').checked = true;
  }
  syncViewTabs();
  if ($('detailDialog').open) $('detailDialog').close();
  updatePages();
  const cleanPath = typeof location.pathname === 'string' ? location.pathname : '';
  history.replaceState(null, '', `${cleanPath}#${id}`);
  cards.messages.clear(); cards.activity.clear();
  $('conversation').replaceChildren(); $('activity').replaceChildren();
  if ($('skillGraphPane')) $('skillGraphPane').replaceChildren();
  $('emptyConversation').hidden = state.view === 'skillGraph';
  renderList(); renderMeta(); loadConversation();
  if (state.view === 'skillGraph') loadSkillGraph();
}

function renderMeta() {
  const s = state.sessions.find(s => s.id === state.selected);
  if (!s) {
    $('title').textContent = '等待 Codex 调用';
    $('meta').textContent = '全部运行中任务，以及最近 5 条非运行记录。';
    $('status').textContent = '等待记录';
    $('stopAgent').hidden = true;
    $('stopAgentReason').hidden = true;
    return;
  }
  $('title').textContent = `${s.role_icon ? s.role_icon + ' ' : ''}${s.title}`;
  const startStr = s.started_at ? stamp(s.started_at, true) : '';
  const endStr = !s.is_running && (s.ended_at || s.recent_at) ? stamp(s.ended_at || s.recent_at, true) : '';
  const timeRange = s.is_running
    ? `${startStr ? `${startStr} 开始 · ` : ''}${durationLabel(s)}`
    : `${startStr && endStr ? `${startStr} → ${endStr} · ` : ''}${durationLabel(s)}`;
  $('meta').textContent = `${s.role ? s.role + ' · ' : ''}${s.model}${s.effort ? ` · 推理强度 ${s.effort}` : ''} · 进度 ${s.progress ?? 100}% · ${badge(s.attribution)}\n⏱ 执行时间：${timeRange}\n${s.cwd}`;
  const isAtt = needsAttention(s);
  $('status').textContent = isAtt ? `⚠️ ${s.attention_reason || s.status}` : s.status;
  $('status').classList.toggle('error', isAtt || s.status === '发生错误');
  const stopping = s.stop_state === 'pending' || state.stopping === s.id;
  $('stopAgent').hidden = !s.can_stop && !stopping && !['运行中', '等待输出'].includes(s.status);
  $('stopAgent').disabled = !s.can_stop || stopping;
  $('stopAgent').textContent = stopping ? '正在停止…' : '停止当前 Agent';
  $('stopAgentReason').textContent = s.stop_reason || '';
  $('stopAgentReason').hidden = !s.stop_reason || ($('stopAgent').hidden && !['missing', 'unknown'].includes(s.process_state));
  if (state.snapshot && state.snapshot.session?.id === s.id) {
    $('updated').textContent = `最后记录 ${stamp(state.snapshot.last_update, true)} · ${durationLabel(s)} · 会话 ${s.id.slice(0, 8)}`;
  }
}

// A deliberately small renderer: no HTML from logs is ever inserted or executed.
function inline(parent, text) {
  const pattern = /(`[^`\n]+`|\*\*[^*\n]+\*\*|\[[^\]\n]+\]\(https?:\/\/[^\s)]+\))/g;
  let offset = 0;
  for (const match of text.matchAll(pattern)) {
    parent.append(document.createTextNode(text.slice(offset, match.index)));
    const value = match[0];
    if (value.startsWith('`')) parent.append(node('code', '', value.slice(1, -1)));
    else if (value.startsWith('**')) parent.append(node('strong', '', value.slice(2, -2)));
    else {
      const pieces = /^\[([^\]]+)\]\((.+)\)$/.exec(value);
      const a = node('a', '', pieces[1]);
      a.href = pieces[2]; a.target = '_blank'; a.rel = 'noopener noreferrer';
      parent.append(a);
    }
    offset = match.index + value.length;
  }
  parent.append(document.createTextNode(text.slice(offset)));
}

function prose(parent, text) {
  const parts = text.split(/```[^\n]*\n([\s\S]*?)```/g);
  parts.forEach((value, i) => {
    if (i % 2) {
      const pre = node('pre');
      pre.append(node('code', '', value));
      parent.append(pre);
    } else inline(parent, value);
  });
}

function reconcile(kind, items) {
  const container = kind === 'messages' ? $('conversation') : $('activity');
  const cache = cards[kind], wanted = new Set(items.map(i => i.id));
  for (const [id, record] of cache) if (!wanted.has(id)) { record.node.remove(); cache.delete(id); }
  for (let index = 0; index < items.length; index++) {
    const item = items[index], signature = item.revision;
    let record = cache.get(item.id);
    if (!record || record.signature !== signature) {
      let el;
      if (kind === 'messages') {
        const user = item.phase === 'user';
        el = node('article', `message ${user ? 'user' : 'assistant'}`);
        const header = node('div', 'message-header'), author = node('div', 'author', user ? '任务输入' : (item.title || 'Agent'));
        author.append(node('span', '', user ? '调用方提交的内容' : item.phase === 'final_answer' ? '最终回复' : '进度与回复'));
        header.append(author, node('time', '', stamp(item.time)));
        const body = node('div', 'message-body');
        prose(body, item.text);
        el.append(header, body);
        if (item.truncated) el.append(detailButton(item));
      } else {
        el = node('details', 'activity-card');
        el.open = record?.node.open || false;
        const summary = node('summary');
        summary.append(node('strong', '', item.title), node('span', '', `${progressStatus(item.status)} · ${stamp(item.time)}`));
        el.append(summary);
        const fill = () => {
          if (el.open && !el.querySelector('pre')) {
            el.append(node('pre', '', item.text));
            if (item.truncated) el.append(detailButton(item));
          }
          if (!el.open) {
            el.querySelector('pre')?.remove();
            el.querySelector('.detail-button')?.remove();
          }
        };
        el.addEventListener('toggle', fill);
        fill();
      }
      if (record) record.node.replaceWith(el);
      record = {node: el, signature};
      cache.set(item.id, record);
    }
    const current = container.children[index];
    if (current !== record.node) container.insertBefore(record.node, current || null);
  }
}

function jump() { $('stream').scrollTop = $('stream').scrollHeight; clearNewContent(); }

function renderConversation(data) {
  if (state.snapshot && !$('follow').checked && !state.cursor) {
    const visible = new Set([...(data.messages || []), ...(data.activity || [])].map(item => item.id));
    for (const id of newContent) if (!visible.has(id)) newContent.delete(id);
    const before = new Set([...(state.snapshot.messages || []), ...(state.snapshot.activity || [])].map(item => item.id));
    for (const item of [...(data.messages || []), ...(data.activity || [])]) if (!before.has(item.id)) newContent.add(item.id);
    updateNewContent();
  }
  state.snapshot = data;
  if (state.view === 'messages' || state.view === 'activity') {
    reconcile(state.view, data[state.view]);
    reconcile(state.view === 'messages' ? 'activity' : 'messages', []);
  } else {
    reconcile('messages', []);
    reconcile('activity', []);
  }
  updatePages();
  $('messageCount').textContent = data.messages.length;
  $('activityCount').textContent = data.activity.length;
  updateSkillGraphTabBadge();
  const notes = [
    data.error,
    data.warning,
    data.session.stop_state ? data.session.stop_reason : '',
    data.session.attribution === 'unknown' ? data.session.attribution_reason : '',
    state.cursor && state.view !== 'skillGraph' ? '正在查看较早记录，返回最新后继续跟随实时内容。' : ''
  ].filter(Boolean);
  $('notice').textContent = notes.join(' ');
  $('notice').hidden = !notes.length;
  const liveSession = state.sessions.find(s => s.id === data.session.id) || data.session;
  $('updated').textContent = `最后记录 ${stamp(data.last_update, true)} · ${durationLabel(liveSession)} · 会话 ${data.session.id.slice(0, 8)}`;
  $('emptyConversation').hidden = state.view === 'skillGraph'
    ? true
    : (state.view === 'messages' ? data.messages.length > 0 : data.activity.length > 0);
  if (pendingReading) {
    if (!$('follow').checked || state.view === 'skillGraph') $('stream').scrollTop = Math.max(0, pendingReading.scrollTop);
    pendingReading = null;
  }
  if ($('follow').checked && state.view !== 'skillGraph') jump();
  saveReading();
}

let loading = false;
async function loadConversation() {
  if (loading || !state.selected || state.stopped) return;
  const id = state.selected, epoch = state.pageEpoch;
  loading = true;
  $('stream').setAttribute('aria-busy', 'true');
  updatePages();
  try {
    const result = await request(
      `api/conversation?id=${encodeURIComponent(id)}&cursor=${encodeURIComponent(state.cursor)}`,
      {headers: state.tag ? {'If-None-Match': state.tag} : {}}
    );
    if (id !== state.selected || epoch !== state.pageEpoch) return;
    if (result) { state.tag = result.tag; renderConversation(result.data); }
  } catch (err) {
    if (id === state.selected && epoch === state.pageEpoch) {
      $('notice').textContent = err.message;
      $('notice').hidden = false;
    }
  } finally {
    loading = false;
    $('stream').setAttribute('aria-busy', 'false');
    updatePages();
    if ((id !== state.selected || epoch !== state.pageEpoch) && state.selected &&
        !state.stopped && !pageSuspended && !document.hidden) {
      await loadConversation();
    }
  }
}

function readDeepLinkSession() {
  const search = typeof location.search === 'string' ? location.search : '';
  if (!search) return '';
  try {
    let openId = '';
    let inspectorFlag = '';
    if (typeof URLSearchParams === 'function') {
      const params = new URLSearchParams(search);
      openId = params.get('open') || '';
      inspectorFlag = params.get('inspector') || '';
    } else {
      for (const part of search.replace(/^\?/, '').split('&')) {
        if (!part) continue;
        const [rawK, rawV = ''] = part.split('=');
        const key = decodeURIComponent(rawK);
        if (key === 'open') openId = decodeURIComponent(rawV.replace(/\+/g, ' '));
        else if (key === 'inspector') inspectorFlag = decodeURIComponent(rawV.replace(/\+/g, ' '));
      }
    }
    if (openId) return openId;
    if (inspectorFlag === '1' && typeof location.hash === 'string' && location.hash.length > 1) {
      return decodeURIComponent(location.hash.slice(1));
    }
  } catch (_) {}
  return '';
}

let pollTimer = null, clockTimer = null, pollBusy = false, pageSuspended = false;
let pendingOpenSession = readDeepLinkSession();

function refreshLiveTimers() {
  if (state.stopped || pageSuspended || document.hidden) return;
  if (state.demoMode) {
    renderHud();
    return;
  }
  const runningList = state.sessions.filter(s => s.is_running);
  if (!runningList.length) return;
  if ($('heroDurationText') && $('heroDurationLabel')) {
    const maxRunningSec = Math.max(0, ...runningList.map(liveElapsedSec));
    $('heroDurationText').textContent = formatDuration(maxRunningSec, true);
    $('heroDurationLabel').textContent = '当前最长已执行';
  }
  const byId = new Map(runningList.map(s => [s.id, s]));
  if ($('podGrid')) {
    for (const pod of $('podGrid').children) {
      const s = byId.get(pod.dataset?.id);
      const pill = s && pod.querySelector?.('.pod-duration-pill');
      if (pill) pill.textContent = `⏱ ${durationLabel(s)}`;
    }
  }
  if ($('sessions')) {
    for (const item of $('sessions').children) {
      const s = byId.get(item.dataset?.id);
      const durNode = s && item.querySelector?.('.session-duration');
      if (durNode) durNode.textContent = `⏱ ${durationLabel(s)}`;
    }
  }
  if (state.selected && byId.has(state.selected)) renderMeta();
}

function scheduleLiveClock() {
  clearTimeout(clockTimer);
  if (state.stopped || pageSuspended || document.hidden) return;
  if (!state.demoMode && !state.sessions.some(s => s.is_running)) return;
  clockTimer = setTimeout(() => {
    refreshLiveTimers();
    scheduleLiveClock();
  }, 1000);
}

async function poll() {
  clearTimeout(pollTimer);
  if (state.stopped || pageSuspended || document.hidden || pollBusy) return;
  pollBusy = true;
  try {
    const result = await request('api/sessions');
    if (state.stopped || pageSuspended || document.hidden) return;
    const previous = state.sessions.find(s => s.id === state.selected);
    const next = result.data.sessions.find(s => s.id === state.selected);
    if (state.cursor && previous && next && next.recent_at > previous.recent_at) {
      newerRecords = true;
      updateNewContent();
    }
    state.sessions = result.data.sessions;
    connection(!result.data.error, result.data.error || '实时连接 · 每秒更新');
    if (state.selected && !state.sessions.some(s => s.id === state.selected)) {
      state.selected = null; state.snapshot = null; state.tag = null; state.cursor = ''; state.pageTrail = []; state.pageEpoch++;
      reconcile('messages', []); reconcile('activity', []);
      $('messageCount').textContent = '0'; $('activityCount').textContent = '0'; $('emptyConversation').hidden = false;
      if ($('detailDialog').open) $('detailDialog').close();
      updatePages();
    }
    renderList();
    if (pendingOpenSession) {
      const targetId = pendingOpenSession;
      pendingOpenSession = '';
      const target = state.sessions.find(s => s.id === targetId);
      if (target) {
        if (state.selected !== target.id) select(target.id);
        else {
          const cleanPath = typeof location.pathname === 'string' ? location.pathname : '';
          history.replaceState(null, '', `${cleanPath}#${target.id}`);
        }
        setInspectorOpen(true);
      }
    }
    if (!state.selected) {
      let preferred = '';
      try {
        preferred = decodeURIComponent((location.hash || '').slice(1));
      } catch (_) {
        preferred = (location.hash || '').slice(1);
      }
      const chosen = state.sessions.find(s => s.id === preferred) || filtered()[0];
      if (chosen) select(chosen.id);
    }
    renderMeta();
    updateSkillGraphTabBadge();
    scheduleLiveClock();
    if (!state.cursor || !state.snapshot) await loadConversation();
    if (state.view === 'skillGraph' && state.selected) await loadSkillGraph();
  } catch (err) {
    if (!state.stopped && !pageSuspended && !document.hidden) {
      connection(false, '连接中断，正在重试');
      $('notice').textContent = err.message;
      $('notice').hidden = false;
    }
  } finally {
    pollBusy = false;
    if (!state.stopped && !pageSuspended && !document.hidden) pollTimer = setTimeout(poll, 1000);
  }
}

function syncViewTabs() {
  const view = state.view;
  $('messagesTab').setAttribute('aria-pressed', String(view === 'messages'));
  $('activityTab').setAttribute('aria-pressed', String(view === 'activity'));
  if ($('skillGraphTab')) $('skillGraphTab').setAttribute('aria-pressed', String(view === 'skillGraph'));
  $('conversation').hidden = view !== 'messages';
  $('activity').hidden = view !== 'activity';
  if ($('skillGraphPane')) $('skillGraphPane').hidden = view !== 'skillGraph';
  if ($('pageControls')) $('pageControls').hidden = view === 'skillGraph';
}

function setView(view) {
  const oldTop = $('stream').scrollTop;
  state.view = view;
  syncViewTabs();
  if (state.snapshot) renderConversation(state.snapshot);
  if (view === 'skillGraph') {
    $('stream').scrollTop = 0;
    loadSkillGraph();
  } else if ($('follow').checked) {
    jump();
  } else {
    $('stream').scrollTop = oldTop;
  }
  saveReading();
}

$('search').addEventListener('input', renderList);
for (const [id, scope] of [['allScope', 'all'], ['claudeScope', 'claude']]) {
  $(id).addEventListener('click', () => {
    state.scope = scope;
    $('allScope').setAttribute('aria-pressed', String(scope === 'all'));
    $('claudeScope').setAttribute('aria-pressed', String(scope === 'claude'));
    renderList();
  });
}
const statusFilters = [['allStatus', 'all'], ['runningStatus', 'running'], ['completedStatus', 'recent']];
for (const [id, status] of statusFilters) {
  $(id).addEventListener('click', () => {
    state.statusFilter = status;
    for (const [button, value] of statusFilters) $(button).setAttribute('aria-pressed', String(value === status));
    renderList();
  });
}

if ($('engineFilterGroup')) {
  $('engineFilterGroup').addEventListener('click', event => {
    const btn = event.target.closest('button[data-engine]');
    if (!btn) return;
    state.engineFilter = btn.dataset.engine || 'all';
    for (const child of $('engineFilterGroup').querySelectorAll('button[data-engine]')) {
      child.classList.toggle('active', child === btn);
    }
    renderList();
  });
}

if ($('roleFilterGroup')) {
  $('roleFilterGroup').addEventListener('click', event => {
    const btn = event.target.closest('button[data-role]');
    if (!btn) return;
    state.roleFilter = btn.dataset.role || 'all';
    for (const child of $('roleFilterGroup').querySelectorAll('button[data-role]')) {
      child.classList.toggle('active', child === btn);
    }
    renderList();
  });
}

if ($('demoModeBtn')) {
  $('demoModeBtn').addEventListener('click', () => toggleDemoMode());
}
if ($('toggleInspectorBtn')) {
  $('toggleInspectorBtn').addEventListener('click', () => setInspectorOpen(!state.inspectorOpen));
}
if ($('closeInspectorBtn')) {
  $('closeInspectorBtn').addEventListener('click', () => setInspectorOpen(false));
}

$('messagesTab').addEventListener('click', () => setView('messages'));
$('activityTab').addEventListener('click', () => setView('activity'));
if ($('skillGraphTab')) $('skillGraphTab').addEventListener('click', () => setView('skillGraph'));
$('jump').addEventListener('click', () => { latestPage(); $('follow').checked = true; jump(); saveReading(); });
$('follow').addEventListener('change', () => { if ($('follow').checked) { if (state.cursor) latestPage(); jump(); } saveReading(); });
$('stream').addEventListener('wheel', e => { if (e.deltaY < 0) $('follow').checked = false; }, {passive: true});
$('stream').addEventListener('keydown', e => { if (['PageUp', 'Home', 'ArrowUp'].includes(e.key)) $('follow').checked = false; });
$('stream').addEventListener('scroll', () => {
  if (pendingReading) return;
  if ($('stream').scrollHeight - $('stream').clientHeight - $('stream').scrollTop > 48) $('follow').checked = false;
  clearTimeout(readingTimer);
  readingTimer = setTimeout(saveReading, 180);
}, {passive: true});

$('focus-reading').addEventListener('click', () => { layout.focused = !layout.focused; applyLayout(); saveReading(); });
$('session-width').addEventListener('input', () => { layout.width = Math.max(220, Math.min(520, Number($('session-width').value) || 300)); applyLayout(); saveReading(); });
$('reading-reset').addEventListener('click', () => { layout = {width: 300, focused: false}; applyLayout(); saveReading(); });

let resizeStart = null;
$('session-resizer').addEventListener('pointerdown', event => {
  if (event.button !== 0) return;
  event.preventDefault();
  resizeStart = {x: event.clientX, width: layout.width};
  $('session-resizer').setPointerCapture(event.pointerId);
});
$('session-resizer').addEventListener('pointermove', event => {
  if (!resizeStart) return;
  layout.width = Math.max(220, Math.min(520, resizeStart.width + event.clientX - resizeStart.x));
  applyLayout();
});
for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) {
  $('session-resizer').addEventListener(name, () => { if (resizeStart) { resizeStart = null; saveReading(); } });
}
$('session-resizer').addEventListener('keydown', event => {
  const value = event.key === 'ArrowLeft' ? layout.width - 10
    : event.key === 'ArrowRight' ? layout.width + 10
    : event.key === 'Home' ? 220
    : event.key === 'End' ? 520 : null;
  if (value !== null) {
    event.preventDefault();
    layout.width = Math.max(220, Math.min(520, value));
    applyLayout();
    saveReading();
  }
});

$('stopAgent').addEventListener('click', () => {
  const session = state.sessions.find(s => s.id === state.selected);
  if (!session?.can_stop || state.stopping) return;
  state.stopCandidate = {id: session.id, token: session.stop_token};
  $('stopAgentTitle').textContent = session.title;
  $('stopAgentDialog').showModal();
});
$('confirmStopAgent').addEventListener('click', async () => {
  const candidate = state.stopCandidate;
  if (!candidate || state.stopping) return;
  state.stopping = candidate.id;
  $('stopAgentDialog').close();
  renderMeta();
  try {
    const result = await request('api/agent/stop', {
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: JSON.stringify(candidate)
    });
    const session = state.sessions.find(s => s.id === candidate.id);
    if (session) Object.assign(session, result.data, {status: result.data.stop_state === 'stopped' ? '已停止' : '正在停止'});
    state.tag = null;
    $('notice').textContent = result.data.stop_reason;
    $('notice').hidden = false;
    renderList();
  } catch (error) {
    $('notice').textContent = error.message;
    $('notice').hidden = false;
  } finally {
    state.stopping = null;
    state.stopCandidate = null;
    renderMeta();
  }
});

$('stop').addEventListener('click', () => {
  state.stopped = !state.stopped;
  clearTimeout(pollTimer);
  clearTimeout(clockTimer);
  $('stop').textContent = state.stopped ? '继续监控' : '暂停监控';
  $('stop').setAttribute('aria-pressed', String(state.stopped));
  connection(!state.stopped, state.stopped ? '监控已暂停' : '正在恢复连接…');
  $('notice').textContent = state.stopped ? '当前页面已暂停更新，Agent 任务继续运行。' : '';
  $('notice').hidden = !state.stopped;
  if (!state.stopped) poll();
});

document.addEventListener('visibilitychange', () => {
  clearTimeout(pollTimer);
  clearTimeout(clockTimer);
  if (!document.hidden && !state.stopped) poll();
});
window.addEventListener('pagehide', () => {
  saveReading();
  pageSuspended = true;
  clearTimeout(pollTimer);
  clearTimeout(clockTimer);
  clearTimeout(readingTimer);
});
window.addEventListener('pageshow', () => {
  pageSuspended = false;
  if (!state.stopped) poll();
});
window.addEventListener('hashchange', () => {
  let targetId = '';
  try {
    targetId = typeof location.hash === 'string' && location.hash.length > 1
      ? decodeURIComponent(location.hash.slice(1))
      : '';
  } catch (_) {
    targetId = (location.hash || '').slice(1);
  }
  if (!targetId) return;
  const target = state.sessions.find(s => s.id === targetId);
  if (target) {
    select(target.id);
    setInspectorOpen(true);
  } else {
    pendingOpenSession = targetId;
  }
});

function updatePages() {
  $('olderPage').disabled = loading || !state.snapshot?.older_cursor;
  $('newerPage').disabled = loading || !state.pageTrail.length;
  $('latestPage').disabled = loading || !state.cursor;
  $('pageStatus').textContent = loading ? '正在读取…' : state.cursor ? '较早记录 · 每页最多 50 条' : '最新一页 · 最多 50 条';
}

function changePage(cursor) {
  if (cursor) {
    newerRecords = newerRecords || newContent.size > 0;
    newContent.clear();
    updateNewContent();
  } else clearNewContent();
  state.cursor = cursor; state.tag = null; state.pageEpoch++;
  $('follow').checked = !cursor;
  if ($('detailDialog').open) $('detailDialog').close();
  loadConversation().then(() => { if (cursor) $('stream').scrollTop = 0; });
}

function latestPage() { if (loading) return; state.pageTrail = []; changePage(''); }

$('olderPage').addEventListener('click', () => {
  if (!state.snapshot?.older_cursor || loading) return;
  state.pageTrail.push(state.cursor);
  if (state.pageTrail.length > 100) state.pageTrail.shift();
  changePage(state.snapshot.older_cursor);
});
$('newerPage').addEventListener('click', () => { if (state.pageTrail.length && !loading) changePage(state.pageTrail.pop()); });
$('latestPage').addEventListener('click', latestPage);

let detailTarget = null, detailPart = 0, detailEpoch = 0;
function detailButton(item) {
  const button = node('button', 'detail-button', '展开正文（分段）');
  button.addEventListener('click', () => {
    detailTarget = {sid: state.selected, cursor: item.detail_cursor};
    detailPart = 0;
    $('detailDialog').showModal();
    loadDetail();
  });
  return button;
}

async function loadDetail() {
  const epoch = ++detailEpoch, target = detailTarget;
  $('detailText').textContent = '';
  $('detailStatus').textContent = '正在读取…';
  $('detailPrevious').disabled = true;
  $('detailNext').disabled = true;
  try {
    const result = await request(`api/detail?id=${encodeURIComponent(target.sid)}&cursor=${encodeURIComponent(target.cursor)}&part=${detailPart}`);
    if (epoch !== detailEpoch || !$('detailDialog').open) return;
    $('detailText').textContent = result.data.text;
    $('detailStatus').textContent = `第 ${detailPart + 1} 段${result.data.has_more ? ' · 还有后续内容' : ' · 已到末尾'}`;
    $('detailPrevious').disabled = detailPart === 0;
    $('detailNext').disabled = !result.data.has_more;
  } catch (err) {
    if (epoch === detailEpoch) $('detailStatus').textContent = err.message;
  }
}

$('detailPrevious').addEventListener('click', () => { detailPart--; loadDetail(); });
$('detailNext').addEventListener('click', () => { detailPart++; loadDetail(); });
$('detailDialog').addEventListener('close', () => { detailEpoch++; detailTarget = null; $('detailText').textContent = ''; });

// ============================================================
// Skill Graph Real-time Visualizer (DAG + Step Inspector)
// ============================================================

function sgStatusIcon(st) {
  if (st === 'completed' || st === 'artifact_ready') return '✅';
  if (st === 'active' || st === 'running') return '🔄';
  if (st === 'waiting_human') return '⏸';
  if (st === 'error') return '❌';
  if (st === 'read') return '📘';
  if (st === 'warning') return '⚠️';
  return '⚪';
}

function sgStatusLabel(st) {
  return ({
    running: '执行中',
    active: '执行中',
    waiting_human: '待人工确认',
    error: '执行报错',
    completed: '已完成',
    artifact_ready: '历史产物就绪',
    read: '已读规范',
    warning: '存在漏读',
    pending: '待执行'
  })[st] || st || '待执行';
}

function sgGateChip(gate) {
  if (!gate) return null;
  if (gate === 'human') return node('span', 'sg-chip warn', '👤 人工把关');
  if (gate === 'subagent') return node('span', 'sg-chip line', '🤖 独立子代理');
  if (gate === 'script') return node('span', 'sg-chip ep', '⚙️ 脚本硬闸门');
  return null;
}

function updateSkillGraphTabBadge() {
  const badgeEl = $('skillGraphCount');
  if (!badgeEl) return;
  const s = state.sessions.find(x => x.id === state.selected);
  const sg = s?.skill_graph;
  if (state.sgData && state.sgData.sessionId === state.selected) {
    const warns = (state.sgData.warnings || []).length;
    badgeEl.textContent = warns > 0 ? `⚠️${warns}` : `${state.sgData.workflow?.progressPct ?? 0}%`;
  } else if (sg && sg.active) {
    badgeEl.textContent = sg.warningCount > 0 ? `⚠️${sg.warningCount}` : `${sg.progressPct ?? 0}%`;
  } else {
    badgeEl.textContent = 'DAG';
  }
}

function computeSgLayout(nodes) {
  const byRank = new Map();
  for (const n of nodes) {
    const r = Number.isFinite(n.rank) ? n.rank : 3;
    if (!byRank.has(r)) byRank.set(r, []);
    byRank.get(r).push(n);
  }
  const ranks = [...byRank.keys()].sort((a, b) => a - b);
  const NODE_W = 148, NODE_H = 48, GAP_X = 20, GAP_Y = 42, MAX_PER_ROW = 4;
  const rows = [];
  for (const r of ranks) {
    const grp = byRank.get(r);
    grp.sort((a, b) => (a.inActiveLine === b.inActiveLine ? a.title.localeCompare(b.title, 'zh-CN') : (a.inActiveLine ? -1 : 1)));
    for (let i = 0; i < grp.length; i += MAX_PER_ROW) {
      rows.push(grp.slice(i, i + MAX_PER_ROW));
    }
  }
  const maxCols = Math.max(1, ...rows.map(r => r.length));
  const width = Math.max(520, maxCols * NODE_W + (maxCols - 1) * GAP_X + 48);
  const height = Math.max(200, rows.length * NODE_H + Math.max(0, rows.length - 1) * GAP_Y + 40);
  const pos = new Map();
  rows.forEach((row, rIdx) => {
    const rowW = row.length * NODE_W + (row.length - 1) * GAP_X;
    const startX = (width - rowW) / 2;
    const y = 20 + rIdx * (NODE_H + GAP_Y);
    row.forEach((n, cIdx) => {
      const x = startX + cIdx * (NODE_W + GAP_X);
      pos.set(n.id, {x, y, w: NODE_W, h: NODE_H, cx: x + NODE_W / 2, cy: y + NODE_H / 2});
    });
  });
  return {width, height, pos};
}

function buildSgSvg(snap) {
  const allNodes = snap.graph?.nodes || [];
  const allEdges = snap.graph?.edges || [];
  const focus = state.sgScope === 'focus';
  let visibleNodes = focus ? allNodes.filter(n => n.inActiveLine || n.warningCount > 0) : allNodes;
  if (!visibleNodes.length) visibleNodes = allNodes.slice(0, 10);
  const visSet = new Set(visibleNodes.map(n => n.id));
  const visibleEdges = allEdges.filter(e => visSet.has(e.from) && visSet.has(e.to));

  const {width, height, pos} = computeSgLayout(visibleNodes);
  const svg = svgEl('svg', {class: 'sg-svg', viewBox: `0 0 ${width} ${height}`, width, height});

  const defs = svgEl('defs');
  const mkArrow = (id, color) => {
    const m = svgEl('marker', {id, viewBox: '0 0 10 10', refX: '8.5', refY: '5', markerWidth: '5.5', markerHeight: '5.5', orient: 'auto-start-reverse'});
    m.append(svgEl('path', {d: 'M 0 1.5 L 10 5 L 0 8.5 z', fill: color}));
    return m;
  };
  defs.append(
    mkArrow('mon-arr-idle', 'var(--dim)'),
    mkArrow('mon-arr-done', 'var(--pipe)'),
    mkArrow('mon-arr-act', 'var(--agy)')
  );
  svg.append(defs);

  const edgeLayer = svgEl('g');
  const curSkill = snap.workflow?.currentSkillId || '';
  for (const e of visibleEdges) {
    const p1 = pos.get(e.from), p2 = pos.get(e.to);
    if (!p1 || !p2) continue;
    let d = '';
    if (Math.abs(p1.y - p2.y) < 8) {
      const ltr = p1.x < p2.x;
      const x1 = ltr ? p1.x + p1.w : p1.x, x2 = ltr ? p2.x : p2.x + p2.w;
      d = `M ${x1} ${p1.cy} C ${(x1 + x2) / 2} ${p1.cy - 16}, ${(x1 + x2) / 2} ${p2.cy - 16}, ${x2} ${p2.cy}`;
    } else if (p1.y > p2.y) {
      const x1 = p1.x + p1.w, x2 = p2.x + p2.w, ctrl = Math.max(x1, x2) + 26;
      d = `M ${x1} ${p1.cy} C ${ctrl} ${p1.cy}, ${ctrl} ${p2.cy}, ${x2} ${p2.cy}`;
    } else {
      const y1 = p1.y + p1.h, y2 = p2.y, midY = (y1 + y2) / 2;
      d = `M ${p1.cx} ${y1} C ${p1.cx} ${midY}, ${p2.cx} ${midY}, ${p2.cx} ${y2}`;
    }
    const isAct = snap.workflow?.runState === 'running' && e.inActiveLine && (e.to === curSkill || e.from === curSkill);
    const cls = isAct ? 'sg-edge active-flow' : (e.traversed ? 'sg-edge traversed' : 'sg-edge');
    const marker = isAct ? 'url(#mon-arr-act)' : (e.traversed ? 'url(#mon-arr-done)' : 'url(#mon-arr-idle)');
    edgeLayer.append(svgEl('path', {d, class: cls, 'marker-end': marker}));
  }
  svg.append(edgeLayer);

  const nodeLayer = svgEl('g');
  for (const n of visibleNodes) {
    const p = pos.get(n.id);
    if (!p) continue;
    const isSel = n.id === state.sgSelectedSkill;
    const cls = `sg-node st-${n.status}${isSel ? ' is-selected' : ''}${!focus && !n.inActiveLine && !n.warningCount ? ' dimmed' : ''}`;
    const g = svgEl('g', {class: cls, transform: `translate(${p.x}, ${p.y})`});
    g.append(svgEl('rect', {class: 'box', x: 0, y: 0, width: p.w, height: p.h, rx: 10}));

    const dotFill = n.status === 'completed' || n.status === 'artifact_ready' ? 'var(--pipe)'
      : n.status === 'active' ? 'var(--agy)'
      : n.status === 'waiting_human' || n.status === 'warning' ? 'var(--warn)'
      : n.status === 'error' ? 'var(--error)'
      : n.status === 'read' ? 'var(--codex-bright)' : 'var(--dim)';
    g.append(svgEl('circle', {cx: 13, cy: 17, r: 4, fill: dotFill}));

    const titleTxt = n.title.length > 9 ? `${n.title.slice(0, 8)}…` : n.title;
    const tEl = svgEl('text', {class: 'n-title', x: 22, y: 20.5});
    tEl.textContent = titleTxt;
    g.append(tEl);

    const subTxt = n.stepsTotal > 0 ? `${sgStatusLabel(n.status)} · ${n.stepsDone}/${n.stepsTotal}` : sgStatusLabel(n.status);
    const sEl = svgEl('text', {class: 'n-sub', x: 11, y: 36.5});
    sEl.textContent = subTxt;
    g.append(sEl);

    if (n.stepsTotal > 0) {
      const ratio = Math.min(1, n.stepsDone / n.stepsTotal);
      g.append(svgEl('rect', {x: 10, y: p.h - 5, width: p.w - 20, height: 2.5, rx: 1.2, fill: 'var(--line)'}));
      if (ratio > 0) {
        g.append(svgEl('rect', {x: 10, y: p.h - 5, width: Math.max(5, Math.round((p.w - 20) * ratio)), height: 2.5, rx: 1.2, fill: dotFill}));
      }
    }
    if (n.warningCount > 0) {
      g.append(svgEl('circle', {cx: p.w - 11, cy: 11, r: 7.5, fill: 'var(--warn)'}));
      const wEl = svgEl('text', {class: 'n-warn', x: p.w - 11, y: 14, 'text-anchor': 'middle'});
      wEl.textContent = '!';
      g.append(wEl);
    }
    g.addEventListener('click', () => {
      state.sgSelectedSkill = n.id;
      state.sgPinnedSkill = true;
      renderSkillGraphPane(snap);
    });
    nodeLayer.append(g);
  }
  svg.append(nodeLayer);
  return svg;
}

function renderSkillGraphPane(snap) {
  const pane = $('skillGraphPane');
  if (!pane || !snap) return;
  pane.replaceChildren();

  const wf = snap.workflow || {};
  const nodes = snap.graph?.nodes || [];
  if (!state.sgPinnedSkill || !nodes.some(n => n.id === state.sgSelectedSkill)) {
    state.sgSelectedSkill = wf.currentSkillId || (nodes.find(n => n.inActiveLine)?.id || '');
  }

  // 1. 顶部实时定位卡
  const hero = node('section', 'sg-card');
  const headRow = node('div', 'sg-head-row');
  const badges = node('div', 'sg-badges');
  badges.append(node('span', 'sg-chip line', `🎯 ${wf.lineTitle || '通用技能流'}`));
  if (snap.episode?.name) {
    badges.append(node('span', 'sg-chip ep', `📁 ${snap.episode.name}`));
  }
  badges.append(node('span', `sg-chip state-${wf.runState || 'completed'}`, sgStatusLabel(wf.runState || 'completed')));
  const warns = snap.warnings || [];
  if (warns.length > 0) {
    badges.append(node('span', 'sg-chip warn', `⚠️ ${warns.length} 项规范预警`));
  }
  const rescanBtn = node('button', 'sg-mini-btn', '↻ 重扫 SKILL.md');
  rescanBtn.type = 'button';
  rescanBtn.addEventListener('click', () => loadSkillGraph(true));
  headRow.append(badges, rescanBtn);

  const stepHero = node('div', 'sg-step-hero');
  stepHero.append(
    node('div', 'sg-step-pin', `📍 当前步骤：${wf.currentStepLabel || '等待激活 Skill'}`),
    node('span', 'sg-pct-num', `${wf.progressPct ?? 0}%`)
  );

  // CSP-safe SVG 进度条（不使用内联 style 属性）
  const pct = Math.max(0, Math.min(100, Number(wf.progressPct) || 0));
  const progSvg = svgEl('svg', {class: 'sg-prog-svg', viewBox: '0 0 100 6', preserveAspectRatio: 'none', 'aria-hidden': 'true'});
  progSvg.append(
    svgEl('rect', {class: 'sg-prog-bg', x: 0, y: 0, width: 100, height: 6, rx: 3}),
    svgEl('rect', {class: 'sg-prog-fill', x: 0, y: 0, width: pct, height: 6, rx: 3})
  );
  hero.append(headRow, stepHero, progSvg, node('div', 'sg-sub-meta', wf.runStateLabel || ''));
  pane.append(hero);

  // 2. Swarm 分队联动栏（若存在子会话）
  const fleet = snap.swarmFleet || [];
  if (fleet.length > 0) {
    const fCard = node('section', 'sg-card');
    fCard.append(node('div', 'sg-section-title', `🐝 关联并行子分队 (${fleet.length})`));
    const grid = node('div', 'sg-fleet-grid');
    for (const f of fleet) {
      const btn = node('button', 'sg-fleet-btn');
      btn.type = 'button';
      btn.append(
        node('div', 'sg-row-title', `${sgStatusIcon(f.runState)} ${f.title} (${f.progressPct}%)`),
        node('div', 'sg-row-ev', `${f.episodeName ? f.episodeName + ' · ' : ''}${f.currentStepLabel}`)
      );
      btn.addEventListener('click', () => {
        select(f.id);
        setView('skillGraph');
      });
      grid.append(btn);
    }
    fCard.append(grid);
    pane.append(fCard);
  }

  // 3. 规范漏读与违规预警面板
  if (warns.length > 0) {
    const wCard = node('section', 'sg-card sg-warn-card');
    wCard.append(node('div', 'sg-section-title', `⚠️ 规范漏读 / 边界预警 (${warns.length})`));
    const wList = node('div', 'sg-list');
    for (const w of warns) {
      const row = node('div', `sg-row ${w.level === 'error' ? 'is-error' : 'is-wait'}`);
      const body = node('div', 'sg-row-body');
      const t = node('div', 'sg-row-title');
      t.append(node('span', '', w.title), node('span', 'sg-dim', w.target));
      body.append(t, node('div', 'sg-row-ev', w.detail));
      row.append(node('span', '', w.level === 'error' ? '🚨' : '⚠️'), body);
      row.addEventListener('click', () => {
        if (w.skillId) {
          state.sgSelectedSkill = w.skillId;
          state.sgPinnedSkill = true;
          state.sgMode = 'dag';
          renderSkillGraphPane(snap);
        }
      });
      wList.append(row);
    }
    wCard.append(wList);
    pane.append(wCard);
  }

  // 4. 双视图切换工具条：DAG 拓扑图 ⇄ 阶段与步骤
  const bar = node('div', 'sg-toolbar');
  const modeSeg = node('div', 'sg-seg');
  const dagBtn = node('button', state.sgMode === 'dag' ? 'is-active' : '', '🗺️ DAG 拓扑图');
  dagBtn.type = 'button';
  dagBtn.addEventListener('click', () => { state.sgMode = 'dag'; renderSkillGraphPane(snap); });
  const stepsBtn = node('button', state.sgMode === 'steps' ? 'is-active' : '', '📋 阶段与步骤清单');
  stepsBtn.type = 'button';
  stepsBtn.addEventListener('click', () => { state.sgMode = 'steps'; renderSkillGraphPane(snap); });
  modeSeg.append(dagBtn, stepsBtn);
  bar.append(modeSeg);

  if (state.sgMode === 'dag') {
    const scopeSeg = node('div', 'sg-seg');
    const focusBtn = node('button', state.sgScope === 'focus' ? 'is-active' : '', '聚焦当前线');
    focusBtn.type = 'button';
    focusBtn.addEventListener('click', () => { state.sgScope = 'focus'; renderSkillGraphPane(snap); });
    const allBtn = node('button', state.sgScope === 'all' ? 'is-active' : '', '全景技能网');
    allBtn.type = 'button';
    allBtn.addEventListener('click', () => { state.sgScope = 'all'; renderSkillGraphPane(snap); });
    scopeSeg.append(focusBtn, allBtn);
    bar.append(scopeSeg);
  }
  pane.append(bar);

  // 5A. DAG 视图 + 节点内部步骤透视器
  if (state.sgMode === 'dag') {
    const dagCard = node('section', 'sg-card');
    const legend = node('div', 'sg-legend');
    for (const [cls, txt] of [['done', '已完成'], ['active', '执行中'], ['wait', '待人工确认'], ['read', '已读规范'], ['err', '报错']]) {
      const sp = node('span');
      sp.append(node('i', `sg-dot ${cls}`), document.createTextNode(txt));
      legend.append(sp);
    }
    const wrap = node('div', 'sg-canvas-wrap');
    wrap.append(buildSgSvg(snap));
    dagCard.append(legend, wrap);
    pane.append(dagCard);

    const target = nodes.find(n => n.id === state.sgSelectedSkill) || nodes.find(n => n.inActiveLine) || nodes[0];
    if (target) {
      const insp = node('section', 'sg-card');
      const iHead = node('div', 'sg-head-row');
      iHead.append(
        node('div', 'sg-section-title', `🔎 ${target.title} · 内部执行步骤 (${target.stepsDone}/${target.stepsTotal})`),
        (() => {
          const actions = node('div', 'sg-badges');
          actions.append(node('span', 'sg-chip', target.readInSession ? `Step #${target.readAtStep} 已读` : '未直接读取 SKILL.md'));
          if (target.docId) {
            const link = node('a', 'sg-pill-btn', '↗ 阅读 SKILL.md');
            link.href = `/skills/#doc=${encodeURIComponent(target.docId)}`;
            link.target = '_blank';
            link.rel = 'noopener noreferrer';
            actions.append(link);
          }
          return actions;
        })()
      );
      insp.append(iHead);

      if (Array.isArray(target.refFiles) && target.refFiles.length > 0) {
        const refWrap = node('div', 'sg-refs');
        const rSet = new Set(target.refsRead || []);
        for (const rf of target.refFiles) {
          const ok = rSet.has(rf);
          refWrap.append(node('span', `sg-pill-btn${ok ? ' is-read' : ''}`, `${ok ? '✓ ' : '○ '}${rf.replace(/^references\//, '')}`));
        }
        insp.append(refWrap);
      }

      const stList = node('div', 'sg-list');
      if (!target.steps || !target.steps.length) {
        stList.append(node('div', 'sg-dim', '该 Skill 为全局规则/路由文档，无独立分步清单。'));
      } else {
        for (const st of target.steps) {
          const rCls = st.status === 'active' ? 'sg-row is-active'
            : st.status === 'waiting_human' ? 'sg-row is-wait'
            : st.status === 'error' ? 'sg-row is-error' : 'sg-row';
          const row = node('div', rCls);
          const body = node('div', 'sg-row-body');
          const tl = node('div', 'sg-row-title');
          tl.append(node('span', '', st.title));
          const gate = sgGateChip(st.gate);
          if (gate) tl.append(gate);
          body.append(tl);
          if (st.evidence) {
            body.append(node('div', 'sg-row-ev', `${st.source === 'artifact' ? '💾 ' : '⚡ '}${st.evidence}`));
          }
          row.append(node('span', '', sgStatusIcon(st.status)), body);
          stList.append(row);
        }
      }
      insp.append(stList);
      pane.append(insp);
    }
  } else {
    // 5B. 完整阶段与步骤清单视图
    const stCard = node('section', 'sg-card');
    const stages = snap.pipelineStages || [];
    stCard.append(node('div', 'sg-section-title', `${wf.lineTitle || '技能流'} · 全阶段验收清单 (${stages.filter(s => s.status === 'completed').length}/${stages.length})`));
    const pList = node('div', 'sg-list');
    if (!stages.length) {
      pList.append(node('div', 'sg-dim', '当前会话尚未触发具体 Skill 阶段。'));
    } else {
      for (const st of stages) {
        const rCls = st.status === 'active' ? 'sg-row is-active'
          : st.status === 'waiting_human' ? 'sg-row is-wait'
          : st.status === 'error' ? 'sg-row is-error' : 'sg-row';
        const row = node('div', rCls);
        const body = node('div', 'sg-row-body');
        const tl = node('div', 'sg-row-title');
        tl.append(node('span', '', st.title));
        const gate = sgGateChip(st.gate);
        if (gate) tl.append(gate);
        body.append(tl);
        if (st.evidence) {
          body.append(node('div', 'sg-row-ev', `${st.source === 'artifact' ? '💾 ' : '⚡ '}${st.evidence}`));
        }
        if (Array.isArray(st.skills) && st.skills.length > 0) {
          const pills = node('div', 'sg-pills');
          for (const skId of st.skills) {
            const pBtn = node('button', 'sg-pill-btn', `🔎 ${skId}`);
            pBtn.type = 'button';
            pBtn.addEventListener('click', () => {
              state.sgSelectedSkill = skId;
              state.sgPinnedSkill = true;
              state.sgMode = 'dag';
              renderSkillGraphPane(snap);
            });
            pills.append(pBtn);
          }
          body.append(pills);
        }
        row.append(node('span', '', sgStatusIcon(st.status)), body);
        pList.append(row);
      }
    }
    stCard.append(pList);
    pane.append(stCard);
  }

  // 6. 关联子代理与规范读取轨迹面包屑
  const subs = snap.subagents || [];
  if (subs.length > 0) {
    const subCard = node('section', 'sg-card');
    subCard.append(node('div', 'sg-section-title', `🤖 关联子代理 / 导演盲审员 (${subs.length})`));
    const sList = node('div', 'sg-list');
    for (const sub of subs) {
      const r = node('div', 'sg-row');
      const b = node('div', 'sg-row-body');
      const tl = node('div', 'sg-row-title');
      tl.append(node('span', '', sub.role), node('span', 'sg-dim', sgStatusLabel(sub.status)));
      b.append(tl);
      r.append(node('span', '', sgStatusIcon(sub.status)), b);
      sList.append(r);
    }
    subCard.append(sList);
    pane.append(subCard);
  }

  const trCard = node('section', 'sg-card');
  const trace = snap.trace || [];
  trCard.append(node('div', 'sg-section-title', `🧭 本会话规范读取轨迹 (${trace.length})`));
  const trPills = node('div', 'sg-pills');
  if (!trace.length) {
    trPills.append(node('span', 'sg-dim', '本会话暂未读取 SKILL.md'));
  } else {
    trace.forEach((tr, i) => {
      if (i > 0) trPills.append(node('span', 'sg-dim', '→'));
      const b = node('button', `sg-pill-btn${tr.kind === 'skill' ? ' is-read' : ''}`, tr.label);
      b.type = 'button';
      b.title = `Step #${tr.stepIndex} 读取 ${tr.detail}`;
      b.addEventListener('click', () => {
        state.sgSelectedSkill = tr.skillId;
        state.sgPinnedSkill = true;
        state.sgMode = 'dag';
        renderSkillGraphPane(snap);
      });
      trPills.append(b);
    });
  }
  trCard.append(trPills);
  pane.append(trCard);
}

async function loadSkillGraph(forceRescan = false) {
  if (state.sgLoading || !state.selected || state.stopped) return;
  const id = state.selected;
  state.sgLoading = true;
  try {
    const url = `api/skill-graph?id=${encodeURIComponent(id)}${forceRescan ? '&rescan=1' : ''}`;
    const res = await request(url, {headers: (!forceRescan && state.sgTag) ? {'If-None-Match': state.sgTag} : {}});
    if (id !== state.selected) return;
    if (res && res.data && res.data.ok) {
      state.sgTag = res.tag;
      state.sgData = res.data;
      updateSkillGraphTabBadge();
      if (state.view === 'skillGraph') renderSkillGraphPane(res.data);
    } else if (state.sgData && state.view === 'skillGraph' && !$('skillGraphPane')?.children.length) {
      renderSkillGraphPane(state.sgData);
    }
  } catch (err) {
    if (id === state.selected && state.view === 'skillGraph') {
      $('notice').textContent = err.message;
      $('notice').hidden = false;
    }
  } finally {
    state.sgLoading = false;
  }
}

applyLayout();
poll();
