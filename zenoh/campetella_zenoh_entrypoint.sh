#!/bin/bash
# Campetella CAD as a reference on the real robot (`campetella-zenoh` service), no Gazebo.
# Provides /campetella_robot_description and TF robot_map -> campetella_base_link for the scan
# generators and RViz. Pose in robot_map (m, rad): CAMPETELLA_X/Y/Z/YAW. Defaults: the 4 cart supports
# fitted to the occupied cells of map real_robot_environment_v4 (2026-10-23, <= 5 cm per support):
# xyz [-2.051, 0.409, 1.0], yaw -2.8807 rad (-165.05 deg); was [-1.885, 0.353], -167 deg.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

exec ros2 launch campetella_sim spawn_campetella.launch.py gazebo:=false parent_frame:=robot_map \
    use_sim_time:=false x:=${CAMPETELLA_X:--2.051} y:=${CAMPETELLA_Y:-0.409} \
    z:=${CAMPETELLA_Z:-1.0} yaw:=${CAMPETELLA_YAW:--2.8807}
