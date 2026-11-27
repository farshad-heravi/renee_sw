#!/bin/bash
# Host network setup for the real robots with the rover linked directly over Wi-Fi.
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
#   Internet ── TP-Link 192.168.10.1 ─┬─ this PC  (ethernet: default route, internet)
#                                     └─ UR arm   192.168.10.10
#   this PC (wifi) ── rover PC hotspot (e.g. SHRP0-250211AB_5G) ── rover PC 192.168.0.200 (Zenoh :7447)
#                                                                    └─ Jetson/ZED 192.168.1.60 (ssh jump/tunnel)
#
# Alternative to setup_router_network.sh (rover behind the Teltonika): do NOT run both.
# The Wi-Fi link only carries the rover (192.168.0.0/24); it never takes the default
# route, and any Teltonika route left on the ethernet is removed, so the UR path
# (192.168.10.0/24) and the internet stay on the cable.
#
# .env is updated: UR_REVERSE_IP = ethernet IP (External Control URCap host IP),
# HOST_WIFI_IP = Wi-Fi IP (ROS 1 bridge ROS_IP), VOGUI_UPLINK_IFACE = Wi-Fi interface
# (zenoh-router caps /tf egress on it). Routes are runtime only (nmcli device modify).
# Join the hotspot first (saved NetworkManager profile). No sudo needed.
#
# Usage: ./setup_rover_wifi_network.sh [--no-env] [--no-check]
set -euo pipefail

UR_NET=192.168.10      # TP-Link LAN /24 prefix (ethernet, UR arm)
ROVER_NET=192.168.0    # rover hotspot /24 prefix (Wi-Fi)
ENV_FILE="$(cd "$(dirname "$0")" && pwd)/../.env"

update_env=1; run_check=1
for a in "$@"; do
  case "$a" in
    --no-env) update_env=0 ;;
    --no-check) run_check=0 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

# IPv4 of device $1 inside prefix $2 (e.g. 192.168.10), else empty.
ip_in() {
  ip -4 -o addr show dev "$1" 2>/dev/null \
    | awk '{split($4,a,"/"); print a[1]}' | grep -m1 "^${2//./\\.}\." || true
}

eth_dev=""; eth_ip=""; wifi_dev=""; wifi_ip=""
while IFS=: read -r dev type state; do
  [[ "$state" == connected* ]] || continue
  case "$type" in
    ethernet)
      [[ -z "$eth_dev" ]] || continue
      eth_ip=$(ip_in "$dev" "$UR_NET"); [[ -n "$eth_ip" ]] && eth_dev=$dev ;;
    wifi)
      [[ -z "$wifi_dev" ]] || continue
      wifi_ip=$(ip_in "$dev" "$ROVER_NET"); [[ -n "$wifi_ip" ]] && wifi_dev=$dev ;;
  esac
done < <(nmcli -t -f DEVICE,TYPE,STATE device)

[[ -n "$eth_dev" ]] || { echo "Ethernet is not on ${UR_NET}.0/24 (TP-Link). Plug the cable in." >&2; exit 1; }
[[ -n "$wifi_dev" ]] || { echo "Wi-Fi is not on ${ROVER_NET}.0/24 (rover hotspot). Join it first." >&2; exit 1; }

# Wi-Fi: rover only, never the default route. Ethernet: drop any Teltonika rover route.
nmcli device modify "$wifi_dev" ipv4.never-default yes >/dev/null
nmcli device modify "$eth_dev" ipv4.routes "" >/dev/null

# nmcli returns before the reapplied routes reach the kernel
for _ in 1 2 3 4 5 6 7 8 9 10; do
  ! ip route show "${ROVER_NET}.0/24" dev "$eth_dev" | grep -q . && break
  sleep 0.5
done

echo "Ethernet: $eth_dev $eth_ip (UR arm, internet)"
echo "Wi-Fi:    $wifi_dev $wifi_ip (rover hotspot)"
echo "Default route: $(ip route show default | head -1)"
echo "Rover route:   $(ip route show "${ROVER_NET}.0/24" | head -1)"
if ip route show default | grep -q "dev $wifi_dev"; then
  echo "  warning: a default route is on $wifi_dev; internet/UR may misbehave." >&2
fi

# Set KEY=VALUE in .env (replace an active or commented line, else append).
set_env() {  # key value
  if grep -qE "^#? ?$1=" "$ENV_FILE"; then
    sed -i -E "s|^#? ?($1=).*|\1$2|" "$ENV_FILE"
  else
    echo "$1=$2" >> "$ENV_FILE"
  fi
}

if (( update_env )); then
  if [[ -f "$ENV_FILE" ]]; then
    set_env UR_REVERSE_IP "$eth_ip"
    set_env HOST_WIFI_IP "$wifi_ip"
    set_env VOGUI_UPLINK_IFACE "$wifi_dev"
    echo ".env: UR_REVERSE_IP=$eth_ip HOST_WIFI_IP=$wifi_ip VOGUI_UPLINK_IFACE=$wifi_dev"
  else
    echo ".env not found at $ENV_FILE, skipped"
  fi
fi

(( run_check )) || exit 0

env_get() { grep -m1 "^$1=" "$ENV_FILE" 2>/dev/null | cut -d= -f2 | awk '{print $1}'; }
ur_ip=$(env_get UR_ROBOT_IP); ur_ip=${ur_ip:-192.168.10.10}
rover_ip=$(env_get VOGUI_IP); rover_ip=${rover_ip:-192.168.0.200}
jetson_ip=$(env_get JETSON_HOST); jetson_ip=${jetson_ip:-192.168.1.60}

ok=1
check_ping() {  # name ip [dev]
  if ping -c2 -W2 -q ${3:+-I "$3"} "$2" >/dev/null 2>&1; then
    printf '  %-10s %-15s ok\n' "$1" "$2"
  else
    printf '  %-10s %-15s UNREACHABLE\n' "$1" "$2"; ok=0
  fi
}
check_tcp() {  # name ip port
  if timeout 4 bash -c "</dev/tcp/$2/$3" 2>/dev/null; then
    printf '  %-10s %-15s tcp/%s open\n' "$1" "$2" "$3"
  else
    printf '  %-10s %-15s tcp/%s closed\n' "$1" "$2" "$3"; ok=0
  fi
}

echo "Reachability:"
check_ping tp-link  192.168.10.1 "$eth_dev"
check_ping rover    "$rover_ip"  "$wifi_dev"
check_tcp  rover    "$rover_ip" 7447    # Zenoh router of the ROS 2 rover
check_ping ur       "$ur_ip"     "$eth_dev"
check_tcp  ur       "$ur_ip" 29999
check_ping internet 8.8.8.8
# Jetson sits behind the rover PC: reached with an ssh jump (needs the key from jetson-ssh-setup)
if timeout 8 ssh -o BatchMode=yes -o ConnectTimeout=5 -J "robot@${rover_ip}" "jetson@${jetson_ip}" true 2>/dev/null; then
  printf '  %-10s %-15s ssh via rover ok\n' jetson "$jetson_ip"
else
  printf '  %-10s %-15s ssh via rover FAILED (check user/key)\n' jetson "$jetson_ip"; ok=0
fi

(( ok )) && echo "All good." || { echo "Some checks failed (see above)."; exit 1; }
