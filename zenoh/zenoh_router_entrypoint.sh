#!/bin/bash
# Local Zenoh router for the ROS 2 RB-Vogui (`zenoh-router` service), with
# a self-heal watchdog.
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# Why: when the wifi link to the rover router drops (rover reboot, a short
# outage), rmw_zenohd can stay in a zombie state: the transport to the rover is
# closed but the router keeps failing with "Unable to push non droppable network
# message ... Closing transport!", never reconnects, and even refuses local
# clients. Nothing then reaches Nav2/RViz until the router is restarted.
# So this runs rmw_zenohd and probes, every ZENOH_WATCHDOG_PERIOD seconds, that
# rover odom is visible through it (a client session, like the healthcheck).
# After ZENOH_WATCHDOG_FAILURES consecutive failures it stops the router and
# exits non-zero; the service's `restart: unless-stopped` starts a fresh one,
# and the local nodes (Zenoh clients of this router) reconnect by themselves.
#
# Env: ZENOH_CONFIG_OVERRIDE (router config, set in docker-compose.yaml),
# ZENOH_SESSION_OVERRIDE (client config used by the probe),
# ZENOH_WATCHDOG_PERIOD (s, default 10), ZENOH_WATCHDOG_FAILURES (default 6),
# ZENOH_WATCHDOG_GRACE (s before the first probe, default 30),
# ZENOH_WATCHDOG_PROBE_TIMEOUT (s per probe, default 10),
# ZENOH_WATCHDOG=false disables the watchdog.
# setup.bash reads unset variables, so source it before enabling set -u.
source /opt/ros/jazzy/setup.bash
set -u

PERIOD="${ZENOH_WATCHDOG_PERIOD:-10}"
MAX_FAILURES="${ZENOH_WATCHDOG_FAILURES:-6}"
GRACE="${ZENOH_WATCHDOG_GRACE:-30}"
PROBE_TIMEOUT="${ZENOH_WATCHDOG_PROBE_TIMEOUT:-10}"
PROBE=(/renee/install/renee_bringup_utils/lib/renee_bringup_utils/healthcheck.sh
       topic /robot/robotnik_base_control/odom --msg)

log() { echo "[zenoh-router] $(date -u +%FT%TZ) $*"; }

ros2 run rmw_zenoh_cpp rmw_zenohd &
ROUTER_PID=$!
trap 'kill "$ROUTER_PID" 2>/dev/null; wait "$ROUTER_PID" 2>/dev/null; exit 0' TERM INT

if [ "${ZENOH_WATCHDOG:-true}" != true ]; then
    log "watchdog disabled (ZENOH_WATCHDOG=${ZENOH_WATCHDOG})"
    wait "$ROUTER_PID"
    exit $?
fi

log "watchdog: probe rover odom every ${PERIOD}s, restart after ${MAX_FAILURES} failures (grace ${GRACE}s)"
sleep "$GRACE" & wait $!
failures=0
while kill -0 "$ROUTER_PID" 2>/dev/null; do
    # Hard limit: against a stuck router the probe itself can hang for a minute.
    if ZENOH_CONFIG_OVERRIDE="$ZENOH_SESSION_OVERRIDE" RUST_LOG=off \
            timeout -k 2 "$PROBE_TIMEOUT" "${PROBE[@]}" >/dev/null 2>&1; then
        [ "$failures" -gt 0 ] && log "rover odom visible again after ${failures} failed probe(s)"
        failures=0
    else
        failures=$((failures + 1))
        log "WARNING: rover odom not visible through the router (${failures}/${MAX_FAILURES})"
        if [ "$failures" -ge "$MAX_FAILURES" ]; then
            log "ERROR: router link to the rover looks dead; stopping rmw_zenohd so the service restarts"
            kill "$ROUTER_PID" 2>/dev/null
            wait "$ROUTER_PID" 2>/dev/null
            exit 1
        fi
    fi
    sleep "$PERIOD" & wait $!
done
wait "$ROUTER_PID"
rc=$?
log "ERROR: rmw_zenohd exited (code $rc)"
exit "$rc"
