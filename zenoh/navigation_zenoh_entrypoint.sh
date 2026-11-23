#!/bin/bash
set -e
cd /renee
source install/setup.bash
# Real-robot Nav2 bring-up for the ROS 2 RB-Vogui over rmw_zenoh
# (`navigate-zenoh` service). Zenoh variant of navigation_real_entrypoint.sh
# (`navigate-real`, legacy ROS 1 rover via vogui_ros1_ros2_bridge, untouched),
# analogous to navigation_entrypoint.sh (Gazebo-sim `navigate-sim` service).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# The rover is ROS 2 on rmw_zenoh (domain 38).
# Localization comes from localize-zenoh (this host's slam_toolbox + map_server
# on /map, robot_map -> robot_odom), not the rover's AMCL. Two overrides beyond use_sim:=false (see
# nav2_task.launch.py comments):
# - controller_config/behavior_config: controller_server_zenoh.yaml (MPPI) and
#   behavior_server_real.yaml, which set enable_stamped_cmd_vel: false and
#   use_sim_time: false in their nested local_costmap/behavior_server blocks.
# - cmd_vel_topic:=move_base/cmd_vel: the plain-Twist input of the rover's
#   twist_mux (the rover's own velocity_smoother is its only other publisher).
# bt_navigator_zenoh.yaml / bond_timeout: longer action-ack (500 ms) and bond (10 s)
# timeouts, since every message goes through the Zenoh router (see that file).
# Plus a collision_monitor between Nav2 and move_base/cmd_vel (the rover's own
# safety lasers/PLC are not active — see collision_monitor_zenoh.yaml).
# NAV_MOTION_MODEL: omni (default; MPPI Omni + SmacPlanner2D, turns in place) or ackermann
# (MPPI Ackermann + Hybrid-A* Reeds-Shepp, car-like, *_ackermann.yaml configs).
# COLLISION_MODE picks the lasers it uses: both (default) | front | rear | none;
# switch at runtime with `ros2 run renee_rbvogui_navigation collision_mode <mode>`.

# The rover's own Nav2 (screen session `navigation`, namespace /robot) has the
# same node and action names as ours, so both running at once would clash
# (duplicate lifecycle managers, two bt_navigators, two cmd_vel publishers).
# Stop it first; ROVER_STOP_NAV=false skips this if it was stopped manually.
source /rover_screen_stop.sh
rover_stop_screen_or_exit navigation navigation_complete.launch.py navigate_zenoh ROVER_STOP_NAV

# Front laser (scan_filtered) is filtered by localize-zenoh.
# Rear laser feeds the local costmap too (RPP can reverse); drop its chassis
# self-hits the same way localize-zenoh does for the front laser.
scan_footprint_filter --ros-args -r __node:=rear_scan_footprint_filter \
    -r scan_in:=/robot/rear_laser/scan -r scan_out:=/robot/rear_laser/scan_filtered &
case "${NAV_MOTION_MODEL:-omni}" in
  omni)
    controller_yaml=controller_server_zenoh.yaml
    planner_yaml=planner_server_zenoh.yaml ;;
  ackermann)
    controller_yaml=controller_server_zenoh_ackermann.yaml
    planner_yaml=planner_server_real_ackermann.yaml ;;
  *)
    echo "[navigate-zenoh] NAV_MOTION_MODEL must be omni or ackermann, got '${NAV_MOTION_MODEL}'" >&2
    exit 1 ;;
esac
echo "[navigate-zenoh] motion model ${NAV_MOTION_MODEL:-omni}: $controller_yaml, $planner_yaml"
# No RViz here: the navigation RViz (slam_zenoh.rviz) is opened by localize-zenoh.
ros2 launch renee_rbvogui_navigation navigation.launch.py use_sim:=false robot_id:=robot \
    controller_config:=$RENEE_SRC_PATH/renee_rbvogui_navigation/config/$controller_yaml \
    planner_config:=$RENEE_SRC_PATH/renee_rbvogui_navigation/config/$planner_yaml \
    bt_nav_to_pose_xml:=$RENEE_SRC_PATH/renee_rbvogui_navigation/config/behavior_trees/navigate_to_pose_real.xml \
    bt_navigator_config:=$RENEE_SRC_PATH/renee_rbvogui_navigation/config/bt_navigator_zenoh.yaml \
    bond_timeout:=${NAV_BOND_TIMEOUT:-10.0} \
    behavior_config:=$RENEE_SRC_PATH/renee_rbvogui_navigation/config/behavior_server_real.yaml \
    cmd_vel_topic:=move_base/cmd_vel \
    use_collision_monitor:=true \
    collision_monitor_config:=$RENEE_SRC_PATH/renee_rbvogui_navigation/config/collision_monitor_zenoh.yaml \
    collision_mode:=${COLLISION_MODE:-both}
