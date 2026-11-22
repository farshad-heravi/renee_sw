#!/bin/bash
# Real-robot BT executor (`bt-zenoh` service): runs renee_bt_node directly instead of
# renee_bt.launch.py, which only adds a 5 s start delay and parameter plumbing; this keeps
# real-robot BT tests independent of it (use_sim_time is always false).
# BT_FILE (default tool_changeing_v2.xml): file name in renee_behavior_tree/behavior_tree/ or an absolute path.
# BT_SCAN_TRAJECTORY_FILE, BT_CAPTURE_SESSION_DIR, BT_CAPTURE_SOURCE, BT_BLACKBOARD, BT_MANAGED:
#   passed as the parameters scan_trajectory_file, capture_session_dir, capture_source, bt_blackboard,
#   managed only when non-empty.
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

bt_file="${BT_FILE:-tool_changeing_v2.xml}"
if [[ "$bt_file" != /* ]]; then
  bt_file="$(ros2 pkg prefix renee_behavior_tree)/share/renee_behavior_tree/behavior_tree/$bt_file"
fi
if [ ! -f "$bt_file" ]; then
  echo "[bt_zenoh] behavior tree file not found: $bt_file" >&2
  exit 1
fi
echo "[bt_zenoh] behavior tree: $bt_file"

param_args=()
[ -n "${BT_SCAN_TRAJECTORY_FILE:-}" ] && param_args+=(-p "scan_trajectory_file:=${BT_SCAN_TRAJECTORY_FILE}")
[ -n "${BT_CAPTURE_SESSION_DIR:-}" ] && param_args+=(-p "capture_session_dir:=${BT_CAPTURE_SESSION_DIR}")
[ -n "${BT_CAPTURE_SOURCE:-}" ] && param_args+=(-p "capture_source:=${BT_CAPTURE_SOURCE}")
[ -n "${BT_BLACKBOARD:-}" ] && param_args+=(-p "bt_blackboard:=${BT_BLACKBOARD}")
[ -n "${BT_MANAGED:-}" ] && param_args+=(-p "managed:=${BT_MANAGED}")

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
