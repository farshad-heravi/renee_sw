#!/bin/bash
# Real-robot 2D mapping for the ROS 2 RB-Vogui over rmw_zenoh (`slam-zenoh` service). Zenoh variant
# of slam_real_entrypoint.sh (`slam-real`, legacy ROS 1 rover via the bridge): same slam_toolbox
# mapping params, but it first stops the rover's own localization, like localize_zenoh_entrypoint.sh.
# Never run it together with localize-zenoh / navigate-zenoh: both publish robot_map -> robot_odom.
# The map origin is where the rover stands when this starts (put it on the docking station).
# Save from any container on the Zenoh graph (NAME = new REAL_MAP; both calls are needed, localize-zenoh
# loads the .yaml/.pgm for map_server and the .posegraph/.data for slam_toolbox):
#   ros2 service call /slam_toolbox/save_map slam_toolbox/srv/SaveMap "{name: {data: /renee/src/renee_sw/maps/NAME}}"
#   ros2 service call /slam_toolbox/serialize_map slam_toolbox/srv/SerializePoseGraph "{filename: /renee/src/renee_sw/maps/NAME}"
set -e
cd /renee
source install/setup.bash
source /rover_screen_stop.sh
rover_stop_screen_or_exit localization localization_complete.launch.py slam_zenoh ROVER_STOP_LOCALIZATION
# Chassis returns of the front laser would be mapped as specks along the path (see slam_real_entrypoint.sh).
scan_footprint_filter --ros-args -r __node:=front_scan_footprint_filter \
    -r scan_in:=/robot/front_laser/scan -r scan_out:=/robot/front_laser/scan_filtered &
ros2 run rviz2 rviz2 -d $RENEE_SRC_PATH/configs/slam_zenoh.rviz &
exec ros2 launch slam_toolbox online_async_launch.py use_sim_time:=false \
    slam_params_file:=$RENEE_SRC_PATH/configs/mapper_params_online_async_real.yaml
