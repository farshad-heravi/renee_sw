#!/bin/bash
# MoveIt-backed arm action servers (see the arm-action-servers service in docker-compose.yaml):
#   arm_motion_plan_server       -> /moveit_arm_motion_plan
#   arm_joint_motion_plan_server -> /moveit_arm_joint_motion_plan
# Needs move_group running (the `moveit` service in sim, `ur-real` on the real arm).
# ARM_ACTION_SERVERS_SIM_TIME: true / false / auto (default; true if /clock is being published).
set -e
cd /renee
source install/setup.bash
wait_for_ros --timeout 300 action /robot/move_action
sim_time="${ARM_ACTION_SERVERS_SIM_TIME:-auto}"
if [ "$sim_time" = "auto" ]; then
  if wait_for_ros --timeout 5 topic /clock --msg >/dev/null 2>&1; then sim_time=true; else sim_time=false; fi
fi
echo "[arm-action-servers] use_sim_time:=$sim_time"
for exe in arm_motion_plan_server arm_joint_motion_plan_server; do
  ros2 run renee_action_servers "$exe" --ros-args -r __node:="$exe" -p use_sim_time:="$sim_time" \
    -p move_group_namespace:=robot -p planning_group:=arm &
done
wait -n; echo "[arm-action-servers] an action server exited, stopping" >&2; kill $(jobs -p) 2>/dev/null; exit 1
