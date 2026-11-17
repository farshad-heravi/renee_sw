#!/bin/bash
# RENEE digital twin (renee_twin submodule, package renee_twin_ros) on the real robot (`twin-zenoh`
# service): Campetella parts' disassembly state, AIR defects, operator alerts, the rover's pose and its
# Nav2 goal/path, in RViz. Representation only: it never commands the robot.
#
# Choices for the ROS 2 rover over Zenoh (the twin was written for the ROS 1 bridge):
# - rover_urdf:=none (TWIN_ROVER_URDF): the rover already publishes its own model and /tf_static; the
#   twin's rover URDF would publish a second arm and a global /robot_description.
# - the machine is placed where campetella-zenoh puts it (CAMPETELLA_X/Y/Z/YAW, same defaults as
#   zenoh/campetella_zenoh_entrypoint.sh), as the machine_pose parameter of twin_node.
#   TWIN_MACHINE_POSE=registration: start empty; the machine appears when a registration arrives
#   (cad_registration registration.json via `ros2 run renee_twin_ros twin_registration <file>` or
#   /renee_twin/registration). A registration always replaces the machine_pose placement.
# - Nav2 topics: the goal sent from RViz (/robot/goal_pose) and the planner's /robot/plan.
#
# Env: TWIN_ROOT (default /renee/src/renee_sw/renee_twin), TWIN_RVIZ (true), TWIN_ROVER_URDF (none),
# TWIN_NAV_GOAL_TOPIC, TWIN_NAV_PATH_TOPIC, TWIN_POLE_SKELETONS_TOPIC (empty = off), TWIN_Q_TOPIC.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

TWIN_ROOT=${TWIN_ROOT:-/renee/src/renee_sw/renee_twin}
if [ ! -f "$TWIN_ROOT/export/scene.json" ]; then
  echo "[twin] $TWIN_ROOT/export/scene.json not found: add the renee_twin submodule (or set TWIN_ROOT)" >&2
  exit 1
fi
if ! ros2 pkg prefix renee_twin_ros >/dev/null 2>&1; then
  echo "[twin] package renee_twin_ros not built: run the builder service" >&2
  exit 1
fi

if [ "${TWIN_MACHINE_POSE:-}" = "registration" ]; then
  machine_pose=none
else
  machine_pose=${TWIN_MACHINE_POSE:-${CAMPETELLA_X:--1.873},${CAMPETELLA_Y:-0.392},${CAMPETELLA_Z:-1.000},${CAMPETELLA_YAW:--2.8807}}
fi
echo "[twin] root $TWIN_ROOT, machine_pose '$machine_pose'"
# ros2 launch refuses an empty value (`name:=`): an empty topic (= off) goes as "none".
or_none() { echo "${1:-none}"; }

exec ros2 launch renee_twin_ros twin.launch.py \
    twin_root:="$TWIN_ROOT" \
    rover_urdf:="${TWIN_ROVER_URDF:-none}" \
    machine_pose:="$machine_pose" \
    nav_goal_topic:="$(or_none "${TWIN_NAV_GOAL_TOPIC-/robot/goal_pose}")" \
    nav_path_topic:="$(or_none "${TWIN_NAV_PATH_TOPIC-/robot/plan}")" \
    pole_skeletons_topic:="$(or_none "${TWIN_POLE_SKELETONS_TOPIC-}")" \
    q_topic:="${TWIN_Q_TOPIC:-/renee_twin/joint_states}" \
    rviz:="${TWIN_RVIZ:-true}"
