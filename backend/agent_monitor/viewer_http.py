"""HTTP transport for the local Agent MonitorBar viewer and telemetry API."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
from pathlib import Path
import secrets
import threading
from urllib.parse import parse_qs, urlsplit

from .controller import ControlError


APP_ID = "agent-monitorbar-local-v1"
ASSETS = Path(__file__).resolve().parent / "web"


class ViewerServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address, catalogue, key=None):
        super().__init__(address, ViewerHandler)
        self.catalogue = catalogue
        self.key = key or secrets.token_urlsafe(32)
        self.origin = "http://127.0.0.1:%d" % self.server_port


class ViewerHandler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def _normalized_path(self, raw_path):
        if raw_path == "/monitor":
            return "/"
        if raw_path.startswith("/monitor/"):
            return raw_path[len("/monitor") :]
        return raw_path

    def allowed(self):
        hosts = {
            "127.0.0.1:%d" % self.server.server_port,
            "localhost:%d" % self.server.server_port,
        }
        return (
            self.headers.get("Host") in hosts
            and self.headers.get("Sec-Fetch-Site") != "cross-site"
            and self.headers.get("Origin", self.server.origin)
            in {self.server.origin, "http://localhost:%d" % self.server.server_port}
        )

    def send_data(
        self, body, kind="application/json; charset=utf-8", status=200, cache=False, tag=None
    ):
        if not isinstance(body, bytes):
            body = json.dumps(body, ensure_ascii=False).encode()
        tag = tag or '"' + hashlib.sha256(body).hexdigest()[:24] + '"'
        if cache and self.headers.get("If-None-Match") == tag:
            self.send_response(304)
            self.send_header("ETag", tag)
            self.end_headers()
            return
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; script-src 'self' 'nonce-%s'; style-src 'self'; img-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'"
            % self.server.key,
        )
        self.send_header("ETag", tag)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        if not self.allowed():
            self.send_data({"error": "只允许本机窗口访问"}, status=403)
            return
        url = urlsplit(self.path)
        path = self._normalized_path(url.path)
        if path == "/health":
            self.send_data({"app": APP_ID, "origin": self.server.origin})
        elif path in ("/", "/index.html"):
            html = (ASSETS / "index.html").read_text(encoding="utf-8").replace("__KEY__", self.server.key)
            self.send_data(html.encode("utf-8"), "text/html; charset=utf-8")
        elif path in ("/app.js", "/style.css"):
            mime = "text/javascript" if path.endswith(".js") else "text/css"
            self.send_data((ASSETS / path[1:]).read_bytes(), mime + "; charset=utf-8")
        elif path.startswith("/api/"):
            if not secrets.compare_digest(self.headers.get("X-Viewer-Key", ""), self.server.key):
                self.send_data({"error": "请刷新查看窗口"}, status=403)
                return
            if path == "/api/sessions":
                self.send_data(self.server.catalogue.list_sessions())
            elif path in ("/api/conversation", "/api/detail"):
                query = parse_qs(url.query)
                sid = query.get("id", [""])[0]
                cursor = query.get("cursor", [""])[0]
                try:
                    if path == "/api/detail":
                        result = self.server.catalogue.detail(
                            sid, cursor, int(query.get("part", ["0"])[0])
                        )
                        self.send_data(
                            result or {"error": "会话已移出监控列表。"},
                            status=200 if result else 404,
                        )
                    else:
                        body, tag = self.server.catalogue.response(
                            sid, cursor, self.headers.get("If-None-Match", "")
                        )
                        if not tag:
                            self.send_data({"error": "会话已移出监控列表。"}, status=404)
                        else:
                            self.send_data(body or b"", cache=True, tag=tag)
                except (ValueError, OSError) as exc:
                    self.send_data(
                        {
                            "error": str(exc)
                            if isinstance(exc, ValueError)
                            else "记录暂时不可读，请返回最新内容重试。"
                        },
                        status=409,
                    )
            else:
                self.send_data({"error": "未知入口"}, status=404)
        else:
            self.send_data({"error": "未知入口"}, status=404)

    do_HEAD = do_GET

    def do_POST(self):
        if not self.allowed() or not secrets.compare_digest(
            self.headers.get("X-Viewer-Key", ""), self.server.key
        ):
            self.send_data({"error": "无权操作"}, status=403)
            return
        path = self._normalized_path(urlsplit(self.path).path)
        if path == "/api/stop":
            self.send_data({"stopped": True})
            self.server.catalogue.stop.set()
            threading.Thread(target=self.server.shutdown, daemon=True).start()
        elif path == "/api/sessions/seen":
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 4096 or self.headers.get_content_type() != "application/json":
                    raise ValueError("已读请求格式不正确。")
                body = json.loads(self.rfile.read(length))
                if not isinstance(body, dict) or not isinstance(body.get("id"), str):
                    raise ValueError("已读请求缺少会话 ID。")
                ok = self.server.catalogue.mark_seen(body["id"], body.get("anchor"))
                self.send_data({"ok": ok}, status=200)
            except (ValueError, OSError):
                self.send_data({"error": "无法标记会话已读。"}, status=400)
        elif path == "/api/agent/stop":
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 4096 or self.headers.get_content_type() != "application/json":
                    raise ControlError("停止请求格式不正确。", 400)
                body = json.loads(self.rfile.read(length))
                if (
                    not isinstance(body, dict)
                    or not isinstance(body.get("id"), str)
                    or not isinstance(body.get("token"), str)
                ):
                    raise ControlError("停止请求格式不正确。", 400)
                result = self.server.catalogue.stop_agent(body["id"], body["token"])
                self.send_data(result, status=202)
            except ControlError as exc:
                self.send_data({"error": str(exc)}, status=exc.status)
            except (ValueError, OSError):
                self.send_data({"error": "无法读取停止请求，请刷新后重试。"}, status=400)
        else:
            self.send_data({"error": "未知入口"}, status=404)
