#!/bin/bash
# Real-robot tool changing web console (`tool-console-zenoh` service): tool_console.py, HTTP on
# port 8092 (host network). A script, not a `bash -c` compose command (see tool_scene_entrypoint.sh).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash
# The BT it starts reads the same variables as bt-zenoh (see bt_zenoh_entrypoint.sh): BT_GRIPPER_CONFIG,
# BT_IO_CONFIG, BT_TOOL_OBJECTS_CONFIG, BT_STATIC_FRAMES_CONFIG (file names in renee_behavior_tree/config/
# or absolute paths) and BT_LOAD_TOOL_OBJECTS (default false). Unlike bt-zenoh, an empty gripper / I/O
# config falls back to grippers_real.yaml / io_real.yaml, not the node's sim defaults. An empty
# BT_STATIC_FRAMES_CONFIG means no static task frames (packaged tool_stations.yaml is the sim v2 rack;
# tool-scene-zenoh owns the real tools).
config_dir="$(ros2 pkg prefix renee_behavior_tree)/share/renee_behavior_tree/config"
config_path() {  # file name in config_dir, absolute path, or empty
  if [ -z "$1" ] || [[ "$1" == /* ]]; then echo "$1"; else echo "$config_dir/$1"; fi
}
bt_params=(
  "gripper_config:=$(config_path "${BT_GRIPPER_CONFIG:-grippers_real.yaml}")"
  "io_config:=$(config_path "${BT_IO_CONFIG:-io_real.yaml}")"
  "load_tool_objects:=${BT_LOAD_TOOL_OBJECTS:-false}"
)
[ -n "${BT_TOOL_OBJECTS_CONFIG:-}" ] && bt_params+=("tool_objects_config:=$(config_path "$BT_TOOL_OBJECTS_CONFIG")")
if [ -n "${BT_STATIC_FRAMES_CONFIG:-}" ]; then
  bt_params+=("static_frames_config:=$(config_path "$BT_STATIC_FRAMES_CONFIG")")
else
  bt_params+=('static_frames_config:=""')  # YAML empty string: no static task frames
fi
# bt_params as a YAML string list: each item single-quoted ('' escapes a quote inside).
bt_params_yaml=""
for param in "${bt_params[@]}"; do
  bt_params_yaml+="${bt_params_yaml:+, }'${param//\'/\'\'}'"
done
echo "[tool_console] BT parameters: [${bt_params_yaml}]"

exec ros2 run campetella_sim tool_console.py --ros-args \
    -p use_sim_time:=false -p bt_use_sim_time:=false -p port:=8092 \
    -p "bt_params:=[${bt_params_yaml}]"
