#!/bin/bash
set -e
cd /renee
source install/setup.bash
# UR_HEADLESS_MODE=true: pendant in Remote mode, the driver sends the control
# script itself. false: start External Control on the pendant (Local mode).
# UR_ROBOT_IP: the arm's LAN address. UR_REVERSE_IP: this host's address on
# that same LAN (the External Control URCap on the pendant must point at it).
# Standalone arm: no rover TF/localization is running, so give MoveIt a fixed
# robot_map (identity) and the rover's fixed footprint->base->chassis offsets
# (rbvogui URDF) that the arm TF hangs from. Set UR_STATIC_MAP_TF=false when the
# rover stack (bridge-real/localize-real) is also up: it already owns these frames.
if [ "${UR_STATIC_MAP_TF:-true}" = "true" ]; then
    ros2 run tf2_ros static_transform_publisher --frame-id robot_map --child-frame-id robot_base_footprint &
    ros2 run tf2_ros static_transform_publisher --z 0.1165 --frame-id robot_base_footprint --child-frame-id robot_base_link &
    ros2 run tf2_ros static_transform_publisher --x -0.012 --z 0.1775 --frame-id robot_base_link --child-frame-id robot_chassis_link &
fi
# Arm model (ur5e, ur15, ...). Kinematics: UR_KINEMATICS_FILE, else this arm's factory
# calibration /renee/<ur_type>_calibration.yaml (extract it with ur_calibration, see
# renee_action_servers/README.md). No silent fallback to the nominal ur_description
# kinematics: that is only used with UR_ALLOW_NOMINAL_KINEMATICS=true.
UR_TYPE=${UR_TYPE:-ur15}
UR_KINEMATICS_FILE=${UR_KINEMATICS_FILE:-/renee/${UR_TYPE}_calibration.yaml}
if [ ! -f "$UR_KINEMATICS_FILE" ]; then
    if [ "${UR_ALLOW_NOMINAL_KINEMATICS:-false}" != "true" ]; then
        echo "[ur-real] ERROR: factory calibration $UR_KINEMATICS_FILE not found. Extract it with:" >&2
        echo "  ros2 launch ur_calibration calibration_correction.launch.py robot_ip:=\$UR_ROBOT_IP target_filename:=$UR_KINEMATICS_FILE" >&2
        echo "(or set UR_ALLOW_NOMINAL_KINEMATICS=true to run on nominal kinematics)" >&2
        exit 1
    fi
    echo "[ur-real] WARNING: $UR_KINEMATICS_FILE not found, using NOMINAL $UR_TYPE kinematics" >&2
    UR_KINEMATICS_FILE=$(ros2 pkg prefix ur_description)/share/ur_description/config/${UR_TYPE}/default_kinematics.yaml
fi
# Headless: switching the pendant Local -> Remote kills the driver's program; this
# resends it once the arm is back in Remote, powered and safety NORMAL.
<<<<<<< HEAD
# UR_PROGRAM_KEEPER=false (.env) turns it off (default true; 2026-11-27: the variable was set in .env
# but never read, so the keeper kept running and its "paused" resend broke a running program).
=======
# UR_PROGRAM_KEEPER=false disables this auto-recovery.
>>>>>>> aea8471f2421780b5798ac600656b675390c9a89
if [ "${UR_HEADLESS_MODE:-true}" = "true" ] && [ "${UR_PROGRAM_KEEPER:-true}" = "true" ]; then
    ur_program_keeper &
else
    echo "[ur-real] ur_program_keeper NOT started (UR_HEADLESS_MODE=${UR_HEADLESS_MODE:-true}, UR_PROGRAM_KEEPER=${UR_PROGRAM_KEEPER:-true})"
fi
# rover_frame_aliases: legacy ROS1 rover frame aliases (launch default, kept for
# ur-real); ur-zenoh sets ROVER_FRAME_ALIASES=false since the ROS 2 rover publishes
# robot_*_base_wheel and the docking contact itself.
# ros2_rover: ur-zenoh sets UR_ROS2_ROVER=true (move_group leaves
# /robot/robot_description to the rover); ur-real keeps false.
ros2 launch renee_rbvogui_plus_moveit_config start_moveit_real.launch.py \
    ur_type:=${UR_TYPE} \
    robot_ip:=${UR_ROBOT_IP:-192.168.0.101} \
    reverse_ip:=${UR_REVERSE_IP:-192.168.0.150} \
    kinematics_params_file:=${UR_KINEMATICS_FILE} \
    headless_mode:=${UR_HEADLESS_MODE:-true} \
    end_effector:=${UR_END_EFFECTOR:-none} \
    wrist_camera:=${UR_WRIST_CAMERA:-stereolabs_zed2i} \
    use_rviz:=${UR_USE_RVIZ:-true} \
    rover_frame_aliases:=${ROVER_FRAME_ALIASES:-true} \
    ros2_rover:=${UR_ROS2_ROVER:-false} \
    controller_spawner_timeout:=${UR_CONTROLLER_SPAWNER_TIMEOUT:-60}
