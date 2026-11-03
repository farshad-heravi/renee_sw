#!/bin/bash
# Scan-pose generator on the real robot (`scan-generator-zenoh` service); never moves the robot.
# Serves the /generate_scan_poses action and publishes the latched /scan_trajectory (used by
# execute_scan_trajectory.xml in bt-zenoh and by scan-markers-zenoh). Needs the Campetella
# (campetella-zenoh) and, to validate poses in the real experiments, /camera_placement
# (arm-action-servers-zenoh). Results go to renee_trajectory_generation/config/trajectories/<date>/<name>_<HHMMSS>/
# (trajectory.yaml, coverage.npz, machine.glb, experiment.yaml; symlink install). use_sim_time comes from the experiment YAML (experiment.node_parameters).
# SCAN_EXPERIMENT (default mapping_real_v3), SCAN_RUN_ON_START (default false): generate at startup.
# SCAN_VIEWER (default true) also starts the web viewer + rosbridge on http://<host>:SCAN_VIEWER_PORT
# (default 8091, rosbridge on SCAN_VIEWER_ROSBRIDGE_PORT, default 9090); the container stops if any process exits.
# SCAN_GENERIC_GENERATOR (default true) also starts trajectory_generator_node (/generate_trajectory), which
# the viewer's Generate panel and the BT GenerateTrajectory node use.
# Goal example:
#   ros2 action send_goal --feedback /generate_scan_poses renee_trajectory_generation/action/GenerateScanPoses "{experiment: mapping_real_v3, use_cache: true}"
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

pids=()
stop_all() {
    trap - TERM INT EXIT
    [ ${#pids[@]} -gt 0 ] && kill -INT "${pids[@]}" 2>/dev/null
    wait
}
trap 'stop_all; exit 0' TERM INT
trap stop_all EXIT

ros2 launch renee_trajectory_generation scan_pose_generator.launch.py \
    experiment:=${SCAN_EXPERIMENT:-mapping_real_v3} run_on_start:=${SCAN_RUN_ON_START:-false} &
pids+=($!)
if [ "${SCAN_GENERIC_GENERATOR:-true}" = "true" ]; then
    ros2 launch renee_trajectory_generation trajectory_generator.launch.py use_sim_time:=false &
    pids+=($!)
fi
if [ "${SCAN_VIEWER:-true}" = "true" ]; then
    ros2 launch renee_trajectory_generation scan_viewer.launch.py \
        port:=${SCAN_VIEWER_PORT:-8091} rosbridge_port:=${SCAN_VIEWER_ROSBRIDGE_PORT:-9090} &
    pids+=($!)
    echo "scan viewer: http://localhost:${SCAN_VIEWER_PORT:-8091}"
fi

set +e
wait -n
status=$?
echo "scan-generator-zenoh: a process exited (status $status), stopping" >&2
exit $status
