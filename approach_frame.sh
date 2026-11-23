#!/bin/bash
# Purpose: bring the TCP of the tool on the UR arm to a TF frame (align, straight-line
#          approach, optional retreat) through approach_frame.xml (bt-zenoh service).
# Author: Alexis Fraudita (alexis.fraudita@iit.it)
#
# Usage: ./approach_frame.sh <tool> <target_frame> [standoff_m=0.02] [approach_m=0.10] [speed=0.05] [options]
#   tool: rg6_tool | suction_cup | pointer_tester | disc_2 | none (tool0)
#   Options: --retreat      LIN back to the pre-approach pose (default: stay at the final pose)
#            --elbow-down   allow elbow-down IK families
#            --roll <deg>   extra TCP roll about the target z axis (wrist 3 limits)
#            --no-tool-check  skip the /robot/tools/state check
#            -h|--help
# Target frame +z is the direction the TCP moves; the final pose stays `standoff` m before
# the target along -z. The target frame must exist in TF (e.g. export BT_STATIC_FRAMES_CONFIG).
# Motions need approval on /arm_motion_confirm when ARM_REQUIRE_CONFIRMATION=true:
#   ros2 topic pub --once /arm_motion_confirm std_msgs/msg/Bool "{data: true}"
# Exit code: 0 on SUCCESS, 1 on FAILURE, 2 on bad arguments.
set -o pipefail

usage() {
  sed -n '6,14p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

cd "$(dirname "$(readlink -f "$0")")" || exit 1

# Run a ROS 2 command inside the running tool-scene-zenoh container (Zenoh graph, domain 38).
ros_in_tool_scene() {
  docker compose exec -T tool-scene-zenoh bash -c \
    "source /opt/ros/jazzy/setup.bash && source /renee/install/setup.bash && $1"
}

RETREAT=false
ELBOW=false
ROLL_DEG=0
TOOL_CHECK=true
POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage ;;
    --retreat) RETREAT=true ;;
    --elbow-down) ELBOW=true ;;
    --no-tool-check) TOOL_CHECK=false ;;
    --roll)
      [ $# -ge 2 ] || usage
      ROLL_DEG="$2"; shift ;;
    -*) echo "Unknown option: $1" >&2; usage ;;
    *) POS+=("$1") ;;
  esac
  shift
done
[ ${#POS[@]} -ge 2 ] && [ ${#POS[@]} -le 5 ] || usage

TOOL="${POS[0]}"
TARGET="${POS[1]}"
STANDOFF="${POS[2]:-0.02}"
APPROACH="${POS[3]:-0.10}"
SPEED="${POS[4]:-0.05}"

case "$TOOL" in
  rg6_tool)       TOOL_FRAME=rg6_tcp;           TIP=rg6_tool/tcp ;;
  suction_cup)    TOOL_FRAME=suction_cup_tcp;   TIP=suction_cup/tcp ;;
  pointer_tester) TOOL_FRAME=pointer_tester_tcp; TIP=pointer_tester/tcp ;;
  disc_2)         TOOL_FRAME=disc_2_tcp;        TIP=disc_2/tcp ;;
  none|tool0)     TOOL=none; TOOL_FRAME=robot_arm_tool0; TIP="" ;;
  *) echo "Unknown tool: $TOOL" >&2; usage ;;
esac

is_num() { [[ "$1" =~ ^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)$ ]]; }
for v in "$STANDOFF" "$APPROACH" "$SPEED" "$ROLL_DEG"; do
  is_num "$v" || { echo "Not a number: $v" >&2; exit 2; }
done
awk -v s="$STANDOFF" -v a="$APPROACH" -v v="$SPEED" \
  'BEGIN { exit !(s >= 0 && a > 0 && v > 0 && v <= 0.3) }' || {
  echo "Invalid values: need standoff >= 0, approach > 0, 0 < speed <= 0.3" >&2
  exit 2
}
if [[ "$TARGET" =~ [\;=,\ ] ]]; then
  echo "Invalid target frame name: $TARGET" >&2
  exit 2
fi

PRE_OFFSET=$(awk -v s="$STANDOFF" -v a="$APPROACH" 'BEGIN { printf "0,0,-%.4f", s + a }')
FINAL_OFFSET=$(awk -v s="$STANDOFF" 'BEGIN { printf "0,0,-%.4f", s }')
ALIGN_RPY=$(awk -v d="$ROLL_DEG" 'BEGIN { printf "0,0,%.5f", d * 3.14159265358979 / 180 }')

if [ "$TOOL_CHECK" = true ]; then
  STATE=$(ros_in_tool_scene "timeout 15 ros2 topic echo --once /robot/tools/state" 2>&1)
  RC=$?
  if [ "$RC" -ne 0 ] || ! grep -q 'name:' <<<"$STATE"; then
    echo "Cannot read /robot/tools/state (exit code=$RC; is tool-scene-zenoh running?)." >&2
    echo "Use --no-tool-check to skip this check." >&2
    exit 1
  fi
  # Names of tools with on_arm: true (one per line), robust to field order within an entry.
  ON_ARM=$(awk '
    /^[[:space:]]*-?[[:space:]]*name:/ {
      n = $0; sub(/^.*name:[[:space:]]*/, "", n); gsub(/["'\'']/, "", n); cur = n
    }
    /on_arm:[[:space:]]*true/ { if (cur != "") print cur }
  ' <<<"$STATE")
  if [ "$TOOL" = none ]; then
    if [ -n "$ON_ARM" ]; then
      echo "Tool(s) on the arm: $(tr '\n' ' ' <<<"$ON_ARM"); expected none." >&2
      echo "Use ./tool_exchange.sh set none or --no-tool-check." >&2
      exit 1
    fi
  elif ! grep -qx "$TOOL" <<<"$ON_ARM"; then
    echo "Tool $TOOL is not on the arm (on arm: ${ON_ARM:-none})." >&2
    echo "Use ./tool_exchange.sh set $TOOL or --no-tool-check." >&2
    exit 1
  fi
fi

echo "=== approach_frame ==="
echo "tool        : $TOOL"
echo "tool_frame  : $TOOL_FRAME"
echo "planning_tip: ${TIP:-<default link>}"
echo "target      : $TARGET"
echo "standoff    : $STANDOFF m"
echo "approach    : $APPROACH m"
echo "speed       : $SPEED"
echo "roll        : $ROLL_DEG deg (align_rpy=$ALIGN_RPY)"
echo "elbow down  : $ELBOW"
echo "retreat     : $RETREAT"
echo "Reminder: with ARM_REQUIRE_CONFIRMATION=true approve each motion with:"
echo "  ros2 topic pub --once /arm_motion_confirm std_msgs/msg/Bool \"{data: true}\""
echo "Reminder: frame '$TARGET' must exist in TF (e.g. export BT_STATIC_FRAMES_CONFIG=<yaml>)."

ENV_ARGS=()
if [ -n "${BT_STATIC_FRAMES_CONFIG:-}" ]; then
  ENV_ARGS+=(-e BT_STATIC_FRAMES_CONFIG)
fi

BB="target_frame=$TARGET;tool_frame=$TOOL_FRAME;planning_tip=$TIP;pre_offset=$PRE_OFFSET;final_offset=$FINAL_OFFSET;align_rpy=$ALIGN_RPY;speed_lin=$SPEED;allow_elbow_down=$ELBOW;retreat=$RETREAT"

LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT

docker compose run --rm --no-deps \
  -e BT_FILE=/renee/src/renee_sw/renee_behavior_tree/behavior_tree/approach_frame.xml \
  -e BT_BLACKBOARD="$BB" \
  "${ENV_ARGS[@]}" \
  bt-zenoh 2>&1 | tee "$LOG"
RC=${PIPESTATUS[0]}

# BehaviorTree.CPP NodeStatus: SUCCESS=2, FAILURE=3 (runner logs "BT finished with status: N")
STATUS=$(grep -o 'BT finished with status: [0-9]*' "$LOG" | tail -n1 | grep -o '[0-9]*$')
if [ "$RC" -eq 0 ] && [ "$STATUS" = "2" ]; then
  echo "RESULT: SUCCESS (approach $TARGET with $TOOL)"
  exit 0
fi
echo "RESULT: FAILURE (approach $TARGET with $TOOL; runner status=${STATUS:-none}, exit code=$RC)"
exit 1
