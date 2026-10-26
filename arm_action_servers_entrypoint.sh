#!/bin/bash
# MoveIt-backed arm action servers (see the arm-action-servers service in docker-compose.yaml):
#   arm_motion_plan_server       -> /moveit_arm_motion_plan
#   arm_joint_motion_plan_server -> /moveit_arm_joint_motion_plan
# Needs move_group running (the `moveit` service in sim, `ur-real` on the real arm).
# ARM_ACTION_SERVERS_SIM_TIME: true / false / auto (default; true if /clock is being published).
# ARM_REQUIRE_CONFIRMATION (default false): plan only, show the plan in RViz (/robot/display_planned_path)
#   and execute after `ros2 topic pub --once /arm_motion_confirm std_msgs/msg/Bool "{data: true}"`.
# ARM_CONFIRMATION_TIMEOUT_S (default 600.0): seconds to wait for the operator before aborting.
# ARM_ROBOT_DESCRIPTION_TOPIC (default empty = /robot/robot_description): URDF topic for MoveGroupInterface
#   (its SRDF is <topic>_semantic); /robot_description on the ROS 2 rover (arm-action-servers-zenoh).
# ARM_START_CAMERA_PLACEMENT (default false): also run camera_placement_action_server (/camera_placement).
# CAMERA_PLACEMENT_DESCRIPTION_TOPIC (default /robot/robot_description): URDF topic it reads.
# CAMERA_PLACEMENT_JOINT_STATES_TOPIC (default /robot/joint_states): joint states topic it reads.
set -e
cd /renee
source install/setup.bash
wait_for_ros --timeout 300 action /robot/move_action
sim_time="${ARM_ACTION_SERVERS_SIM_TIME:-auto}"
if [ "$sim_time" = "auto" ]; then
  if wait_for_ros --timeout 5 topic /clock --msg >/dev/null 2>&1; then sim_time=true; else sim_time=false; fi
fi
echo "[arm-action-servers] use_sim_time:=$sim_time"
description_args=()
if [ -n "${ARM_ROBOT_DESCRIPTION_TOPIC:-}" ]; then
  description_args=(-p robot_description_topic:="$ARM_ROBOT_DESCRIPTION_TOPIC")
fi
for exe in arm_motion_plan_server arm_joint_motion_plan_server; do
  ros2 run renee_action_servers "$exe" --ros-args -r __node:="$exe" -p use_sim_time:="$sim_time" \
    -p require_confirmation:=${ARM_REQUIRE_CONFIRMATION:-false} \
    -p confirmation_timeout_s:=${ARM_CONFIRMATION_TIMEOUT_S:-600.0} \
    "${description_args[@]}" \
    -p move_group_namespace:=robot -p planning_group:=arm &
done
if [ "${ARM_START_CAMERA_PLACEMENT:-false}" = "true" ]; then
  ros2 run renee_action_servers camera_placement_action_server --ros-args \
    -r __node:=camera_placement_action_server -p use_sim_time:="$sim_time" \
    -p camera_placement.robot_description_topic:=${CAMERA_PLACEMENT_DESCRIPTION_TOPIC:-/robot/robot_description} \
    -r /robot/joint_states:=${CAMERA_PLACEMENT_JOINT_STATES_TOPIC:-/robot/joint_states} &
fi
wait -n; echo "[arm-action-servers] an action server exited, stopping" >&2; kill $(jobs -p) 2>/dev/null; exit 1
