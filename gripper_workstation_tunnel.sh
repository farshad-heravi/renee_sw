#!/bin/bash
# Host-side SSH tunnel to the OnRobot RG6 Compute Box through the workstation-renee PC.
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# The Compute Box (static 192.168.1.103/24, Modbus TCP :502) is cabled to a USB Ethernet adapter
# of the workstation (ssh alias `workstation-renee`, 192.168.10.103), which has an address on
# 192.168.1.0/24 on that adapter. This PC reaches the box only through the workstation:
#
#     127.0.0.1:$GRIPPER_TUNNEL_PORT  ->  workstation-renee  ->  $GRIPPER_BOX_IP:$GRIPPER_BOX_PORT
#
# The `gripper-zenoh` service runs with host networking, so it uses the tunnel with
#     GRIPPER_TUNNEL=false  GRIPPER_IP=127.0.0.1  GRIPPER_PORT=1502   (in .env)
# Run this script (foreground, Ctrl+C to stop) before starting `gripper-zenoh`.
#
# Environment (all optional):
#   GRIPPER_WS_HOST      ssh host/alias of the workstation (default workstation-renee; the compose
#                        service uses smb@192.168.10.103)
#   GRIPPER_WS_KEY       private key file to use (compose service: dedicated key, IdentitiesOnly);
#                        unset = your normal ssh config/keys (manual run)
#   GRIPPER_TUNNEL_SOFT  1: exit 0 instead of 1 when the box/workstation is unreachable at start, so
#                        the compose service stays stopped without a restart loop (default 0)
#   GRIPPER_BOX_IP       Compute Box IP on the workstation adapter (default 192.168.1.103)
#   GRIPPER_BOX_PORT     Compute Box Modbus TCP port (default 502)
#   GRIPPER_TUNNEL_PORT  local loopback port (default 1502)
#
# Exit codes: 0 stopped by the user (or unreachable with GRIPPER_TUNNEL_SOFT=1); 1 setup problem
# (port busy, workstation or box unreachable); otherwise the ssh exit code (tunnel dropped).
set -u

WS_HOST="${GRIPPER_WS_HOST:-workstation-renee}"
BOX_IP="${GRIPPER_BOX_IP:-192.168.1.103}"
BOX_PORT="${GRIPPER_BOX_PORT:-502}"
LOCAL_PORT="${GRIPPER_TUNNEL_PORT:-1502}"
SOFT="${GRIPPER_TUNNEL_SOFT:-0}"

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8)
if [ -n "${GRIPPER_WS_KEY:-}" ]; then
    SSH_OPTS+=(-F /dev/null -i "$GRIPPER_WS_KEY" -o IdentitiesOnly=yes
               -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/tmp/gripper_known_hosts)
fi

log() { echo "[gripper-tunnel] $*"; }

# Local port must be free (a leftover ssh -L would silently keep the old route).
if (exec 3<>"/dev/tcp/127.0.0.1/${LOCAL_PORT}") 2>/dev/null; then
    log "ERROR: 127.0.0.1:${LOCAL_PORT} is already in use (another tunnel?). Close it or set GRIPPER_TUNNEL_PORT." >&2
    exit 1
fi

# The box must answer from the workstation side, otherwise the driver would only see resets.
# (A key restricted to port forwarding cannot run commands, so probe through a forward instead.)
probe_port=$((LOCAL_PORT + 1000))
ssh "${SSH_OPTS[@]}" -N -f -o ExitOnForwardFailure=yes -o ControlMaster=no \
    -L "127.0.0.1:${probe_port}:${BOX_IP}:${BOX_PORT}" "$WS_HOST" 2>/dev/null
probe_rc=$?
if [ "$probe_rc" -ne 0 ]; then
    log "ERROR: cannot open an ssh session to ${WS_HOST} (down, or key not authorised)." >&2
    [ "$SOFT" = 1 ] && exit 0 || exit 1
fi
reachable=0
timeout 4 bash -c "exec 3<>/dev/tcp/127.0.0.1/${probe_port}" 2>/dev/null && reachable=1
pkill -f "ssh .*127.0.0.1:${probe_port}:${BOX_IP}:${BOX_PORT}" 2>/dev/null
if [ "$reachable" -ne 1 ]; then
    log "ERROR: ${BOX_IP}:${BOX_PORT} is not reachable from ${WS_HOST}." >&2
    log "Check the USB adapter has an address on ${BOX_IP%.*}.0/24 and the box is powered." >&2
    [ "$SOFT" = 1 ] && exit 0 || exit 1
fi

log "tunnel 127.0.0.1:${LOCAL_PORT} -> ${WS_HOST} -> ${BOX_IP}:${BOX_PORT} (Ctrl+C to stop)"
exec ssh "${SSH_OPTS[@]}" -N -o ExitOnForwardFailure=yes \
    -o ServerAliveInterval=10 -o ServerAliveCountMax=3 \
    -L "127.0.0.1:${LOCAL_PORT}:${BOX_IP}:${BOX_PORT}" "$WS_HOST"
