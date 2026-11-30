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
# CAMERA_PLACEMENT_CHECK_BASE_COSTMAP (default true): false skips the live global costmap check of a given
#   base (validation then checks the static map; laser obstacles are left to Nav2 at execution).
# ARM_START_DETECT_6D_POSE (default false): also run detect_6d_pose_server.py (/detect_6d_pose).
# FP_POSE_HOST (default 127.0.0.1), FP_POSE_PORT (default 7791): FoundationPose service it calls
# DETECT_DEBUG_DIR (default "" = off): directory for its debug images (captured frame + detection
#   overlay per sample); DETECT_DEBUG_BOXES: object boxes drawn on them ("name:minx,..,maxz;...", m).
#   (fp_pose_service.py in renee_vision_modules, e.g. the GPU workstation 192.168.10.103).
# ARM_START_RECORD_ROBOT_STATE (default true): also run record_robot_state_server.py (/record_robot_state).
# ARM_START_VISUAL_SERVO (default false): also run visual_servo_action_server.py (/visual_servo, node
#   visual_servo_server: screw / box face of the Jetson camera stream, or a TF frame). Params config/visual_servo_real.yaml, or
#   config/visual_servo_sim.yaml with sim time; in sim it first loads forward_velocity_controller
#   (inactive) into /robot/controller_manager (config/visual_servo_sim_controllers.yaml).
# ARM_START_BOX_SERVO_PREP (default false): also run box_servo_prep_server.py (/prepare_box_servo, node
#   box_servo_prep_server): FoundationPose + box reference + servo params for a box_stream goal (servo_console
#   keys f + b + goalparams as one action). Needs /detect_6d_pose, the camera stream (VISUAL_SERVO_STREAM_*)
#   and /robot/tools/state; the servo parameters are set on /visual_servo_server.
# ARM_START_SCREW_SERVO_PREP (default false): also run screw_servo_prep_server.py (/prepare_screw_servo, node
#   screw_servo_prep_server): YOLO (SCREW_YOLO_HOST:SCREW_YOLO_PORT, default 192.168.10.103:7792) + screw
#   reference of the taught target for a circle_stream goal (servo_console select + p as one action).
# ARM_START_SCREW_ENGAGE (default false): also run screw_engage_server.py (/engage_screw, node
#   screw_engage_server): UR force mode engagement of the screwdriver bit (real UR only: force_mode_controller,
#   /force_torque_sensor_broadcaster/wrench, /io_and_status_controller/zero_ftsensor).
#   It also serves /unscrew_screw (HOTO screwdriver UNSCREW_SLOW + force-mode following; needs /screwdriver/set_mode).
# SCREW_ENGAGE_PARAMS (default config/screw_engage_real.yaml of renee_action_servers): parameters file of
#   screw_engage_server (contact_method, lock_*, sweep_start_sign, ...; see the comments in that file). The file is re-read at the
#   start of every /engage_screw and /unscrew_screw goal (params_file), so a YAML edit needs no restart (it wins over ros2 param set).
# ARM_START_SCREWDRIVER_BRIDGE (default false): also run screwdriver_bridge (/screwdriver/set_mode, /screwdriver/status):
#   UDP to the HOTO screwdriver board at SCREWDRIVER_HOST (default 192.168.0.150) port 4210. Run ONE bridge only.
# VISUAL_SERVO_STREAM_HOST (default 127.0.0.1), VISUAL_SERVO_STREAM_PORT (default 7790): camera stream it reads.
# VISUAL_SERVO_CAMERA_FRAME (default "" = camera_frame of the params file): optical frame of the camera that
#   streams (needs a TF from robot_arm_tool0).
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
    -p camera_placement.check_base_costmap:=${CAMERA_PLACEMENT_CHECK_BASE_COSTMAP:-true} \
    -r /robot/joint_states:=${CAMERA_PLACEMENT_JOINT_STATES_TOPIC:-/robot/joint_states} &
fi
if [ "${ARM_START_DETECT_6D_POSE:-false}" = "true" ]; then
  fp="${FP_POSE_HOST:-127.0.0.1}:${FP_POSE_PORT:-7791}"
  # FoundationPose may run on another machine: say loudly if it isn't up instead of failing per goal.
  if timeout 3 bash -c "</dev/tcp/${fp%:*}/${fp#*:}" 2>/dev/null; then
    echo "[arm-action-servers] FoundationPose reachable at $fp"
  else
    echo "[arm-action-servers] ERROR: FoundationPose NOT reachable at $fp, /detect_6d_pose will fail" >&2
  fi
  ros2 run renee_action_servers detect_6d_pose_server.py --ros-args \
    -r __node:=detect_6d_pose_server -p use_sim_time:="$sim_time" \
    -p fp_host:="${FP_POSE_HOST:-127.0.0.1}" -p fp_port:="${FP_POSE_PORT:-7791}" \
    -p debug_dir:="${DETECT_DEBUG_DIR:-}" -p debug_boxes:="${DETECT_DEBUG_BOXES:-}" &
fi
if [ "${ARM_START_RECORD_ROBOT_STATE:-true}" = "true" ]; then
  ros2 run renee_action_servers record_robot_state_server.py --ros-args \
    -r __node:=record_robot_state_server -p use_sim_time:="$sim_time" &
fi
if [ "${ARM_START_VISUAL_SERVO:-false}" = "true" ]; then
  servo_config="$(ros2 pkg prefix renee_action_servers)/share/renee_action_servers/config"
  servo_params="$servo_config/visual_servo_real.yaml"
  if [ "$sim_time" = "true" ]; then
    servo_params="$servo_config/visual_servo_sim.yaml"
    ros2 run controller_manager spawner forward_velocity_controller --inactive \
      -c /robot/controller_manager -p "$servo_config/visual_servo_sim_controllers.yaml" \
      || { echo "[arm-action-servers] could not load forward_velocity_controller" >&2; exit 1; }
  fi
  ros2 run renee_action_servers visual_servo_action_server.py --ros-args \
    -r __node:=visual_servo_server -p use_sim_time:="$sim_time" \
    --params-file "$servo_params" \
    -p stream_host:="${VISUAL_SERVO_STREAM_HOST:-127.0.0.1}" \
    -p stream_port:="${VISUAL_SERVO_STREAM_PORT:-7790}" \
    ${VISUAL_SERVO_CAMERA_FRAME:+-p camera_frame:="$VISUAL_SERVO_CAMERA_FRAME"} &
fi
if [ "${ARM_START_BOX_SERVO_PREP:-false}" = "true" ]; then
  ros2 run renee_action_servers box_servo_prep_server.py --ros-args \
    -r __node:=box_servo_prep_server -p use_sim_time:="$sim_time" \
    -p stream_host:="${VISUAL_SERVO_STREAM_HOST:-127.0.0.1}" \
    -p stream_port:="${VISUAL_SERVO_STREAM_PORT:-7790}" &
fi
if [ "${ARM_START_SCREW_SERVO_PREP:-false}" = "true" ]; then
  ros2 run renee_action_servers screw_servo_prep_server.py --ros-args \
    -r __node:=screw_servo_prep_server -p use_sim_time:="$sim_time" \
    -p stream_host:="${VISUAL_SERVO_STREAM_HOST:-127.0.0.1}" \
    -p stream_port:="${VISUAL_SERVO_STREAM_PORT:-7790}" \
    -p yolo_host:="${SCREW_YOLO_HOST:-192.168.10.103}" \
    -p yolo_port:="${SCREW_YOLO_PORT:-7792}" &
fi
if [ "${ARM_START_SCREW_ENGAGE:-false}" = "true" ]; then
  screw_engage_params="${SCREW_ENGAGE_PARAMS:-$(ros2 pkg prefix renee_action_servers)/share/renee_action_servers/config/screw_engage_real.yaml}"
  ros2 run renee_action_servers screw_engage_server.py --ros-args \
    -r __node:=screw_engage_server -p use_sim_time:="$sim_time" \
    --params-file "$screw_engage_params" -p params_file:="$screw_engage_params" &
fi
if [ "${ARM_START_SCREWDRIVER_BRIDGE:-false}" = "true" ]; then
  ros2 run screwdriver_bridge bridge --ros-args -p host:="${SCREWDRIVER_HOST:-192.168.0.150}" \
    -p use_sim_time:=false &
fi
wait -n; echo "[arm-action-servers] an action server exited, stopping" >&2; kill $(jobs -p) 2>/dev/null; exit 1
