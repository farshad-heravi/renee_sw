#!/usr/bin/env bash
# Activate the UR scaled trajectory controller and make sure the External Control program is running
# on the robot (without it the controller is active but no motion executes). If it is not running,
# the program is resent through the UR driver.
# Uses the newest running ros_terminal container of this compose project; override with CONTAINER=<name>.
SERVICE=${SERVICE:-ros_terminal}
if [ -z "$CONTAINER" ]; then
    CONTAINER=$(docker ps --format '{{.Names}}' \
        --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-renee_sw}" \
        --filter "label=com.docker.compose.service=$SERVICE" | head -1)
    if [ -z "$CONTAINER" ]; then
        echo "no running '$SERVICE' container found (start one with: docker compose run --rm $SERVICE)" >&2
        exit 1
    fi
fi
echo "using container: $CONTAINER"

ros() { docker exec "$CONTAINER" bash -c "source /renee/install/setup.bash; $1"; }

# ros2 topic echo --field prints Python bools (True/False); empty = no message
program_running() {
    local v
    v=$(ros 'timeout 5 ros2 topic echo --once --field data /io_and_status_controller/robot_program_running 2>/dev/null' | head -1)
    echo "${v,,}"
}

ros 'ros2 control switch_controllers --activate scaled_joint_trajectory_controller'

running=$(program_running)
if [ -z "$running" ]; then
    echo "robot_program_running: no message received (is the UR driver up?)" >&2
    exit 1
fi
if [ "$running" = "true" ]; then
    echo "robot_program_running: true"
    exit 0
fi

echo "robot_program_running: $running -> resending the robot program"
ros 'ros2 service call /io_and_status_controller/resend_robot_program std_srvs/srv/Trigger'
for _ in 1 2 3 4 5; do
    sleep 1
    if [ "$(program_running)" = "true" ]; then
        echo "robot_program_running: true"
        exit 0
    fi
done
echo "robot_program_running: still not running after the resend; check the pendant (remote mode, popups, protective stop)" >&2
exit 1
