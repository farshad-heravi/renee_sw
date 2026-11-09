#!/bin/bash
# Long-running clock sync of the RB-Vogui PC to this host (`rover-clock-sync`
# service).
#
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# Why: the rover clock was measured 100-730 ms off this host (2026-10-16) even
# though it reports "System clock synchronized: yes", so whatever source it
# syncs to is not this host's. If that service keeps running it may step the
# clock back between our syncs; the logged offset shows it. Zenoh rejects messages whose timestamps differ from the
# local clock by more than 500 ms, tf2 reports "extrapolation into the future"
# for stamps ahead of this host, and a backward step of the rover clock makes
# robotnik_base_control stop publishing odom (and odom->base_footprint TF)
# until the clock catches up to its last publish stamp.
# So every VOGUI_CLOCK_SYNC_PERIOD seconds (default 300 s, ~20 ms of drift) the
# rover clock is stepped to ours over SSH. Each sync also writes the rover RTC:
# chrony's rtcsync never does (it never counts as synchronised without a
# source), so the RTC drifted minutes off and every boot started that far off;
# the first sync then stepped the clock back by the whole offset.
# This service exists only for the sync, so a missing VOGUI_PASSWORD is fatal;
# a single failed sync (rover unreachable) only warns and is retried.
#
# Env: VOGUI_PASSWORD (ssh + sudo password), VOGUI_SSH (default
# robot@$VOGUI_HOST), VOGUI_HOST (default 192.168.0.200),
# VOGUI_CLOCK_SYNC_PERIOD (seconds, default 300).
set -u

VOGUI_SSH="${VOGUI_SSH:-robot@${VOGUI_HOST:-192.168.0.200}}"
VOGUI_CLOCK_SYNC_PERIOD="${VOGUI_CLOCK_SYNC_PERIOD:-300}"
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
          -o ConnectTimeout=5 -o LogLevel=ERROR)

log()  { echo "[clock-sync] $(date -u +%FT%TZ) $*"; }
warn() { echo "[clock-sync] $(date -u +%FT%TZ) WARNING: $*" >&2; }

if [ -z "${VOGUI_PASSWORD:-}" ]; then
    echo "[clock-sync] $(date -u +%FT%TZ) ERROR: VOGUI_PASSWORD is unset; cannot sync ${VOGUI_SSH} clock (set it in .env)" >&2
    exit 1
fi
export SSHPASS="$VOGUI_PASSWORD"

# SIGTERM/SIGINT: the loop sleeps in the background so the trap runs at once.
SLEEP_PID=
trap '[ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null; log "stopping"; exit 0' TERM INT

# Log the rover clock offset (robot - host, ms) before stepping it. Uses the
# midpoint of the host time around one ssh round trip, so the error is about
# half the round-trip time. Informational only.
log_offset() {
    local t0 tr t1
    t0=$(date -u +%s.%N)
    tr=$(timeout 10 sshpass -e ssh "${SSH_OPTS[@]}" "$VOGUI_SSH" 'date -u +%s.%N' 2>/dev/null) || tr=
    t1=$(date -u +%s.%N)
    if [[ "$tr" =~ ^[0-9]+\.[0-9]+$ ]]; then
        awk -v t0="$t0" -v t1="$t1" -v tr="$tr" \
            'BEGIN { printf "[clock-sync] offset before sync: %+.0f ms (robot - host, rtt %.0f ms)\n", (tr - (t0 + t1) / 2) * 1000, (t1 - t0) * 1000 }'
    else
        warn "could not read ${VOGUI_SSH} clock to measure the offset"
    fi
}

sync_robot_clock() {
    # Handshake so the timestamp is taken after the SSH session and sudo are
    # up: the robot prints "ready", we reply with our time, it sets it. The
    # residual error is then ~one-way latency of an open channel, not the
    # ~0.2s connect time. sudo -S consumes only the first stdin line.
    local ok=1 line= rtc=
    log_offset
    coproc CLK { timeout 20 \
        sshpass -e ssh "${SSH_OPTS[@]}" "$VOGUI_SSH" \
            "sudo -S -p '' bash -c 'echo ready; read -r T; date -u -s \"@\$T\" >/dev/null && echo done && { hwclock -w && echo rtc || echo nortc; }'" 2>&1; }
    printf '%s\n' "$VOGUI_PASSWORD" >&"${CLK[1]}"
    if read -r -t 15 line <&"${CLK[0]}" && [ "$line" = ready ]; then
        printf '%s\n' "$(date -u +%s.%N)" >&"${CLK[1]}"
        read -r -t 5 line <&"${CLK[0]}" && [ "$line" = done ] && ok=0
        [ "$ok" -eq 0 ] && read -r -t 5 rtc <&"${CLK[0]}" || true
    fi
    wait "$CLK_PID" 2>/dev/null || true
    if [ "$ok" -eq 0 ]; then
        log "synced ${VOGUI_SSH} clock to host"
        [ "$rtc" = rtc ] || warn "failed to write ${VOGUI_SSH} RTC (${rtc:-no reply})"
    else
        warn "failed to sync ${VOGUI_SSH} clock (${line:-no reply})"
    fi
}

log "syncing ${VOGUI_SSH} clock every ${VOGUI_CLOCK_SYNC_PERIOD}s"
while true; do
    sync_robot_clock
    sleep "$VOGUI_CLOCK_SYNC_PERIOD" &
    SLEEP_PID=$!
    wait "$SLEEP_PID" || true
    SLEEP_PID=
done
