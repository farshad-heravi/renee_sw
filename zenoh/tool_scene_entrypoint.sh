#!/bin/bash
# Real-robot tool handler (`tool-scene-zenoh` service): renee_action_servers tool_scene.launch.py
# starts the handler (config/tool_scene_real.yaml: services /robot/{attach,detach,can_attach,
# can_detach}_tool/<tool>, /robot/tools/state, planning scene, tool TFs) and the RViz models of
# TOOL_SCENE_MODELS (default "rg6_tool suction_cup"; space separated, empty = none). It must list
# every tool with use_model: true in tool_scene_real.yaml. rg6_tool's fingers follow
# GRIPPER_JOINT_STATES (default /rg6/joint_states, gripper-zenoh). campetella_sim's tool_manager is
# not used on the real robot. A script, not a `bash -c` compose command: the image's
# ros_entrypoint.sh eval's the command.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash
# Started together with ur-zenoh (it depends on this service): wait for move_group first,
# the handler needs its planning scene services.
wait_for_ros --timeout 300 action /robot/move_action

exec ros2 launch renee_action_servers tool_scene.launch.py \
    tool_models:="${TOOL_SCENE_MODELS-rg6_tool suction_cup}" \
    gripper_joint_states:="${GRIPPER_JOINT_STATES:-/rg6/joint_states}"
