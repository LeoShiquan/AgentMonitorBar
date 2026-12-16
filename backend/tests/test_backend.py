import json
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from agent_monitor.telemetry import classify_role, target_badge
from agent_monitor.viewer import Catalogue
from agent_monitor.viewer_http import APP_ID, ViewerServer


class TelemetryTests(unittest.TestCase):
    def test_generic_role_classification(self):
        role, icon, stages = classify_role("开源日志采集方案对比", "", "/tmp/project/demo")
        self.assertEqual(role, "调研员")
        self.assertEqual(icon, "🔍")
        self.assertEqual(len(stages), 4)

        role2, _, _ = classify_role("深浅双主题图标精修", "SwiftUI CSS", "/tmp/design")
        self.assertEqual(role2, "视觉师")

        role3, _, _ = classify_role("批量并发队列压测与回归测试", "pytest", "/tmp/queue")
        self.assertEqual(role3, "测试员")

    def test_target_badge_strips_home_and_generic_roots(self):
        home_name = Path.home().name
        self.assertEqual(target_badge(f"/Users/{home_name}/projects/sync-engine"), "sync-engine")
        self.assertEqual(target_badge("/tmp/demo-app"), "tmp/demo-app")


class BackendHttpTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="agent-monitor-test-")
        root = Path(self.tmp.name)
        self.codex_home = root / "codex"
        self.claude_home = root / "claude"
        self.agy_home = root / "agy" / "brain"
        self.state_dir = root / "state"
        for d in (self.codex_home / "sessions", self.claude_home / "projects", self.agy_home):
            d.mkdir(parents=True, exist_ok=True)

        # Write one realistic completed Codex rollout JSONL
        rollout = self.codex_home / "sessions" / "rollout-demo.jsonl"
        now_iso = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        lines = [
            {
                "timestamp": now_iso,
                "type": "session_meta",
                "payload": {
                    "id": "codex-demo-1",
                    "cwd": "/tmp/workspace/realtime-gateway",
                    "source": "vscode",
                    "model": "gpt-5.4",
                    "timestamp": now_iso,
                },
            },
            {
                "timestamp": now_iso,
                "type": "event_msg",
                "payload": {"type": "task_started"},
            },
            {
                "timestamp": now_iso,
                "type": "response_item",
                "payload": {
                    "type": "message",
                    "role": "user",
                    "content": [{"type": "input_text", "text": "优化 WebSocket 断线重连策略"}],
                },
            },
            {
                "timestamp": now_iso,
                "type": "event_msg",
                "payload": {"type": "task_complete", "last_agent_message": "已完成断线重连状态机优化与单测验证。"},
            },
        ]
        rollout.write_text("\n".join(json.dumps(x, ensure_ascii=False) for x in lines) + "\n", encoding="utf-8")

        self.catalogue = Catalogue(
            codex_home=self.codex_home,
            claude_home=self.claude_home,
            agy_home=self.agy_home,
            state_dir=self.state_dir,
        )
        self.catalogue.poll()
        self.server = ViewerServer(("127.0.0.1", 0), self.catalogue)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.catalogue.stop.set()
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def _req(self, path, method="GET", key=True, body=None):
        headers = {"Origin": self.server.origin}
        if key:
            headers["X-Viewer-Key"] = self.server.key
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = Request(self.server.origin + path, data=data, headers=headers, method=method)
        with urlopen(req, timeout=5) as resp:
            return resp.status, resp.read()

    def test_health_and_dual_prefix_routes(self):
        status, raw = self._req("/health", key=False)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(raw)["app"], APP_ID)

        status2, html = self._req("/monitor/", key=False)
        self.assertEqual(status2, 200)
        self.assertIn(self.server.key.encode(), html)

    def test_unauthorized_rejected(self):
        with self.assertRaises(HTTPError) as ctx:
            self._req("/monitor/api/sessions", key=False)
        self.assertEqual(ctx.exception.code, 403)

    def test_codex_recent_unread_and_mark_seen(self):
        status, raw = self._req("/monitor/api/sessions")
        self.assertEqual(status, 200)
        data = json.loads(raw)
        sessions = data["sessions"]
        self.assertEqual(len(sessions), 1)
        item = sessions[0]
        self.assertEqual(item["id"], "codex-demo-1")
        self.assertEqual(item["engine"], "codex")
        self.assertEqual(item["status"], "已完成")
        self.assertTrue(item["has_unread_completion"])

        # Mark seen via API and confirm unread clears & persists
        st_seen, resp_seen = self._req("/api/sessions/seen", method="POST", body={"id": "codex-demo-1"})
        self.assertEqual(st_seen, 200)
        self.assertTrue(json.loads(resp_seen)["ok"])

        _, raw2 = self._req("/api/sessions")
        item2 = json.loads(raw2)["sessions"][0]
        self.assertFalse(item2["has_unread_completion"])

        # Re-poll must keep it read
        self.catalogue.poll()
        _, raw3 = self._req("/api/sessions")
        self.assertFalse(json.loads(raw3)["sessions"][0]["has_unread_completion"])


class CliBootstrapTests(unittest.TestCase):
    def test_cli_ready_handshake_and_clean_stop(self):
        with tempfile.TemporaryDirectory(prefix="agent-monitor-cli-") as tmp:
            backend_dir = Path(__file__).resolve().parents[1]
            env = {
                "PYTHONPATH": str(backend_dir),
                "PYTHONDONTWRITEBYTECODE": "1",
                "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
            }
            proc = subprocess.Popen(
                [
                    sys.executable,
                    "-BSu",
                    "-m",
                    "agent_monitor",
                    "--host",
                    "127.0.0.1",
                    "--port",
                    "0",
                    "--codex-home",
                    f"{tmp}/codex",
                    "--claude-home",
                    f"{tmp}/claude",
                    "--agy-home",
                    f"{tmp}/agy",
                    "--state-dir",
                    f"{tmp}/state",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                text=True,
            )
            try:
                line = proc.stdout.readline()
                payload = json.loads(line)
                self.assertEqual(payload["event"], "ready")
                self.assertTrue(payload["origin"].startswith("http://127.0.0.1:"))
                self.assertTrue(len(payload["key"]) >= 16)
            finally:
                proc.terminate()
                proc.wait(timeout=5)
                if proc.stdout:
                    proc.stdout.close()
                if proc.stderr:
                    proc.stderr.close()


if __name__ == "__main__":
    unittest.main()
