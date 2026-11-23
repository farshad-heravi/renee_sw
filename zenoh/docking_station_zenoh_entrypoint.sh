#!/bin/bash
# Docking station as a reference on the real robot (`docking-station-zenoh` service), no Gazebo.
# Provides /docking_station_robot_description and TF robot_map -> docking_station_link for RViz and
# the scan viewer. Pose in robot_map (m, rad): DOCK_X/Y/YAW (required), DOCK_Z (default 0, floor).
# DOCK_YAW: direction the station's reflector face looks at (towards the docking robot).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

for name in DOCK_X DOCK_Y DOCK_YAW; do
  if [ -z "${!name:-}" ]; then
    echo "[docking-station] ${name} is not set: give the station pose in robot_map (.env or environment)" >&2
    exit 1
  fi
done

share=$(ros2 pkg prefix campetella_sim)/share/campetella_sim
if [ -f "$share/launch/spawn_docking_station.launch.py" ]; then
  exec ros2 launch campetella_sim spawn_docking_station.launch.py parent_frame:=robot_map \
      use_sim_time:=false x:=${DOCK_X} y:=${DOCK_Y} z:=${DOCK_Z:-0.0} yaw:=${DOCK_YAW}
fi

# shortcut: spawn_docking_station.launch.py and the station model are not pushed to campetella_sim yet
# (2026-11-22); stand-in with Robotnik's Summit charging station mesh, not our station's shape. Drop this
# branch once campetella_sim has them.
echo "[docking-station] campetella_sim has no spawn_docking_station.launch.py: stand-in with the Robotnik mesh"
mesh=$RENEE_SRC_PATH/robotnik_packages/robotnik_simulation/robotnik_gazebo_ignition/models/robotnik_charging_station/meshes/summit_docking_station.stl
# Mesh: body x 0..0.359 m, contact face at x = 0.359 looking along +x (checked in RViz 2026-11-22); shifted
# by -0.359 so the face is on docking_station_link (+x = reflector direction, DOCK_YAW convention); z from model.sdf.
urdf="<robot name='docking_station'><link name='docking_station_link'><visual>
<origin xyz='-0.359 0 0.135' rpy='0 0 0'/>
<geometry><mesh filename='file://${mesh}'/></geometry>
<material name='dock_grey'><color rgba='0.6 0.6 0.6 1'/></material></visual></link></robot>"
ros2 run tf2_ros static_transform_publisher --x "${DOCK_X}" --y "${DOCK_Y}" --z "${DOCK_Z:-0.0}" \
    --yaw "${DOCK_YAW}" --frame-id robot_map --child-frame-id docking_station_link &
exec ros2 run robot_state_publisher robot_state_publisher --ros-args \
    -r __node:=docking_station_state_publisher -r robot_description:=/docking_station_robot_description \
    -p robot_description:="$urdf"
