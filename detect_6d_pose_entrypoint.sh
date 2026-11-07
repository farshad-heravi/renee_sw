#!/bin/bash
# Only the Detect6DPose server (/detect_6d_pose), see the detect-6d-pose-action-server service in
# docker-compose.yaml. Arguments are ROS parameters for the node, e.g.
#   /detect_6d_pose_entrypoint.sh -p fp_host:=192.168.10.103 -p fp_port:=7791
set -e
cd /renee
# Retry because sourcing install/setup.bash occasionally fails to extend
# AMENT_PREFIX_PATH, which makes ros2 report packages as missing.
for i in $(seq 1 8); do
  source install/setup.bash
  [ "${#AMENT_PREFIX_PATH}" -gt 1000 ] && break
  sleep 1
done
exec ros2 run renee_action_servers detect_6d_pose_server.py --ros-args "$@"
