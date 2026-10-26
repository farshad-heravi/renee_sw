#!/bin/bash
# Scan-pose generator on the real robot (`scan-generator-zenoh` service); never moves the robot.
# Serves the /generate_scan_poses action and publishes the latched /scan_trajectory (used by
# execute_scan_trajectory.xml in bt-zenoh and by scan-markers-zenoh). Needs the Campetella
# (campetella-zenoh) and, to validate poses in the real experiments, /camera_placement
# (arm-action-servers-zenoh). Results go to renee_trajectory_generation/config/trajectories
# (symlink install). use_sim_time comes from the experiment YAML (experiment.node_parameters).
# SCAN_EXPERIMENT (default mapping_real_v3), SCAN_RUN_ON_START (default false): generate at startup.
# Goal example:
#   ros2 action send_goal --feedback /generate_scan_poses renee_trajectory_generation/action/GenerateScanPoses "{experiment: mapping_real_v3, use_cache: true}"
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

exec ros2 launch renee_trajectory_generation scan_pose_generator.launch.py \
    experiment:=${SCAN_EXPERIMENT:-mapping_real_v3} run_on_start:=${SCAN_RUN_ON_START:-false}
