#!/bin/bash
set -e
cd /renee
source install/setup.bash
# BT_FILE is required (no default tree, so nothing moves by accident): file name in
# renee_behavior_tree/behavior_tree/ or an absolute path.
if [ -z "${BT_FILE:-}" ]; then
  echo "[bt] BT_FILE is required. Available:" >&2
  ls "$(ros2 pkg prefix renee_behavior_tree)/share/renee_behavior_tree/behavior_tree" | grep '\.xml$' | sed 's/^/  /' >&2
  exit 1
fi
# ros2 launch rejects an empty `name:=`: pass bt_blackboard only when BT_BLACKBOARD is set.
extra_args=()
if [ -n "${BT_BLACKBOARD:-}" ]; then
  extra_args+=("bt_blackboard:=${BT_BLACKBOARD}")
fi
if [ -n "${BT_BLACKBOARD_FILE:-}" ]; then
  extra_args+=("bt_blackboard_file:=${BT_BLACKBOARD_FILE}")
fi
ros2 launch renee_behavior_tree renee_bt.launch.py \
  use_sim_time:=${BT_USE_SIM_TIME:-true} behavior_tree_file:=${BT_FILE} \
  "${extra_args[@]}"
