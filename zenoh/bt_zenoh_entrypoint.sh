#!/bin/bash
# Real-robot BT executor (`bt-zenoh` service): runs renee_bt_node directly instead of
# renee_bt.launch.py, which only adds a 5 s start delay and parameter plumbing; this keeps
# real-robot BT tests independent of it (use_sim_time is always false).
# BT_FILE (required, no default): file name in renee_behavior_tree/behavior_tree/ or an absolute path.
# BT_ACTION_SERVER=true: no BT_FILE; serve /execute_bt (renee_interfaces/action/ExecuteBT) for the PSO and
#   run the tree of each goal (task_name = entry tree ID, task_param_* = root blackboard entries).
# BT_SCAN_TRAJECTORY_FILE, BT_CAPTURE_SOURCE, BT_BLACKBOARD, BT_MANAGED: passed as the parameters
#   scan_trajectory_file, capture_source, bt_blackboard, managed only when non-empty.
# BT_CAPTURE_SESSION_DIR (capture_session_dir): empty = new data/scan_sessions/<experiment>_<stamp>,
#   a bare name = data/scan_sessions/<name>, an absolute path as is.
# BT_GRIPPER_CONFIG, BT_IO_CONFIG, BT_TOOL_OBJECTS_CONFIG, BT_STATIC_FRAMES_CONFIG: Arcelik skill configs, file
#   names in renee_behavior_tree/config/ or absolute paths (compose defaults: grippers_real.yaml, io_real.yaml;
#   empty: node default = *_sim.yaml). BT_STATIC_FRAMES_CONFIG
#   defaults to none and BT_LOAD_TOOL_OBJECTS to false: the packaged tool_stations.yaml / tool_objects_*.yaml
#   describe the sim v2 rack, and tool-scene-zenoh already puts the real tools in the planning scene.
# BT_EXTRA_ARGS: extra `--ros-args` tokens, word-split (e.g. "-p foo:=1").
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

bt_tree_dir="$(ros2 pkg prefix renee_behavior_tree)/share/renee_behavior_tree/behavior_tree"
bt_file="${BT_FILE:-}"
if [ "${BT_ACTION_SERVER:-false}" = "true" ]; then
  bt_file="$bt_tree_dir/execute_bt"   # not loaded: names the capture session only
  echo "[bt_zenoh] serving /execute_bt with the trees of $bt_tree_dir"
else
  bt_file="${BT_FILE:-}"
  if [ -z "$bt_file" ]; then
    echo "[bt_zenoh] BT_FILE is required (no default tree, so nothing moves by accident). Available:" >&2
    ls "$bt_tree_dir" | grep '\.xml$' | sed 's/^/  /' >&2
    echo "Example: BT_FILE=tool_exchange.xml BT_BLACKBOARD=\"operation=check;clamp=3\" docker compose up bt-zenoh" >&2
    exit 1
  fi
  if [[ "$bt_file" != /* ]]; then
    bt_file="$(ros2 pkg prefix renee_behavior_tree)/share/renee_behavior_tree/behavior_tree/$bt_file"
  fi
  if [ ! -f "$bt_file" ]; then
    echo "[bt_zenoh] behavior tree file not found: $bt_file" >&2
    exit 1
  fi
  echo "[bt_zenoh] behavior tree: $bt_file"
fi

# Capture session (dataset) folder: empty -> a new <data>/scan_sessions/<experiment>_<YYYYmmdd_HHMMSS>
# (experiment from the trajectory YAML, else the tree name), so every run gets its own folder; a bare
# name (no '/') -> <data>/scan_sessions/<name>; an absolute path is used as is.
sessions_root="${RENEE_SRC_PATH:-/renee/src/renee_sw}/data/scan_sessions"
session_dir="${BT_CAPTURE_SESSION_DIR:-}"
if [ -z "$session_dir" ]; then
  session_name=""
  if [ -n "${BT_SCAN_TRAJECTORY_FILE:-}" ] && [ -f "$BT_SCAN_TRAJECTORY_FILE" ]; then
    session_name="$(sed -n 's/^experiment:[[:space:]]*//p' "$BT_SCAN_TRAJECTORY_FILE" | head -1 | tr -d "\"'")"
  fi
  [ -z "$session_name" ] && session_name="$(basename "$bt_file" .xml)"
  session_dir="$sessions_root/${session_name//[^A-Za-z0-9_.-]/_}_$(date +%Y%m%d_%H%M%S)"
elif [[ "$session_dir" != /* ]]; then
  session_dir="$sessions_root/$session_dir"
fi
if [ -e "$session_dir" ]; then
  echo "[bt_zenoh] WARNING: session folder already exists, recordings there will fail: $session_dir" >&2
fi
echo "[bt_zenoh] capture session: $session_dir"

param_args=()
[ -n "${BT_SCAN_TRAJECTORY_FILE:-}" ] && param_args+=(-p "scan_trajectory_file:=${BT_SCAN_TRAJECTORY_FILE}")
param_args+=(-p "capture_session_dir:=${session_dir}")
[ -n "${BT_CAPTURE_SOURCE:-}" ] && param_args+=(-p "capture_source:=${BT_CAPTURE_SOURCE}")
[ -n "${BT_BLACKBOARD:-}" ] && param_args+=(-p "bt_blackboard:=${BT_BLACKBOARD}")
# YAML file(s) of blackboard entries, comma-separated, name in renee_behavior_tree/config or absolute path.
[ -n "${BT_BLACKBOARD_FILE:-}" ] && param_args+=(-p "bt_blackboard_file:=${BT_BLACKBOARD_FILE}")
[ -n "${BT_MANAGED:-}" ] && param_args+=(-p "managed:=${BT_MANAGED}")
[ "${BT_ACTION_SERVER:-false}" = "true" ] && param_args+=(-p "action_server:=true")

config_dir="$(ros2 pkg prefix renee_behavior_tree)/share/renee_behavior_tree/config"
config_path() {  # file name in config_dir, absolute path, or empty
  if [ -z "$1" ] || [[ "$1" == /* ]]; then echo "$1"; else echo "$config_dir/$1"; fi
}
[ -n "${BT_GRIPPER_CONFIG:-}" ] && param_args+=(-p "gripper_config:=$(config_path "$BT_GRIPPER_CONFIG")")
[ -n "${BT_IO_CONFIG:-}" ] && param_args+=(-p "io_config:=$(config_path "$BT_IO_CONFIG")")
[ -n "${BT_TOOL_OBJECTS_CONFIG:-}" ] && param_args+=(-p "tool_objects_config:=$(config_path "$BT_TOOL_OBJECTS_CONFIG")")
if [ -n "${BT_STATIC_FRAMES_CONFIG:-}" ]; then
  param_args+=(-p "static_frames_config:=$(config_path "$BT_STATIC_FRAMES_CONFIG")")
else
  param_args+=(-p "static_frames_config:=''")  # YAML empty string: no static task frames
fi
param_args+=(-p "load_tool_objects:=${BT_LOAD_TOOL_OBJECTS:-false}")

# shellcheck disable=SC2086  # BT_EXTRA_ARGS is word-split on purpose
exec ros2 run renee_behavior_tree renee_bt_node --ros-args -r __node:=renee_bt_node \
    -p use_sim_time:=false -p "bt_file:=$bt_file" "${param_args[@]}" ${BT_EXTRA_ARGS:-}
