#!/bin/bash
# RViz markers of any generated scan trajectory (`scan-markers-zenoh` service). Always follows the
# latched /scan_trajectory, so any generator's result replaces the markers; output topic
# /scan_trajectory/markers (MarkerArray, Durability Transient Local in RViz).
# SCAN_MARKERS_STYLE (default axes): axes / arrow. SCAN_MARKERS_LOOK_AT (default true): draw look-at lines.
# SCAN_MARKERS_TRAJECTORY_FILE (default empty): trajectory YAML to preload (absolute path,
# e.g. /renee/src/renee_sw/renee_trajectory_generation/config/trajectories/<date>/<run>/trajectory.yaml).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

# ros2 launch rejects an empty `name:=`: pass trajectory_file only when set.
extra_args=()
if [ -n "${SCAN_MARKERS_TRAJECTORY_FILE:-}" ]; then
  extra_args+=("trajectory_file:=${SCAN_MARKERS_TRAJECTORY_FILE}")
fi
exec ros2 launch renee_trajectory_generation scan_markers.launch.py use_sim_time:=false \
    style:=${SCAN_MARKERS_STYLE:-axes} show_look_at:=${SCAN_MARKERS_LOOK_AT:-true} \
    "${extra_args[@]}"
