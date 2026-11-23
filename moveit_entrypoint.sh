#!/bin/bash
set -e
cd /renee
source install/setup.bash
# SIM_END_EFFECTOR (default none): must match the Gazebo spawn (robot_spawn_entrypoint.sh).
ros2 launch renee_rbvogui_plus_moveit_config start_moveit.launch.py end_effector:=${SIM_END_EFFECTOR:-none}