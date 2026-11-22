#!/bin/bash
# Renato, the operator's interface (renee_dot submodule) on the real robot (`dot-zenoh` service):
# page on http://127.0.0.1:${DOT_PORT:-8765}, live 3-D twin on http://127.0.0.1:7000/static/.
# Follows twin-zenoh (/renee_twin/state, event_result, operator_alert and its event log in
# $TWIN_ROOT/results) and writes only /renee_dot/operator_report and /renee_dot/branch_choice,
# after the operator presses Confirm. Never commands the robot. Nothing subscribes to those two
# topics yet: their names are a proposal (renee_dot/notes/interfaces_ros2.md).
#
# LLM: Ollama on the host's 127.0.0.1:11434 (host network); without it Renato uses its rules.
# Env: TWIN_ROOT (default /renee/src/renee_sw/renee_twin), DOT_PORT (8765),
# DOT_ARGS (extra run_dot.py flags, e.g. "--no-llm --session cell1").
# Other PCs' browsers: DOT_ARGS="--host <LAN IP>" (page :DOT_PORT, twin iframe :7000 on this host).
set -e
cd /renee
source install/setup.bash

DOT_ROOT=/renee/src/renee_sw/renee_dot
export RENEE_TWIN_ROOT=${TWIN_ROOT:-/renee/src/renee_sw/renee_twin}
if [ ! -f "$DOT_ROOT/scripts/run_dot.py" ]; then
  echo "[dot] $DOT_ROOT not found: git submodule update --init renee_dot" >&2
  exit 1
fi
if [ ! -f "$RENEE_TWIN_ROOT/export/scene.json" ]; then
  echo "[dot] $RENEE_TWIN_ROOT/export/scene.json not found: add the renee_twin submodule (or set TWIN_ROOT)" >&2
  exit 1
fi
if ! python3 -c "import fastapi, uvicorn, meshcat, openai" 2>/dev/null; then
  echo "[dot] Python packages missing: docker compose build zenoh-router (renee-zenoh:jazzy)" >&2
  exit 1
fi

echo "[dot] twin $RENEE_TWIN_ROOT, page http://127.0.0.1:${DOT_PORT:-8765}"
# DOT_ARGS unquoted on purpose: several flags.
exec python3 "$DOT_ROOT/scripts/run_dot.py" --ros --port "${DOT_PORT:-8765}" ${DOT_ARGS:-}
