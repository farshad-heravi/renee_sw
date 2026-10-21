#!/bin/bash
# Real-robot tool changer (`tool-scene-zenoh` service): the tool_scene_manager.py backend
# (renee_action_servers/config/tool_scene_real.yaml), which emulates the Gazebo DetachableJoint
# plugin, plus campetella_sim's tool_manager (mobile_manipulator_rbvogui_plus_moveit_config/
# config/tool_manager_tools_real.yaml) in the same container. If either exits, the other is
# stopped and the script exits non-zero. A script, not a `bash -c` compose command:
# the image's ros_entrypoint.sh eval's the command, which splits `bash -c "a && b"`.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

ros2 run renee_action_servers tool_scene_manager.py --ros-args \
    --params-file "$(ros2 pkg prefix renee_action_servers)/share/renee_action_servers/config/tool_scene_real.yaml" &
backend_pid=$!
ros2 run campetella_sim tool_manager --ros-args \
    --params-file "$(ros2 pkg prefix renee_rbvogui_plus_moveit_config)/share/renee_rbvogui_plus_moveit_config/config/tool_manager_tools_real.yaml" &
manager_pid=$!

stop_all() {
    # TERM, not INT: background jobs of a non-interactive shell ignore SIGINT.
    kill -TERM "$backend_pid" "$manager_pid" 2>/dev/null || true
    wait "$backend_pid" "$manager_pid" 2>/dev/null || true
}
trap 'stop_all; exit 143' TERM INT

# Returns as soon as one child exits.
set +e
wait -n "$backend_pid" "$manager_pid"
code=$?
set -e
echo "[tool_scene_entrypoint] a process exited (code $code); stopping the other" >&2
stop_all
[ "$code" -eq 0 ] && code=1
exit "$code"
