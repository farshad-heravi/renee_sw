#!/bin/bash
# Only the DetectScrew server (/detect_screw), see the screw-detection-action-server service in
# docker-compose.yaml. Extra launch args are passed through.
set -e
cd /renee
# Retry because sourcing install/setup.bash occasionally fails to extend
# AMENT_PREFIX_PATH, which makes ros2 report packages as missing.
for i in $(seq 1 8); do
  source install/setup.bash
  [ "${#AMENT_PREFIX_PATH}" -gt 1000 ] && break
  sleep 1
done
exec ros2 launch renee_action_servers bringup_actions.launch.py \
  start_moveit:=false start_arm_motion_servers:=false start_camera_frames:=false start_screw_pose:=true "$@"
