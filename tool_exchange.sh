#!/bin/bash
# Purpose: run one tool exchange operation (pick/place/check) on the real robot
#          through the tool_exchange.xml Behavior Tree (bt-zenoh service).
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# Usage: ./tool_exchange.sh <pick|place|check_pick|check_place|check> <1-4>
# Motions still need approval on /arm_motion_confirm when ARM_REQUIRE_CONFIRMATION=true:
#   ros2 topic pub -1 /arm_motion_confirm std_msgs/msg/Bool "{data: true}"
# Exit code: 0 on SUCCESS, 1 on FAILURE, 2 on bad arguments.
set -o pipefail

usage() {
  echo "Usage: $0 <pick|place|check_pick|check_place|check> <1-4>" >&2
  exit 2
}

[ $# -eq 2 ] || usage
case "$1" in
  pick|place|check_pick|check_place|check) ;;
  *) usage ;;
esac
case "$2" in
  1|2|3|4) ;;
  *) usage ;;
esac

cd "$(dirname "$(readlink -f "$0")")" || exit 1

LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT

docker compose run --rm --no-deps \
  -e BT_FILE=tool_exchange.xml \
  -e BT_BLACKBOARD="operation=$1;clamp=$2" \
  bt-zenoh 2>&1 | tee "$LOG"
RC=${PIPESTATUS[0]}

# BehaviorTree.CPP v3 NodeStatus: SUCCESS=2, FAILURE=3 (runner logs "BT finished with status: N")
STATUS=$(grep -o 'BT finished with status: [0-9]*' "$LOG" | tail -n1 | grep -o '[0-9]*$')
if [ "$RC" -eq 0 ] && [ "$STATUS" = "2" ]; then
  echo "RESULT: SUCCESS ($1 clamp $2)"
  exit 0
fi
echo "RESULT: FAILURE ($1 clamp $2; runner status=${STATUS:-none}, exit code=$RC)"
exit 1
