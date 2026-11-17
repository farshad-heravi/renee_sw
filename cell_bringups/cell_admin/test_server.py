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
