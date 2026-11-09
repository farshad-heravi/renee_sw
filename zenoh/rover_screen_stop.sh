#!/bin/bash
# Sourced helper (not executed): stop a `screen` session on the ROS 2 RB-Vogui
# over ssh so a service of ours can replace it without node/topic clashes.
# Needs VOGUI_PASSWORD (and optionally VOGUI_HOST) in the environment.
# Author: Alexis Fraudita (alexis.fraudita@iit.it)

# rover_stop_screen <session> <restore_launch_file> <log_prefix>
# Quits the rover screen session; already stopped counts as success. Verifies
# via `screen -ls` that no `<pid>.<session>` remains and prints the command
# that restores it. Returns non-zero with a message on stderr on any failure.
rover_stop_screen() {
    local session="$1" restore_launch="$2" prefix="$3"
    local host="${VOGUI_HOST:-192.168.0.200}"
    local ssh_cmd=(sshpass -e ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
                   -o ConnectTimeout=5 -o LogLevel=ERROR "robot@${host}")
    local restore_cmd="ssh robot@${host} 'bash -ic \"screen -S ${session} -d -m ros2 launch robot_bringup ${restore_launch}\"'"
    local err sessions
    export SSHPASS="${VOGUI_PASSWORD:-}"
    if [ -z "$SSHPASS" ]; then
        echo "[$prefix] ERROR: VOGUI_PASSWORD is unset, cannot stop rover session '$session'" >&2
        return 1
    fi
    # `screen -X quit` fails with "No screen session found" when it is already
    # stopped; that is the desired state, so it is not an error.
    if ! err=$(timeout 15 "${ssh_cmd[@]}" "screen -S ${session} -X quit" 2>&1); then
        case "$err" in
            *"No screen session found"*|*"No screen sessions"*) ;;
            *) echo "[$prefix] ssh to the rover failed: $err" >&2; return 1 ;;
        esac
    fi
    # `screen -ls` exits non-zero when there are no sessions, so capture it
    # separately and only fail if ssh itself did not run.
    if ! sessions=$(timeout 15 "${ssh_cmd[@]}" 'screen -ls; true' 2>&1); then
        echo "[$prefix] could not list rover screen sessions: $sessions" >&2
        return 1
    fi
    if grep -Eq "[0-9]+\.${session}[[:space:]]" <<<"$sessions"; then
        echo "[$prefix] rover screen session '$session' is still present" >&2
        return 1
    fi
    echo "[$prefix] rover session '$session' stopped (restore with: $restore_cmd)"
}

# rover_stop_screen_or_exit <session> <restore_launch_file> <log_prefix> <skip_var_name>
# Stops the session unless the env var named <skip_var_name> is "false" (then
# the session is assumed stopped manually). On failure explains the clash and
# exits the calling script with 1; on success waits 3 s so the rover nodes'
# Zenoh liveliness tokens disappear before ours appear.
rover_stop_screen_or_exit() {
    local session="$1" restore_launch="$2" prefix="$3" skip_var="$4"
    if [ "${!skip_var:-true}" = false ]; then
        echo "[$prefix] ${skip_var}=false: assuming rover session '$session' is already stopped"
        return 0
    fi
    if ! rover_stop_screen "$session" "$restore_launch" "$prefix"; then
        echo "[$prefix] ERROR: could not stop the rover's '$session' session. Its nodes clash" >&2
        echo "  with ours (duplicate node/action names, conflicting TF or cmd_vel), so starting" >&2
        echo "  now is unsafe. Stop it manually on the rover (screen -S $session -X quit) and" >&2
        echo "  set ${skip_var}=false to skip this step." >&2
        exit 1
    fi
    sleep 3
}
