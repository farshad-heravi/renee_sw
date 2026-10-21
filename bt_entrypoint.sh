#!/bin/bash
set -e
cd /renee
source install/setup.bash
# ros2 launch rejects an empty `name:=`: pass bt_blackboard only when BT_BLACKBOARD is set.
extra_args=()
if [ -n "${BT_BLACKBOARD:-}" ]; then
  extra_args+=("bt_blackboard:=${BT_BLACKBOARD}")
fi
ros2 launch renee_behavior_tree renee_bt.launch.py \
  use_sim_time:=${BT_USE_SIM_TIME:-true} behavior_tree_file:=${BT_FILE:-tool_changeing.xml} \
  "${extra_args[@]}"
