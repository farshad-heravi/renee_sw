#!/usr/bin/env python3
"""Cell admin: web page to start, stop and monitor the demo's docker compose services.

Runs on the demo PC (host, not in a container), next to docker-compose.yaml:
    python3 cell_bringups/cell_admin/server.py            # http://127.0.0.1:8099
    python3 cell_bringups/cell_admin/server.py --host 0.0.0.0 --port 8099   # reachable from the LAN (no auth!)

Standard library only. Every action is a `docker compose` call with a list of arguments (no shell), on
services that exist in the compose file. Phases follow DEMO_LAUNCH.md.
"""
import argparse
import ast
import json
import os
import re
import socket
import struct
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

REPO = Path(__file__).resolve().parents[2]          # renee_sw (docker-compose.yaml, .env)
PAGE = Path(__file__).with_name('index.html')

# DEMO_LAUNCH.md phases. oneshot: exits 0 when done (not an error).
PHASES = [
    {'id': 'rover', 'title': '3 · Rover: router, clock, localization, Nav2',
     'services': ['zenoh-router', 'rover-clock-sync', 'localize-zenoh', 'navigate-zenoh']},
    {'id': 'world', 'title': '4 · World references',
     'services': ['campetella-zenoh', 'docking-station-zenoh']},
    {'id': 'arm', 'title': '5 · Arm, tool scene, arm action servers',
     'note': 'External Control must run on the pendant.',
     'services': ['ur-zenoh', 'tool-scene-zenoh', 'arm-action-servers-zenoh']},
    {'id': 'gripper', 'title': '6 · Gripper (RG6 via rover tunnel)', 'services': ['gripper-zenoh']},
    {'id': 'camera', 'title': '7 · Wrist camera + hand-eye',
     'services': ['jetson-code-sync', 'jetson-camera-tunnel', 'camera-server-zenoh', 'wrist-calibration-tf-zenoh']},
    {'id': 'screw', 'title': '8 · Screw detection',
     'services': ['vision-screw-pose-zenoh', 'screw-detection-action-server-zenoh']},
    {'id': 'twin', 'title': '9 · Digital twin + Renato', 'services': ['twin-zenoh', 'dot-zenoh']},
    {'id': 'bt', 'title': '10 · Demo behavior tree', 'services': ['bt-zenoh'], 'env': True},
]
ONESHOT = {'rover-clock-sync', 'jetson-code-sync'}
# Both run a BT executor on the same arm and tools (DEMO_LAUNCH.md phase 10).
EXCLUSIVE = [{'bt-zenoh', 'tool-console-zenoh'}]
ENV_KEY = re.compile(r'^[A-Z_][A-Z0-9_]*$')


def read_env():
    env = {}
    try:
        for line in (REPO / '.env').read_text().splitlines():
            m = re.match(r'^\s*([A-Z_][A-Z0-9_]*)=([^#\s]*)', line)
            if m:
                env[m.group(1)] = m.group(2).strip('"\'')
    except OSError:
        pass
    return env


def compose_base():
    return ['docker', 'compose', '--project-directory', str(REPO), '--profile', 'vision', '--profile', 'vision-fp']


def compose(*args, timeout=30):
    r = subprocess.run(compose_base() + list(args), capture_output=True, text=True, timeout=timeout)
    return r.returncode, r.stdout, r.stderr


_project = {}


def load_project():
    """Project name and service names, read once (`docker compose config` takes ~1.6 s).
    Restart the server after adding services to docker-compose.yaml."""
    rc, out, err = compose('config', '--format', 'json')
    if rc != 0:
        raise RuntimeError(f'docker compose config failed: {err.strip()}')
    cfg = json.loads(out)
    _project.update(name=cfg['name'], services=set(cfg['services']))


def known_services():
    if not _project:
        load_project()
    return _project['services']


def container_states():
    """service -> {state, health, status, exit_code} (latest container per service).
    Plain `docker ps` filtered by the compose project label: ~0.3 s instead of ~1.8 s for `compose ps`."""
    known_services()
    r = subprocess.run(['docker', 'ps', '-a', '--filter', f'label=com.docker.compose.project={_project["name"]}',
                        '--format', '{{json .}}'], capture_output=True, text=True, timeout=15)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    states = {}
    for line in r.stdout.splitlines():
        c = json.loads(line)
        labels = c.get('Labels', '')
        svc = re.search(r'(?:^|,)com\.docker\.compose\.service=([^,]+)', labels)
        if not svc or 'com.docker.compose.oneoff=True' in labels:   # skip `compose run` containers
            continue
        health = c.get('HealthStatus', '')
        exited = re.match(r'Exited \((-?\d+)\)', c.get('Status', ''))
        states[svc.group(1)] = {'state': c.get('State', ''), 'health': '' if health == 'none' else health,
                                'status': c.get('Status', ''), 'exit_code': int(exited.group(1)) if exited else 0}
    return states


def tcp_ok(host, port, timeout=1.0):
    try:
        with socket.create_connection((host, int(port)), timeout=timeout):
            return True
    except (OSError, ValueError):
        return False


def fp_probe(host, port):
    """Health of fp_pose_service.py (renee_vision_modules) without using the GPU: a request for an
    unknown object is answered at once with the list of loaded objects.
    -> {target, host_up, answering, objects, ms, error}"""
    out = {'target': f'{host}:{port}', 'host_up': False, 'answering': False, 'objects': [], 'ms': None, 'error': ''}
    req = json.dumps({'object_name': '__cell_admin_probe__', 'rgb_shape': [1, 1, 3], 'depth_shape': [1, 1],
                      'K': [1, 0, 0, 0, 1, 0, 0, 0, 1], 'min_quality': 1.0}).encode()
    t0 = time.time()
    try:
        s = socket.create_connection((host, int(port)), timeout=2)
    except ConnectionRefusedError:
        out.update(host_up=True, error='host up, nothing listening on the port (service stopped, or bound to 127.0.0.1)')
        return out
    except (OSError, ValueError) as e:
        out['error'] = f'host unreachable ({e})'
        return out
    out['host_up'] = True
    try:
        with s:
            s.settimeout(5)
            s.sendall(struct.pack('>I', len(req)) + req + bytes(3) + bytes(4))
            n = struct.unpack('>I', s.recv(4, socket.MSG_WAITALL))[0]
            resp = json.loads(s.recv(n, socket.MSG_WAITALL))
    except (OSError, ValueError, struct.error) as e:
        out['error'] = f'port open but no valid answer ({e})'
        return out
    out['ms'] = round((time.time() - t0) * 1000)
    out['answering'] = True
    # shortcut: the protocol has no "list objects" request, so parse the error text; update if it changes.
    m = re.search(r'known: (\[.*\])', resp.get('error', ''))
    try:
        out['objects'] = ast.literal_eval(m.group(1)) if m else []
    except (ValueError, SyntaxError):
        pass
    if not m:
        out['error'] = f'unexpected answer: {resp}'
    return out


def network_checks():
    env = read_env()
    checks = [
        ('Rover Zenoh router', env.get('VOGUI_IP', '192.168.0.200'), 7447),
        ('UR dashboard', env.get('UR_ROBOT_IP', '192.168.10.10'), 29999),
    ]
    with ThreadPoolExecutor(len(checks) + 1) as ex:
        fp = ex.submit(fp_probe, env.get('FP_POSE_HOST', '127.0.0.1'), env.get('FP_POSE_PORT', '7791'))
        results = list(ex.map(lambda c: tcp_ok(c[1], c[2]), checks))
        return {'checks': [{'name': n, 'target': f'{h}:{p}', 'ok': ok} for (n, h, p), ok in zip(checks, results)],
                'fp': fp.result(), 'time': time.time()}


class Jobs:
    """Compose commands run in the background: `up -d` blocks until healthy dependencies (minutes)."""

    def __init__(self, keep=30):
        self.lock = threading.Lock()
        self.jobs = []
        self.keep = keep
        self.next_id = 1

    def start(self, label, cmd, env=None):
        with self.lock:
            job = {'id': self.next_id, 'label': label, 'cmd': ' '.join(cmd), 'started': time.time(),
                   'done': False, 'rc': None, 'output': ''}
            self.next_id += 1
            self.jobs = (self.jobs + [job])[-self.keep:]
        threading.Thread(target=self._run, args=(job, cmd, env), daemon=True).start()
        return job['id']

    def _run(self, job, cmd, env):
        try:
            p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                 env={**os.environ, **(env or {})}, cwd=REPO)
            for line in p.stdout:
                with self.lock:
                    job['output'] = (job['output'] + line)[-20000:]
            rc = p.wait()
        except OSError as e:
            rc = -1
            job['output'] += str(e)
        with self.lock:
            job['done'], job['rc'] = True, rc

    def snapshot(self):
        with self.lock:
            return [dict(j) for j in reversed(self.jobs)]


JOBS = Jobs()


def parse_env_overrides(text):
    """'KEY=value' per line -> dict. Raises ValueError on bad keys."""
    env = {}
    for line in (text or '').splitlines():
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        key, sep, value = line.partition('=')
        if not sep or not ENV_KEY.match(key.strip()):
            raise ValueError(f'bad env line: {line!r} (expected KEY=value)')
        env[key.strip()] = value.strip()
    return env


def exclusive_conflict(services, states):
    for group in EXCLUSIVE:
        for s in services:
            if s in group:
                for other in group - {s}:
                    if states.get(other, {}).get('state') == 'running' and other not in services:
                        return f'{s} must not run together with {other} (stop {other} first)'
    return None


def do_action(action, services, env_text):
    valid = known_services()
    bad = [s for s in services if s not in valid]
    if not services or bad:
        raise ValueError(f'unknown services: {bad or "none given"}')
    if action == 'start':
        env = parse_env_overrides(env_text)
        conflict = exclusive_conflict(services, container_states())
        if conflict:
            raise ValueError(conflict)
        cmd = compose_base() + ['up', '-d'] + services
    elif action in ('stop', 'restart'):
        env = None
        cmd = compose_base() + [action] + services
    else:
        raise ValueError(f'unknown action {action!r}')
    return JOBS.start(f'{action} {" ".join(services)}', cmd, env)


class Handler(BaseHTTPRequestHandler):
    allowed_hosts = set()

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, body, ctype='application/json'):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        try:
            self.send_response(code)
            self.send_header('Content-Type', ctype)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass   # the browser left (page reload / tab closed) before the answer

    def _host_ok(self):
        # DNS-rebinding guard: only answer requests addressed to this server by IP/localhost.
        host = (self.headers.get('Host') or '').rsplit(':', 1)[0].strip('[]')
        return host in self.allowed_hosts

    def do_GET(self):
        if not self._host_ok():
            return self._send(403, {'error': 'bad Host header'})
        url = urlparse(self.path)
        q = parse_qs(url.query)
        try:
            if url.path == '/':
                return self._send(200, PAGE.read_bytes(), 'text/html; charset=utf-8')
            if url.path == '/api/status':
                return self._send(200, {'phases': PHASES, 'oneshot': sorted(ONESHOT),
                                        'states': container_states(), 'jobs': JOBS.snapshot(),
                                        'time': time.time()})
            if url.path == '/api/checks':
                return self._send(200, network_checks())
            if url.path == '/api/logs':
                svc = q.get('service', [''])[0]
                tail = max(1, min(int(q.get('tail', ['200'])[0]), 5000))
                if svc not in known_services():
                    return self._send(400, {'error': f'unknown service {svc!r}'})
                rc, out, err = compose('logs', '--no-color', '--timestamps', '--tail', str(tail), svc)
                return self._send(200, {'service': svc, 'text': out + err})
            return self._send(404, {'error': 'not found'})
        except Exception as e:   # report to the page instead of dropping the connection
            return self._send(500, {'error': str(e)})

    def do_POST(self):
        # Custom header: a cross-site page can't send it without a CORS preflight, which we never allow.
        if not self._host_ok() or self.headers.get('X-Cell-Admin') != '1':
            return self._send(403, {'error': 'forbidden'})
        if urlparse(self.path).path != '/api/action':
            return self._send(404, {'error': 'not found'})
        try:
            body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0)) or b'{}'))
            job = do_action(body.get('action'), list(body.get('services') or []), body.get('env', ''))
            return self._send(200, {'job': job})
        except ValueError as e:
            return self._send(400, {'error': str(e)})
        except Exception as e:
            return self._send(500, {'error': str(e)})


def main():
    ap = argparse.ArgumentParser(description='Cell admin web page (docker compose services).')
    ap.add_argument('--host', default='127.0.0.1', help='bind address (default 127.0.0.1; no auth, keep it local)')
    ap.add_argument('--port', type=int, default=8099)
    a = ap.parse_args()
    load_project()   # fail now if docker compose can't read the project
    Handler.allowed_hosts = {'127.0.0.1', 'localhost', '::1', a.host, socket.gethostname()}
    if a.host == '0.0.0.0':
        # this host's addresses, read once: re-run the server after changing network
        Handler.allowed_hosts |= set(subprocess.run(['hostname', '-I'], capture_output=True, text=True).stdout.split())
    print(f'cell admin: http://{a.host}:{a.port}  (project {REPO})')
    ThreadingHTTPServer((a.host, a.port), Handler).serve_forever()


if __name__ == '__main__':
    main()
