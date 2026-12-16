"""Stop only a verified, dedicated local Codex exec process on macOS."""
import ctypes
from dataclasses import dataclass
import hashlib
import os
from pathlib import Path
import signal
import struct
import subprocess
import sys
import threading
import time


class ControlError(Exception):
    def __init__(self, message, status=409):
        super().__init__(message)
        self.status = status


@dataclass(frozen=True)
class Target:
    pid: int
    birth: tuple
    kind: str
    paths: tuple


def cli_kind(argv):
    """Only recognize exec as the first CLI subcommand, never a word in a prompt."""
    values = {'-c', '--config', '--enable', '--disable', '--remote', '--remote-auth-token-env',
              '-m', '--model', '-p', '--profile', '-s', '--sandbox', '-C', '--cd',
              '-a', '--ask-for-approval', '--local-provider', '--add-dir'}
    flags = {'--strict-config', '--oss', '--approve-for-me', '--dangerously-bypass-approvals-and-sandbox',
             '--dangerously-bypass-hook-trust', '--worktree', '--search', '--no-alt-screen', '--no-daemon'}
    index = 1
    while index < len(argv):
        token = argv[index]
        if token in values:
            index += 2
        elif token in flags:
            index += 1
        elif token.startswith('--') and token.split('=', 1)[0] in values and '=' in token:
            index += 1
        elif any(token.startswith(short) and len(token) > 2 for short in ('-c', '-m', '-p', '-s', '-C', '-a')):
            index += 1
        else:
            return 'exec' if token in ('exec', 'e') else 'shared'
    return 'shared'


class BsdInfo(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint32) for name in
                ('flags', 'status', 'xstatus', 'pid', 'ppid', 'uid', 'gid', 'ruid', 'rgid', 'svuid', 'svgid', 'reserved')]
    _fields_ += [('comm', ctypes.c_char * 16), ('name', ctypes.c_char * 32)]
    _fields_ += [(name, ctypes.c_uint32) for name in ('nfiles', 'pgid', 'jobc', 'tdev', 'tpgid', 'nice')]
    _fields_ += [('start_sec', ctypes.c_uint64), ('start_usec', ctypes.c_uint64)]


class MacProbe:
    def __init__(self, home):
        self.home = Path(home).resolve()
        self.error = ''
        self.lib = ctypes.CDLL('/usr/lib/libproc.dylib') if sys.platform == 'darwin' else None
        self.libc = ctypes.CDLL(None) if self.lib else None

    def identity(self, pid):
        if not self.lib or pid <= 1 or pid == os.getpid():
            return None
        info = BsdInfo()
        if self.lib.proc_pidinfo(pid, 3, 0, ctypes.byref(info), ctypes.sizeof(info)) != ctypes.sizeof(info):
            return None
        if info.uid != os.getuid() or info.status == 5:
            return None
        return (info.uid, info.start_sec, info.start_usec)

    def argv(self, pid):
        mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
        buffer = ctypes.create_string_buffer(262144)
        size = ctypes.c_size_t(len(buffer))
        if self.libc.sysctl(mib, 3, buffer, ctypes.byref(size), None, 0):
            return []
        data = buffer.raw[:size.value]
        if len(data) < 5:
            return []
        argc = struct.unpack_from('i', data)[0]
        end = data.find(b'\0', 4)
        if not 0 < argc < 8192 or end < 0:
            return []
        executable = os.fsdecode(data[4:end])
        if Path(executable).name != 'codex':
            return []
        offset = end + 1
        while offset < len(data) and data[offset] == 0:
            offset += 1
        # Parse argv only; never inspect environment variables.
        return [os.fsdecode(value) for value in data[offset:].split(b'\0', argc)[:argc]]

    def scan(self):
        if not self.lib:
            self.error = '停止功能目前只支持本机 macOS 的独立 Codex CLI 调用。'
            return []
        try:
            result = subprocess.run(['/usr/sbin/lsof', '-nP', '-Fpcfan', '-a', '-u', str(os.getuid()), '-c', 'codex'],
                                    capture_output=True, text=True, timeout=3)
        except (OSError, subprocess.TimeoutExpired):
            self.error = '暂时无法核对 Agent 进程，请稍后重试。'
            return []
        if result.returncode not in (0, 1):
            self.error = '没有权限核对 Agent 进程。'
            return []
        self.error = ''
        paths, pid, access = {}, None, ''
        for line in result.stdout.splitlines():
            if line.startswith('p'):
                pid = int(line[1:]) if line[1:].isdigit() else None
            elif line.startswith('f'):
                access = ''
            elif line.startswith('a'):
                access = line[1:]
            elif line.startswith('n') and pid and access in ('w', 'u'):
                path = Path(line[1:]).resolve()
                if path.suffix == '.jsonl' and self.home in path.parents and 'sessions' in path.parts:
                    paths.setdefault(pid, set()).add(str(path.resolve()))
        targets = []
        for pid, opened in paths.items():
            birth = self.identity(pid)
            argv = self.argv(pid)
            if birth and argv and self.identity(pid) == birth:
                targets.append(Target(pid, birth, cli_kind(argv), tuple(sorted(opened))))
            else:
                self.error = '部分 Agent 进程暂时无法核对，请稍后重试。'
        return targets

    def alive(self, target):
        current = self.identity(target.pid)
        if current is not None:
            return current == target.birth
        try:
            os.kill(target.pid, 0)
        except ProcessLookupError:
            return False
        except PermissionError:
            pass
        # Failed inspection is not evidence of exit.
        return True

    def send(self, target, path, sig):
        # Re-scan immediately before signaling: PID, birth, command and sole writable log must match.
        path = str(Path(path).resolve())
        current = [t for t in self.scan() if str(path) in t.paths]
        if current != [target] or target.kind != 'exec' or target.paths != (str(path),) or not self.alive(target):
            raise ControlError('任务进程已变化，未执行停止。请刷新后重试。')
        os.kill(target.pid, sig)


class AgentController:
    def __init__(self, home, probe=None):
        self.probe = probe or MacProbe(home)
        self.targets = []
        self.operations = {}
        self.next_scan = 0
        self.lock = threading.RLock()

    def refresh(self, force=False):
        with self.lock:
            if not force and time.monotonic() < self.next_scan:
                return
            self.next_scan = time.monotonic() + 3
            self.targets = self.probe.scan()
            for operation in self.operations.values():
                if operation['state'] != 'pending':
                    continue
                if not self.probe.alive(operation['target']):
                    operation['state'] = 'stopped'
                elif time.monotonic() - operation['requested_at'] > 5:
                    if operation.get('terminated'):
                        operation.update(state='failed', message='进程仍未退出，请在启动它的终端检查。')
                    else:
                        try:
                            self.probe.send(operation['target'], operation['path'], signal.SIGTERM)
                            operation.update(terminated=True, requested_at=time.monotonic())
                        except (OSError, ControlError):
                            operation.update(state='failed', message='无法再次确认原进程，未执行后续终止。')

    def inspect(self, sid, path, generation, status):
        with self.lock:
            path = str(Path(path).resolve())
            operation = self.operations.get(sid)
            if operation and operation['generation'] == generation and operation['state'] in ('pending', 'stopped'):
                return {'can_stop': False, 'stop_token': '', 'stop_state': operation['state'],
                        'process_state': 'present' if operation['state'] == 'pending' else 'missing',
                        'stop_reason': '正在等待 Agent 退出。' if operation['state'] == 'pending' else '已确认原 Agent 进程退出。'}
            result = {'can_stop': False, 'stop_token': '', 'stop_state': '', 'stop_reason': '', 'process_state': 'ended'}
            if status not in ('运行中', '等待输出'):
                result['stop_reason'] = '该任务已结束。'
                return result
            candidates = [t for t in self.targets if str(path) in t.paths]
            if not candidates:
                result['process_state'] = 'unknown' if self.probe.error else 'missing'
                result['stop_reason'] = self.probe.error or '当前未找到这条记录的运行进程，无需停止。历史对话可在“全部”中查看。'
                return result
            result['process_state'] = 'present'
            if len(candidates) != 1:
                result['stop_reason'] = '这条记录对应多个进程，暂时无法单独停止。'
                return result
            target = candidates[0]
            if target.kind != 'exec' or target.paths != (str(path),):
                result['stop_reason'] = '会话由共享服务承载，不能在此终止整个服务。'
                return result
            token = hashlib.sha256(repr((sid, str(path), generation, target)).encode()).hexdigest()
            result.update(can_stop=True, stop_token=token)
            if operation and operation['generation'] == generation and operation['state'] == 'failed':
                result['stop_reason'] = operation['message']
            return result

    def request(self, sid, path, generation, status, token):
        with self.lock:
            path = str(Path(path).resolve())
            self.refresh(force=True)
            control = self.inspect(sid, path, generation, status)
            if control['stop_state'] in ('pending', 'stopped'):
                return control
            if not control['can_stop']:
                raise ControlError(control['stop_reason'])
            if not token or not secrets_equal(token, control['stop_token']):
                raise ControlError('当前任务已变化，请刷新后重新确认停止。')
            target = next(t for t in self.targets if str(path) in t.paths)
            try:
                self.probe.send(target, path, signal.SIGINT)
            except OSError as exc:
                raise ControlError('无法停止该进程（%s）。' % type(exc).__name__) from exc
            self.operations[sid] = {'target': target, 'path': str(path), 'generation': generation,
                                    'state': 'pending', 'requested_at': time.monotonic()}
            print('请求停止 Agent：%s pid=%d' % (sid, target.pid), flush=True)
            return self.inspect(sid, path, generation, status)


def secrets_equal(first, second):
    import secrets
    return isinstance(first, str) and secrets.compare_digest(first, second)
