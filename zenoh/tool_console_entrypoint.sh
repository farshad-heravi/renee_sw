#!/bin/bash
# Real-robot tool changing web console (`tool-console-zenoh` service): tool_console.py, HTTP on
# port 8092 (host network). A script, not a `bash -c` compose command (see tool_scene_entrypoint.sh).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash
exec ros2 run campetella_sim tool_console.py --ros-args \
    -p use_sim_time:=false -p bt_use_sim_time:=false -p port:=8092
