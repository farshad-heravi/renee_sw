#!/usr/bin/env python3
"""Self-check of the cell admin helpers (no docker needed except the last check):
    python3 cell_bringups/cell_admin/test_server.py
"""
import time

import server as s

assert s.parse_env_overrides("BT_FILE=a.xml\n# comment\nBT_BLACKBOARD=x=1;y=2\n") == \
    {'BT_FILE': 'a.xml', 'BT_BLACKBOARD': 'x=1;y=2'}
for bad in ['lower=1', 'NOEQUALS', 'A B=1']:
    try:
        s.parse_env_overrides(bad)
        raise SystemExit(f'accepted {bad!r}')
    except ValueError:
        pass

run = {'state': 'running'}
assert s.exclusive_conflict(['bt-zenoh'], {'tool-console-zenoh': run})
assert s.exclusive_conflict(['tool-console-zenoh'], {'bt-zenoh': run})
assert not s.exclusive_conflict(['bt-zenoh'], {'tool-console-zenoh': {'state': 'exited'}})
assert not s.exclusive_conflict(['ur-zenoh'], {'tool-console-zenoh': run})

job = s.JOBS.start('t', ['bash', '-c', 'echo hi; echo $FOO; exit 3'], {'FOO': 'bar'})
time.sleep(0.5)
j = s.JOBS.snapshot()[0]
assert j['done'] and j['rc'] == 3 and 'hi\nbar' in j['output'], j

services = s.known_services()   # needs docker compose
missing = [x for p in s.PHASES for x in p['services'] if x not in services]
assert not missing, f'phase services not in docker-compose.yaml: {missing}'
print('ok')

# fp_probe against a fake fp_pose_service (same framing), then a closed port.
import json, socket, struct, threading
srv = socket.socket(); srv.bind(('127.0.0.1', 0)); srv.listen(1)
def fake():
    c, _ = srv.accept()
    n = struct.unpack('>I', c.recv(4, socket.MSG_WAITALL))[0]
    c.recv(n + 3 + 4, socket.MSG_WAITALL)
    r = json.dumps({'ok': False, 'error': "unknown object 'x'; known: ['transversal9', 'vertical3']"}).encode()
    c.sendall(struct.pack('>I', len(r)) + r); c.close()
threading.Thread(target=fake, daemon=True).start()
p = s.fp_probe('127.0.0.1', srv.getsockname()[1])
assert p['answering'] and p['objects'] == ['transversal9', 'vertical3'], p
port = srv.getsockname()[1]; srv.close()
p = s.fp_probe('127.0.0.1', port)
assert p['host_up'] and not p['answering'] and 'nothing listening' in p['error'], p
print('fp_probe ok')
