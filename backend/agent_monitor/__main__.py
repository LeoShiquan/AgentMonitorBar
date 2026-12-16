"""Standalone entry point for Agent MonitorBar's local read-only telemetry server."""
import argparse
import json
import os
from pathlib import Path
import signal
import sys
import threading
import time

from .viewer import Catalogue, ViewerServer


def _default_state_dir():
    return Path.home() / "Library" / "Application Support" / "Agent MonitorBar"


def _watch_parent(parent_pid, server, catalogue):
    """Shut down cleanly if the owning Agent MonitorBar.app exits or crashes."""
    while not catalogue.stop.is_set():
        if os.getppid() != parent_pid:
            catalogue.stop.set()
            threading.Thread(target=server.shutdown, daemon=True).start()
            return
        try:
            os.kill(parent_pid, 0)
        except ProcessLookupError:
            catalogue.stop.set()
            threading.Thread(target=server.shutdown, daemon=True).start()
            return
        except PermissionError:
            pass
        catalogue.stop.wait(1.0)


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="python3 -m agent_monitor",
        description="Agent MonitorBar local read-only telemetry server (Codex + Antigravity)",
    )
    parser.add_argument("--host", default="127.0.0.1", help="Loopback bind host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=18865, help="Port to bind (0 for ephemeral, default: 18865)")
    parser.add_argument("--codex-home", default=os.environ.get("CODEX_HOME", "~/.codex"))
    parser.add_argument("--claude-home", default=os.environ.get("CLAUDE_HOME", "~/.claude"))
    parser.add_argument("--agy-home", default=os.environ.get("AGY_HOME", "~/.gemini/antigravity/brain"))
    parser.add_argument("--state-dir", default=os.environ.get("AGENT_MONITOR_STATE_DIR", str(_default_state_dir())))
    parser.add_argument("--parent-pid", type=int, default=0, help="Exit automatically when this parent PID terminates")
    args = parser.parse_args(argv)

    if args.host not in ("127.0.0.1", "localhost"):
        print("ERROR: Agent MonitorBar only binds to loopback (127.0.0.1 / localhost).", file=sys.stderr)
        return 2

    catalogue = Catalogue(
        codex_home=args.codex_home,
        claude_home=args.claude_home,
        agy_home=args.agy_home,
        state_dir=args.state_dir,
    )
    # Run an initial poll in the background right away while binding immediately so startup is instant.
    poller = threading.Thread(target=catalogue.run, daemon=True)
    poller.start()

    try:
        server = ViewerServer((args.host, args.port), catalogue)
    except OSError:
        if args.port != 0:
            # Fall back to an ephemeral port if the default port is busy.
            server = ViewerServer((args.host, 0), catalogue)
        else:
            raise

    def _handle_signal(_signum, _frame):
        catalogue.stop.set()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    if args.parent_pid > 1:
        watcher = threading.Thread(
            target=_watch_parent, args=(args.parent_pid, server, catalogue), daemon=True
        )
        watcher.start()

    ready = {
        "event": "ready",
        "origin": server.origin,
        "port": server.server_port,
        "key": server.key,
    }
    print(json.dumps(ready), flush=True)

    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        catalogue.stop.set()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
