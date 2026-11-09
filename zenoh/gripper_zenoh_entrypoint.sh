#!/bin/bash
# Real-robot OnRobot RG gripper driver (`gripper-zenoh` service): onrobot-ros2
# OnRobotRGControllerServer over Modbus TCP to the Compute Box. Exposes the
# GripperCommand action /rg6_controller (used by the BT Control2FGripper node) and the
# /onrobot/{sendCommand,pose,restartPower} services.
#
# Optional temporary tunnel (GRIPPER_TUNNEL=true): for a Compute Box on the Teltonika LAN with
# an IP outside 192.168.0.0/24 (e.g. its static 192.168.1.103), which only the rover PC can reach,
# and only through eno1 (it routes 192.168.1.0/24 to its internal enp1s0). One ssh session to the
# rover runs socat there (127.0.0.1:<GRIPPER_TUNNEL_PORT> -> box, bound to GRIPPER_ROVER_IFACE) and
# forwards the same local port here; the driver then talks to 127.0.0.1. The session uses a pty
# (-tt), so stopping this service hangs it up and the rover socat exits with it: nothing stays
# open on the rover, and nothing listens on its LAN (localhost only).
#
# Environment (see .env.example):
#   GRIPPER_IP           Compute Box IP (default 192.168.1.103)
#   GRIPPER_PORT         Compute Box Modbus TCP port (default 502)
#   GRIPPER_TYPE         rg2 | rg6 (default rg6)
#   GRIPPER_CHANGER_ADDR Modbus unit id of the gripper (default 65)
#   GRIPPER_JOINT_STATES Topic for the driver's finger joint state (default /rg6/joint_states;
#                        the driver publishes /joint_states, remapped so it does not mix with the arm's)
#   GRIPPER_TUNNEL       true: reach the box through the rover (default false: connect directly)
#   GRIPPER_TUNNEL_PORT  local and rover-side tunnel port (default 1502)
#   GRIPPER_ROVER_IFACE  rover interface on the Teltonika LAN (default eno1)
#   VOGUI_HOST, VOGUI_PASSWORD  rover ssh host and password (tunnel only)
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
set -e
cd /renee
source install/setup.bash

GRIPPER_IP="${GRIPPER_IP:-192.168.1.103}"
GRIPPER_PORT="${GRIPPER_PORT:-502}"
GRIPPER_TYPE="${GRIPPER_TYPE:-rg6}"
GRIPPER_CHANGER_ADDR="${GRIPPER_CHANGER_ADDR:-65}"
GRIPPER_JOINT_STATES="${GRIPPER_JOINT_STATES:-/rg6/joint_states}"
GRIPPER_TUNNEL="${GRIPPER_TUNNEL:-false}"
GRIPPER_TUNNEL_PORT="${GRIPPER_TUNNEL_PORT:-1502}"
GRIPPER_ROVER_IFACE="${GRIPPER_ROVER_IFACE:-eno1}"
prefix="[gripper_zenoh_entrypoint]"

# The driver needs pymodbus 3.9.x (it uses the `slave=` keyword, renamed in later releases).
# Baked into renee-zenoh:jazzy; installed here only if the image predates that.
if ! python3 -c "import pymodbus" 2>/dev/null; then
    echo "$prefix pymodbus missing, installing pymodbus==3.9.2" >&2
    pip install --user --break-system-packages --no-cache-dir "pymodbus==3.9.2"
fi

tunnel_pid=""
modbus_host="$GRIPPER_IP"
modbus_port="$GRIPPER_PORT"
if [ "$GRIPPER_TUNNEL" = "true" ]; then
    host="${VOGUI_HOST:-192.168.0.200}"
    export SSHPASS="${VOGUI_PASSWORD:-}"
    if [ -z "$SSHPASS" ]; then
        echo "$prefix ERROR: GRIPPER_TUNNEL=true needs VOGUI_PASSWORD (set it in .env)" >&2
        exit 1
    fi
    if (exec 3<>"/dev/tcp/127.0.0.1/${GRIPPER_TUNNEL_PORT}") 2>/dev/null; then
        echo "$prefix ERROR: local port ${GRIPPER_TUNNEL_PORT} already in use (a manual ssh -L tunnel?);" \
             "close it or set GRIPPER_TUNNEL_PORT" >&2
        exit 1
    fi
    # Remote side: drop a stale forwarder from a previous run, then serve until the session ends.
    socat_cmd="socat TCP-LISTEN:${GRIPPER_TUNNEL_PORT},bind=127.0.0.1,fork,reuseaddr"
    socat_cmd+=" TCP:${GRIPPER_IP}:${GRIPPER_PORT},so-bindtodevice=${GRIPPER_ROVER_IFACE}"
    sshpass -e ssh -tt -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o ConnectTimeout=5 -o LogLevel=ERROR -o ExitOnForwardFailure=yes \
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3 \
        -L "127.0.0.1:${GRIPPER_TUNNEL_PORT}:127.0.0.1:${GRIPPER_TUNNEL_PORT}" "robot@${host}" \
        "pkill -f '^socat TCP-LISTEN:${GRIPPER_TUNNEL_PORT},bind=127.0.0.1'; exec ${socat_cmd}" </dev/null &
    tunnel_pid=$!
    # Ready once ssh listens on the local forward (a dead box shows up later as a driver
    # connection error).
    for _ in $(seq 1 20); do
        kill -0 "$tunnel_pid" 2>/dev/null || { echo "$prefix ERROR: ssh tunnel to ${host} exited" >&2; exit 1; }
        if timeout 2 bash -c "exec 3<>/dev/tcp/127.0.0.1/${GRIPPER_TUNNEL_PORT}" 2>/dev/null; then
            break
        fi
        sleep 1
    done
    modbus_host=127.0.0.1
    modbus_port="$GRIPPER_TUNNEL_PORT"
    echo "$prefix tunnel 127.0.0.1:${GRIPPER_TUNNEL_PORT} -> ${host} (${GRIPPER_ROVER_IFACE}) -> ${GRIPPER_IP}:${GRIPPER_PORT}" >&2
fi

# Parameter names start with '/', so pass them through a params file (as bringup.launch.py does).
params_file="$(mktemp /tmp/gripper_params.XXXXXX.yaml)"
cat > "$params_file" <<EOF
/**:
  ros__parameters:
    /onrobot/control: modbus
    /onrobot/ip: "${modbus_host}"
    /onrobot/port: ${modbus_port}
    /onrobot/gripper: ${GRIPPER_TYPE}
    /onrobot/changer_addr: ${GRIPPER_CHANGER_ADDR}
EOF

echo "$prefix ${GRIPPER_TYPE} at ${modbus_host}:${modbus_port} (unit ${GRIPPER_CHANGER_ADDR}), joint states on ${GRIPPER_JOINT_STATES}" >&2
ros2 run onrobot_rg_control OnRobotRGControllerServer --ros-args \
    -r __node:=OnRobotRGControllerServer \
    --params-file "$params_file" \
    -r /joint_states:="${GRIPPER_JOINT_STATES}" &
driver_pid=$!

stop_all() {
    # TERM, not INT: background jobs of a non-interactive shell ignore SIGINT.
    kill -TERM "$driver_pid" $tunnel_pid 2>/dev/null || true
    wait "$driver_pid" $tunnel_pid 2>/dev/null || true
}
trap 'stop_all; exit 143' TERM INT

# Returns as soon as the driver or the tunnel exits; the other is then stopped.
set +e
wait -n "$driver_pid" $tunnel_pid
code=$?
set -e
echo "$prefix driver or tunnel exited (code $code); stopping" >&2
stop_all
[ "$code" -eq 0 ] && code=1
exit "$code"
