#!/bin/bash
# Host network setup for the real robots behind the TP-Link router.
#
#   Internet ── TP-Link 192.168.10.1 ─┬─ this PC   (LAN cable and/or wifi "RENEE_5G")
#                                     ├─ UR arm    192.168.10.10 (LAN)
#                                     └─ wifi ── Teltonika RUTX50 192.168.10.2 (rover's router)
#                                                  └─ rover LAN 192.168.0.0/24 (rover PC .200, lidars ...)
#
# The rover LAN sits behind the Teltonika, so this PC needs a route
# 192.168.0.0/24 via 192.168.10.2 on whichever interface reaches the TP-Link.
# The PC's own IP also changes with the link (cable and wifi get different
# DHCP leases), and the bridge (ROS_IP) and the UR's External Control
# (reverse IP) need it, so .env is updated to match.
#
# Run after connecting to the router (cable or wifi), before `docker compose up`.
# Wired is preferred when both are up: the UR driver's 500 Hz loop needs it.
# Routes are set at runtime only (nmcli device modify), so they don't follow
# the generic wired profile onto other networks; re-run after reconnecting.
# No sudo needed (NetworkManager via polkit).
#
# Usage: ./setup_router_network.sh [--no-env] [--no-check]
set -euo pipefail

ROUTER_NET=192.168.10        # TP-Link LAN /24 prefix
ROUTER_GW=192.168.10.1
TELTONIKA_IP=192.168.10.2    # Teltonika wifi-client address on RENEE_5G: static on the Teltonika (interface ifWan1),
                             # not DHCP (a DHCP lease, e.g. .105, breaks this route; set 2026-11-18)
ROVER_NET=192.168.0.0/24
ENV_FILE="$(cd "$(dirname "$0")" && pwd)/../.env"

update_env=1; run_check=1
for a in "$@"; do
  case "$a" in
    --no-env) update_env=0 ;;
    --no-check) run_check=0 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

# IPv4 of $1 if it is on the TP-Link subnet, else empty.
router_ip() {
  ip -4 -o addr show dev "$1" 2>/dev/null \
    | awk '{split($4,a,"/"); print a[1]}' | grep -m1 "^${ROUTER_NET//./\\.}\." || true
}

eth_dev=""; wifi_dev=""; eth_ip=""; wifi_ip=""
while IFS=: read -r dev type state; do
  [[ "$state" == connected* ]] || continue
  ipaddr=$(router_ip "$dev")
  [[ -n "$ipaddr" ]] || continue
  case "$type" in
    ethernet) [[ -z "$eth_dev" ]] && { eth_dev=$dev; eth_ip=$ipaddr; } ;;
    wifi)     [[ -z "$wifi_dev" ]] && { wifi_dev=$dev; wifi_ip=$ipaddr; } ;;
  esac
done < <(nmcli -t -f DEVICE,TYPE,STATE device)

if [[ -z "$eth_dev" && -z "$wifi_dev" ]]; then
  echo "Not connected to the TP-Link (no interface on ${ROUTER_NET}.0/24)." >&2
  echo "Plug in the cable or join RENEE_5G, then re-run." >&2
  exit 1
fi

# Rover route on each link to the router; the primary gets the lower metric
# so rover traffic and its replies use one path (same-subnet dual-NIC
# otherwise leaves the source/return interface ambiguous).
set_rover_route() {  # dev metric
  nmcli device modify "$1" ipv4.routes "$ROVER_NET $TELTONIKA_IP $2" >/dev/null
}

if [[ -n "$eth_dev" ]]; then
  mode=lan; dev=$eth_dev; host_ip=$eth_ip
  set_rover_route "$eth_dev" 50
  [[ -n "$wifi_dev" ]] && set_rover_route "$wifi_dev" 650
else
  mode=wifi; dev=$wifi_dev; host_ip=$wifi_ip
  set_rover_route "$wifi_dev" 50
fi

# nmcli returns before the reapplied routes reach the kernel
for _ in 1 2 3 4 5 6 7 8 9 10; do
  ip route show "$ROVER_NET" dev "$dev" | grep -q . && break
  sleep 0.5
done

echo "Connected via: $mode ($dev, $host_ip)"
if [[ -n "$eth_dev" && -n "$wifi_dev" ]]; then
  echo "  note: wifi ($wifi_dev, $wifi_ip) is also on the router; wired is preferred."
  echo "        Disconnect wifi if anything misbehaves: nmcli device disconnect $wifi_dev"
fi
[[ "$mode" == wifi ]] && echo "  warning: on wifi. Fine for the rover, but use a cable to drive the UR arm."
echo "Rover route: $(ip route show "$ROVER_NET" | head -1)"

if (( update_env )); then
  if [[ -f "$ENV_FILE" ]]; then
    sed -i -E \
      -e "s/^(UR_REVERSE_IP=)[0-9.]+/\1$host_ip/" \
      -e "s/^(HOST_WIFI_IP=)[0-9.]+/\1$host_ip/" "$ENV_FILE"
    echo ".env: UR_REVERSE_IP and HOST_WIFI_IP = $host_ip"
  else
    echo ".env not found at $ENV_FILE, skipped"
  fi
fi

(( run_check )) || exit 0

env_get() { grep -m1 "^$1=" "$ENV_FILE" 2>/dev/null | cut -d= -f2 | awk '{print $1}'; }
ur_ip=$(env_get UR_ROBOT_IP); ur_ip=${ur_ip:-192.168.10.10}
rover_ip=$(env_get VOGUI_IP); rover_ip=${rover_ip:-192.168.0.200}

ok=1
check_ping() {  # name ip
  if ping -c2 -W2 -q "$2" >/dev/null 2>&1; then
    printf '  %-10s %-15s ok\n' "$1" "$2"
  else
    printf '  %-10s %-15s UNREACHABLE\n' "$1" "$2"; ok=0
  fi
}
# One TCP probe per host only: the Teltonika's wan port-scan protection
# temporarily blocks sources that probe many ports.
check_tcp() {  # name ip port
  if timeout 4 bash -c "</dev/tcp/$2/$3" 2>/dev/null; then
    printf '  %-10s %-15s tcp/%s open\n' "$1" "$2" "$3"
  else
    printf '  %-10s %-15s tcp/%s closed\n' "$1" "$2" "$3"; ok=0
  fi
}

echo "Reachability:"
check_ping tp-link   "$ROUTER_GW"
check_ping teltonika "$TELTONIKA_IP"
check_ping rover     "$rover_ip"
check_tcp  rover     "$rover_ip" 7447    # Zenoh router of the ROS 2 rover (zenoh-router links to it)
check_ping ur        "$ur_ip"
check_tcp  ur        "$ur_ip" 29999
check_ping internet  8.8.8.8

(( ok )) && echo "All good." || { echo "Some checks failed (see above)."; exit 1; }
