#!/bin/bash
set -e
cd /renee
source install/setup.bash
# Real-robot localization for the ROS 2 RB-Vogui over rmw_zenoh
# (`localize-zenoh` service). Zenoh variant of localize_real_entrypoint.sh
# (`localize-real`, legacy ROS 1 rover via vogui_ros1_ros2_bridge, untouched):
# same slam_toolbox + map_server, but it first stops the rover's own
# localization and does not publish the rover model itself.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)

# The rover's own localization (screen session `localization`: amcl, map_server
# on /robot/robot_map, slam_toolbox mapping) also publishes robot_map ->
# robot_odom and would clash with ours; stop it first.
# ROVER_STOP_LOCALIZATION=false skips this if it was stopped manually.
source /rover_screen_stop.sh
rover_stop_screen_or_exit localization localization_complete.launch.py localize_zenoh ROVER_STOP_LOCALIZATION

# Rover model for RViz's RobotModel display (RViz reads /robot/robot_description
# from the rover over Zenoh); navigate-zenoh reuses this RViz window.
# Excluded for now: /robot_description comes from the UR driver's
# real_rsp.launch.py (bringup_actions real_robot:=true), base + arm; a second
# publisher here would race it and break the UR controller_manager.
# ros2 launch renee_bringup_utils real_robot_model.launch.py &
# Drop front-laser returns that hit the robot's own chassis before
# slam_toolbox sees them (scan_topic: /robot/front_laser/scan_filtered);
# unfiltered, they get mapped as specks along the driven path — see
# renee_bringup_utils/scan_footprint_filter.py.
scan_footprint_filter --ros-args -r __node:=front_scan_footprint_filter \
    -r scan_in:=/robot/front_laser/scan -r scan_out:=/robot/front_laser/scan_filtered &
# slam_zenoh.rviz: slam_real.rviz with the RobotModel on /robot_description
# (base + arm + tool changer v3 rack + mounting plate, latched by ur-zenoh's
# real_rsp.launch.py) instead of /rover_description, which nothing publishes
# on the ROS 2 rover; the model appears once ur-zenoh is up.
ros2 run rviz2 rviz2 -d $RENEE_SRC_PATH/configs/slam_zenoh.rviz &
# /relocalize (std_srvs/Trigger): republishes the current robot_map -> robot_base_footprint as
# /initialpose so slam_toolbox re-matches from there (called by the grasp BT before detecting).
# /relocalize_global (Trigger): no initial guess; matches the laser scans against the whole /map
# (+ machine region check) and publishes /initialpose when the match is good (robot lost at startup).
relocalize_service --ros-args -p map_frame:=robot_map -p base_frame:=robot_base_footprint &
# slam_toolbox localizes (robot_map -> robot_odom) but its live, re-rendered
# map goes to /slam_map; map_server serves the fixed maps/${REAL_MAP}.yaml on
# /map for Nav2's static layer (same launch as the Gazebo-sim `localize-sim`,
# see localization_sim.launch.py). REAL_MAP selects both the map yaml/pgm and
# the slam_toolbox posegraph, so they must come from the same save.
REAL_MAP=${REAL_MAP:-real_robot_environment_v4}
echo "[localize_zenoh] REAL_MAP=$REAL_MAP"
ros2 launch renee_bringup_utils localization_sim.launch.py use_sim_time:=false \
    slam_params_file:=$RENEE_SRC_PATH/configs/mapper_params_localization_real.yaml \
    map:=$RENEE_SRC_PATH/maps/$REAL_MAP.yaml \
    map_file_name:=$RENEE_SRC_PATH/maps/$REAL_MAP
