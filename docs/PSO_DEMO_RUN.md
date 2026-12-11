# Running the PSO demo (`campetella_demo`) in the cell, and recording it

INTRA (the owners of the PSO) built a demo in IPNexus that sends our tasks to the cell one by one over `/execute_bt`.
They want a video of it running in our cell **by the end of 2026-12-12**, because their first draft is due on Monday.
Their package (`campetella_cell_relay.zip`, with `README_Campetella_RENEE.md`) and the logins come from Farshad.
**Do not commit the zip or the README to this repo, and do not paste them anywhere:** the README contains the platform passwords.

Read `docs/EXECUTE_BT_CHANGES.md` first. It explains how the `/execute_bt` server mode of `renee_bt_node` works.

```
IPNexus PSO ══ wss 443, outbound only ══► cell_relay.py (cell PC) ─ rmw_zenoh, domain 38 ─► /execute_bt (bt-zenoh)
```

The relay only connects outward, so no port has to be opened on our side.
It carries only `/execute_bt` (see `channels.yaml`), and it moves nothing by itself.

## 0. Get the code

The server mode exists only on branch `feat/execute-bt-action`, in `renee_sw` and in `renee_behavior_tree`.
It also needs the new package `renee_interfaces`.
The branch is on GitLab (`origin`) and GitHub, and it is based on `real_setup`.

```bash
git fetch origin && git checkout feat/execute-bt-action && git submodule update      # renee_behavior_tree at the matching commit
colcon build --packages-select renee_interfaces screwdriver_interfaces renee_action_servers renee_behavior_tree
```

## 1. Start the BT node in server mode

```bash
BT_ACTION_SERVER=true docker compose up bt-zenoh
```

In another container on the same stack (`ros_terminal`), run `ros2 action list`. It must show `/execute_bt`.
Do not start the consoles or a one-shot BT at the same time.

## 2. Start the relay (Part A of their README, adapted to our setup)

Their README assumes ROS is on the host. In our setup ROS runs in containers, so use `renee-zenoh:jazzy`.
**That image has no `websockets`, so install it in the container.**
There is also a gotcha that their README misses: our nodes must be **Zenoh clients** of the local router.
Without `ZENOH_SESSION_OVERRIDE` (see the comment in `docker-compose.yaml:190`) the relay may not see `/execute_bt`.

```bash
mkdir -p ~/frc_link && unzip campetella_cell_relay.zip -d ~/frc_link     # cell_relay.py, frc_link_common.py, channels.yaml, campetella_cell_sim.py
mkdir -p ~/.config/renee && read -rsp 'campetella password: ' P; echo; printf '%s' "$P" > ~/.config/renee/frc_password; unset P; chmod 600 ~/.config/renee/frc_password

docker run --rm -it --network host --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -v "$PWD":/renee -v ~/frc_link:/frc_link:ro -v ~/.config/renee/frc_password:/frc_password:ro \
  -e RMW_IMPLEMENTATION=rmw_zenoh_cpp -e ROS_DOMAIN_ID=38 \
  -e ZENOH_SESSION_OVERRIDE='mode="client";connect/endpoints=["tcp/127.0.0.1:7447"]' \
  -e ZENOH_CONFIG_OVERRIDE='mode="client";connect/endpoints=["tcp/127.0.0.1:7447"]' \
  -e FRC_CELL=campetella -e FRC_USERNAME=campetella -e FRC_PASSWORD_FILE=/frc_password \
  -e FRC_LINK_CHANNELS=/frc_link/channels.yaml -e FRC_LOG_MESSAGES=1 \
  --entrypoint bash renee-zenoh:jazzy -c '
    pip3 install -q --user --break-system-packages websockets==15.0.1 &&
    source /opt/ros/jazzy/setup.bash && source /renee/install/setup.bash &&
    PYTHONPATH=/frc_link python3 -u /frc_link/cell_relay.py' 2>&1 | tee relay_$(date +%F_%H%M).log
```

Run this from the workspace root, where `install/` is.
`--user` runs the container as you, so it can read your `chmod 600` password file. Without it, the container runs as `robot` (uid 1000) and fails with `Permission denied: '/frc_password'`.
The file must belong to you, not to root: `ls -l ~/.config/renee/frc_password` (if needed, `sudo chown $USER: ~/.config/renee/frc_password`).
It is connected when the log shows `carrying 1 channel(s): /execute_bt` and `connected to wss://pso-campetella...`.
Run only one relay: a second one takes the link over from the first.

## 3. Rehearse without the robot moving

Do these two steps in order:

1. **Link only:** stop `bt-zenoh`.
   In a second container with the same `docker run` line, run their `campetella_cell_sim.py` in place of `cell_relay.py`, with `CAMP_SIM_SPEED=2`.
   The simulator stands in for `bt-zenoh`, so keep the relay running.
   Then run the demo from the PSO (step 5).
   All 9 boxes should go green in about one minute. This proves the login, the relay and Zenoh work.
2. **Our real tree names:** start `bt-zenoh` again (step 1) with the robot driver off or the arm in a safe state.
   Send a goal with a wrong name, for example `ros2 action send_goal /execute_bt renee_interfaces/action/ExecuteBT "{task_name: 'NoSuchTask'}"`.
   The result message must list our trees, and it must include `NavigateRoverToPose`, `ToolExchange`, `ExecuteScanTrajectory`, `InspectDefects`, `ExecuteCleaningPasses` and `servo_grasp_place_urscript`.

## 4. Fix the demo's placeholders in the PSO before anything moves

The demo's rover poses and clamp numbers are **placeholders**:

| Boxes | Action to edit | Values to set |
|---|---|---|
| 01, 07 | `camp_demo_s01`, `camp_demo_s07` | rover pose at the tool rack: `goal_x`, `goal_y`, `goal_yaw` (map frame, rad) |
| 03 | `camp_demo_s03` | rover pose at the Campetella robot |
| 02, 08 | `camp_demo_s02`, `camp_demo_s08` | the `clamp` of the tool to pick, then to place |

**`0, 0, 0` will drive the rover to the map origin. Do not run it as it is.**
Their README (Part D) explains how to edit an action.
The demo may contain steps we cannot run today, for example because the perception for 04/05 is not up, or the rover is not in the map.
In that case, make our own activity with only the steps that work: **Create Activity Diagram**, then copy the `camp_demo_sNN` actions you need.
That is better than a failing demo on video.

Box 09 runs `servo_grasp_place_urscript` with `servo_grasp_place_urscript.yaml`.
That tree **no longer goes to the taught force waypoint** (see `EXECUTE_BT_CHANGES.md`), so do a slow, supervised run of it first.

## 5. Run it

Follow Part B of their README to log in. The logins are in the README, or ask Farshad.

1. Choose the use case **Campetella (UC3)**, then open **Process Scheduler & Orchestrator**.
2. Go to **Load Activity for Execution**, pick the activity, check that the relay log shows `connected`, and press start in **Execution Controls**.
3. A person must stand at the cell with the e-stop at hand.
   Each arm motion still waits for operator approval: approve it in the cell GUI as usual.
4. To stop a run, cancel it in the PSO, or use `/bt_command stop` in the cell.
   Either way, the PSO stops at the failed box and shows our `message` and `failed_node_*`.

## 6. Recording (what INTRA needs to see)

INTRA needs to see that each box in the PSO makes the robot do that task. Record three things at the same time:

| What | How |
|---|---|
| **Screen:** the PSO execution page, plus a terminal with the relay log | OBS, or `ffmpeg -f x11grab -framerate 15 -i $DISPLAY -c:v libx264 -crf 28 pso_screen.mkv` (Ctrl+C to stop) |
| **Cell:** a camera on the robot, wide enough to show the rover and the arm | a phone on a tripod is enough |
| **Data:** the relay log (`tee` above), and optionally `ros2 bag record /bt_task_status` | for the per-task durations (see below) |

Tips:

- At the start, show the PSO screen and the robot in the same camera shot, or clap once, so that the two videos can be synced.
- For a quick delivery, a side-by-side cut is enough, made with any editor or with `ffmpeg -i screen.mkv -i cell.mp4 -filter_complex hstack ...` after both are scaled to the same height.
- Speed up the long motion or approval waits, and say so in a caption.
- Keep the final file small (1080p at most, a few minutes).

## 7. Send back to Farshad (for the reply to INTRA)

- the video, plus the raw screen recording and the camera recording
- the **real parameters** used: the rover poses and the clamps of boxes 01/02/03/07/08 (this is their question 1)
- the **measured duration of each task**, from `execution_time_sec` in the result lines of the relay log (`result status 4 {...}`); INTRA uses it for the PSO timeouts, which are 1800 s now (their question 2)
- any box that failed: its `message` and `failed_node_*`, and the relay log
- anything their README got wrong for our setup, beyond the two points in step 2
