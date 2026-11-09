#!/bin/bash
# Only the ZED CaptureCameraFrames server (/capture_camera_frames), see the camera-server service in
# docker-compose.yaml. Extra launch args are passed through, e.g. a different camera_frames config.
set -e
cd /renee
# Retry because sourcing install/setup.bash occasionally fails to extend
# AMENT_PREFIX_PATH, which makes ros2 report packages as missing.
for i in $(seq 1 8); do
  source install/setup.bash
  [ "${#AMENT_PREFIX_PATH}" -gt 1000 ] && break
  sleep 1
done
# CAMERA_FRAME: optical frame stamped on the captures; wrist_camera_calibrated_optical_frame uses the
# hand-eye calibration (needs wrist-calibration-tf(-zenoh) running).
exec ros2 launch renee_action_servers bringup_actions.launch.py \
  start_moveit:=false start_arm_motion_servers:=false start_camera_frames:=true \
  camera_frame:="${CAMERA_FRAME:-robot_arm_rgbd_camera_left_camera_optical_frame}" "$@"
