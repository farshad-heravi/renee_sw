#!/bin/bash
# Docking station as a reference on the real robot (`docking-station-zenoh` service), no Gazebo.
# Provides /docking_station_robot_description and TF robot_map -> docking_station_link for RViz and
# the scan viewer. Pose in robot_map (m, rad): DOCK_X/Y/YAW (required), DOCK_Z (default 0, floor).
# DOCK_YAW: direction the station's reflector face looks at (towards the docking robot).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

for name in DOCK_X DOCK_Y DOCK_YAW; do
  if [ -z "${!name:-}" ]; then
    echo "[docking-station] ${name} is not set: give the station pose in robot_map (.env or environment)" >&2
    exit 1
  fi
done

exec ros2 launch campetella_sim spawn_docking_station.launch.py parent_frame:=robot_map \
    use_sim_time:=false x:=${DOCK_X} y:=${DOCK_Y} z:=${DOCK_Z:-0.0} yaw:=${DOCK_YAW}
