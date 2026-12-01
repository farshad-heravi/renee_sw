#!/bin/bash
# Purpose: run one tool exchange operation (pick/place/check) on the real robot
#          through the tool_exchange.xml Behavior Tree (bt-zenoh service).
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# Usage: ./tool_exchange.sh <pick|place|check_pick|check_place|check> <1-4>
#        ./tool_exchange.sh set <tool|1-4|none>   declare the tool physically on the arm (no motion)
#        ./tool_exchange.sh state                 print /robot/tools/state once
# set/state run inside the running tool-scene-zenoh container (/robot/tool_scene/set_state,
# renee_action_servers/srv/SetToolArm); they only change the planning scene, TFs and tool state.
# Clamp -> tool: 1 pointer_tester, 2 suction_cup, 3 rg6_tool, 4 hoto_screwdriver (2 and 4 swapped 2026-11-28).
# Motions still need approval on /arm_motion_confirm when ARM_REQUIRE_CONFIRMATION=true:
#   ros2 topic pub -1 /arm_motion_confirm std_msgs/msg/Bool "{data: true}"
# Exit code: 0 on SUCCESS, 1 on FAILURE, 2 on bad arguments.
set -o pipefail

usage() {
  echo "Usage: $0 <pick|place|check_pick|check_place|check> <1-4>" >&2
  echo "       $0 set <pointer_tester|hoto_screwdriver|rg6_tool|suction_cup|1-4|none>" >&2
  echo "       $0 state" >&2
  exit 2
}

cd "$(dirname "$(readlink -f "$0")")" || exit 1

# Run a ROS 2 command inside the running tool-scene-zenoh container (Zenoh graph, domain 38).
ros_in_tool_scene() {
  docker compose exec -T tool-scene-zenoh bash -c \
    "source /opt/ros/jazzy/setup.bash && source /renee/install/setup.bash && $1"
}

if [ "${1:-}" = "state" ]; then
  [ $# -eq 1 ] || usage
  ros_in_tool_scene "timeout 15 ros2 topic echo --once /robot/tools/state"
  exit $?
fi

if [ "${1:-}" = "set" ]; then
  [ $# -eq 2 ] || usage
  case "$2" in
    1) TOOL=pointer_tester ;;
    2) TOOL=suction_cup ;;
    3) TOOL=rg6_tool ;;
    4) TOOL=hoto_screwdriver ;;
    none|empty) TOOL="" ;;
    pointer_tester|hoto_screwdriver|rg6_tool|suction_cup) TOOL="$2" ;;
    *) usage ;;
  esac
  OUT=$(ros_in_tool_scene "timeout 20 ros2 service call /robot/tool_scene/set_state \
    renee_action_servers/srv/SetToolArm \"{tool: '$TOOL'}\"" 2>&1)
  RC=$?
  echo "$OUT"
  if [ "$RC" -eq 0 ] && grep -q "success=True" <<<"$OUT"; then
    echo "RESULT: SUCCESS (arm tool = ${TOOL:-none})"
    exit 0
  fi
  echo "RESULT: FAILURE (set ${TOOL:-none}; exit code=$RC; is tool-scene-zenoh running?)"
  exit 1
fi

[ $# -eq 2 ] || usage
case "$1" in
  pick|place|check_pick|check_place|check) ;;
  *) usage ;;
esac
case "$2" in
  1|2|3|4) ;;
  *) usage ;;
esac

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
