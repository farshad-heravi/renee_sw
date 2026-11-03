#!/bin/bash
# Campetella CAD as a reference on the real robot (`campetella-zenoh` service), no Gazebo.
# Provides /campetella_robot_description and TF robot_map -> campetella_base_link for the scan
# generators and RViz. Pose in robot_map (m, rad): CAMPETELLA_X/Y/Z/YAW. Defaults (2026-10-28):
# x/y shifted by [+0.178, -0.017] so the CAD transversal 9 (CO102019) matches its FoundationPose
# detection from the wrist camera (3 samples, quality 0.92, rms 0.5 mm; yaw kept). z = 1.000 from a
# tape measurement: transversal 9 top face ~0.94 m above the floor (CAD z -0.060), beam bottom on
# the stands' top bar at 0.80 m (CAD z -0.200), as in world renee_room.sdf; the detection height
# varies +-1.3 cm between views, so it is not used for z. xyz [-1.873, 0.392, 1.000], yaw -2.8807 rad
# (-165.05 deg). Before: [-2.051, 0.409, 1.0] (4 cart supports fitted to map
# real_robot_environment_v4, 2026-10-23); earlier [-1.885, 0.353], -167 deg.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

exec ros2 launch campetella_sim spawn_campetella.launch.py gazebo:=false parent_frame:=robot_map \
    use_sim_time:=false x:=${CAMPETELLA_X:--1.873} y:=${CAMPETELLA_Y:-0.392} \
    z:=${CAMPETELLA_Z:-1.000} yaw:=${CAMPETELLA_YAW:--2.8807}
