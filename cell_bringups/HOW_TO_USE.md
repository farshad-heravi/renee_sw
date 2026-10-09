# How to use (real robot)

Day-to-day steps for running the stack on the real rover + UR arm.
Simulation, cloning and building are in [README.md](README.md).

## Network

```
Internet ── TP-Link router 192.168.10.1 (SSID RENEE / RENEE_5G)
              ├─ cable ── UR arm            192.168.10.10
              ├─ cable or wifi ── this PC   DHCP lease (e.g. 192.168.10.104)
              └─ wifi RENEE_5G ── Teltonika RUTX50 (rover router) 192.168.10.2
                                    └─ rover LAN 192.168.0.0/24 (unchanged)
                                         ├─ rover PC (ROS 1 master) 192.168.0.200
                                         ├─ sensors 192.168.0.10 / .11 / .12
                                         └─ (via rover PC) Jetson 192.168.1.60
```

- The rover's own network is not touched. The Teltonika joins `RENEE_5G` as a wifi client
  and comes back on its own after a power cycle.
- The rover LAN is reached through the Teltonika, so the PC needs the route
  `192.168.0.0/24 via 192.168.10.2`. `setup_router_network.sh` sets it.

## Every session

1. Power on the TP-Link, the rover and the UR arm. Give the rover a couple of minutes to boot.
2. Connect this PC to the TP-Link (cable preferred, or wifi `RENEE_5G`).
3. Run the network script from the repo root:
   ```
   ./cell_bringups/setup_router_network.sh
   ```
   It should end with `All good.`
4. On the UR pendant, check that the **External Control URCap host IP** equals the
   `UR_REVERSE_IP` the script just wrote to `.env` (it prints it). If it changed, update the
   pendant.
5. Start the services you need (see below).

## When to run `setup_router_network.sh`

Run it:
- **after every boot of this PC**, before `docker compose up` (the wired rover route isn't
  saved, on purpose).
- **after every (re)connect to the TP-Link**, like plugging the cable in, unplugging it, or
  switching between cable and wifi. Your IP changes with the link.
- **when your IP changed** (a new DHCP lease). The script rewrites `UR_REVERSE_IP` and
  `HOST_WIFI_IP` in `.env`. Restart `bridge-real` / `ur-real` afterwards so they pick it up,
  and update the pendant's External Control host IP.
- **when something is unreachable**, as a quick diagnosis. The last block pings the TP-Link,
  Teltonika, rover and UR, and opens one TCP port on the rover (11311) and the UR (29999).

What it does (no sudo needed):
1. Finds the interfaces on `192.168.10.0/24` and picks the cable over wifi if both are up.
2. Sets the rover route on that interface (metric 50). If wifi is also connected, the wifi copy
   gets metric 650 so rover traffic always uses one path.
3. Writes the PC's current IP into `.env` (`UR_REVERSE_IP`, `HOST_WIFI_IP`).
4. Runs the reachability check.

Options: `--no-env` leaves `.env` alone, and `--no-check` skips the reachability check.

## Starting the real-robot services

All from the repo root. `.env` provides the IPs.

| Goal | Command |
|---|---|
| UR arm only (driver + MoveIt + RViz) | `docker compose up ur-real` |
| Arm action servers (needs `ur-real`) | `docker compose up arm-action-servers` |
| Rover mapping | `docker compose up slam-real` |
| Rover localization on the saved map | `docker compose up localize-real` |
| Rover navigation | `docker compose up navigate-real` |
| Behavior tree | `docker compose up bt` |
| Wrist camera (ZED) capture server only | `docker compose up camera-server` |

- `slam-real`, `localize-real` and `navigate-real` start `bridge-real` (the ROS 1 ↔ ROS 2 bridge)
  on their own and wait until rover odometry arrives.
- `ur-real` runs standalone and publishes its own static `robot_map`. When the rover stack runs
  alongside, start it with `UR_STATIC_MAP_TF=false`.
- The UR only executes trajectories while the **External Control program runs on the pendant**.
- Jetson / camera access: one-time key setup with `docker compose run --rm jetson-ssh-setup`,
  then `ssh -J robot@192.168.0.200 jetson@192.168.1.60`.

## `slam-real`, `localize-real` and `navigate-real`

These are for the rover base. All three use `bridge-real`, which relays odom, scans and TF from the
rover's ROS 1 master to ROS 2 and passes `cmd_vel` back. Compose starts the bridge for you.

```
rover (ROS 1) ⇄ bridge-real ─┬─► slam-real       build a new map             (alone)
                             └─► localize-real   where am I on a saved map
                                      └─► navigate-real   drive to a goal on that map
```

| Service | Use it when | What it runs | Healthy when |
|---|---|---|---|
| `slam-real` | The environment has **no map yet or has changed** (furniture moved, a new room). Drive the rover around by hand to build one. | `slam_toolbox` in mapping mode (`configs/mapper_params_online_async_real.yaml`), front-laser self-hit filter, RViz | TF `robot_map → robot_odom` exists |
| `localize-real` | A map exists and you only need **the rover's pose on it**: to watch it in RViz, or to give the arm and BT a correct `robot_map` frame. It doesn't move the rover. | `slam_toolbox` in localization mode on `maps/$REAL_MAP` (default `real_robot_environment_v4`), `map_server` on `/map`, RViz | TF `robot_map → robot_odom` exists |
| `navigate-real` | The rover must **drive itself** to goals (RViz "Nav2 Goal", the BT's navigation steps). | Nav2 (`renee_rbvogui_navigation`, `*_real.yaml` configs), `cmd_vel` on `/robot/move_base/cmd_vel`, collision monitor | `/robot/bt_navigator` is up |

- **Run `slam-real` and `localize-real` one at a time.** Both publish `robot_map → robot_odom`.
- `navigate-real` starts `localize-real` itself, so `docker compose up navigate-real` is enough
  for autonomous driving. It reuses the RViz window from `localize-real`.
- **After mapping**, save both the occupancy map (`.yaml` + `.pgm`) and the slam_toolbox
  posegraph (`.posegraph` + `.data`) into `maps/` **from the same session**. `REAL_MAP` points
  at both. Start `localize-real` with `REAL_MAP=<name>` to use the new map.
- The rover's own safety lasers / PLC are **not active** under Nav2. The only protection is the
  collision monitor. `COLLISION_MODE=both|front|rear|none` (default `both`) selects which lasers
  it uses. Switch at runtime with `ros2 run renee_rbvogui_navigation collision_mode <mode>`.
- When the arm runs in the same session, start `ur-real` with `UR_STATIC_MAP_TF=false`. The
  rover stack then provides `robot_map`.

## `ur-real` and `arm-action-servers`

They are two layers. `ur-real` drives the arm; `arm-action-servers` gives our own code a simple
"move the arm there" action on top of it.

```
your code / bt / wrist-calibration
        │  /moveit_arm_motion_plan, /moveit_arm_joint_motion_plan
        ▼
arm-action-servers ──► move_group (/robot/move_action) ──► ur_robot_driver ──► UR arm
                       └──────────────── ur-real ─────────────────┘
```

**`ur-real`: the arm itself** (`ur_real_entrypoint.sh`, `start_moveit_real.launch.py`)
- Starts `ur_robot_driver` (talks to the UR at `UR_ROBOT_IP`, controllers incl.
  `scaled_joint_trajectory_controller`), MoveIt `move_group` in the `robot` namespace, and RViz.
- Loads this arm's kinematic calibration (`/renee/<UR_TYPE>_calibration.yaml`, else nominal).
- Publishes a fixed `robot_map → robot_base_footprint → robot_base_link → robot_chassis_link` chain
  so MoveIt works without the rover (turn off with `UR_STATIC_MAP_TF=false`).
- Use it alone when you want to **move the arm by hand from RViz** (MotionPlanning panel), check
  the driver / pendant connection, or run any tool that talks to `move_group` directly.
- Healthy once `/robot/move_action` is up.

**`arm-action-servers`: our motion API** (`arm_action_servers_entrypoint.sh`, `renee_action_servers`)
- Waits for `/robot/move_action`, then starts two action servers (planning group `arm`):

  | Action | Type | Goal |
  |---|---|---|
  | `/moveit_arm_motion_plan` | `ArmMotionPlan` | Cartesian `target_pose` (PoseStamped), optional `tcp_link` |
  | `/moveit_arm_joint_motion_plan` | `ArmJointMotionPlan` | `joint_names` + `joint_positions` |

  Both plan **and execute**, and accept a planner (`ompl`/`RRTConnect`, `pilz_industrial_motion_planner`/`PTP`/`LIN`, ...)
  and velocity / acceleration scaling.
- Use it whenever **a program, not a person, moves the arm**: the behavior tree (`bt`),
  wrist-camera calibration (`wrist-calibration`), `move_hand_eye_tcp.py`, or a manual
  `ros2 action send_goal`. Without it these clients have nothing to call.
- Detects sim vs real by itself (`ARM_ACTION_SERVERS_SIM_TIME=auto`: `use_sim_time` only if
  `/clock` is published), so the same service is used in simulation (on top of `moveit`).

Typical real-arm order: `docker compose up -d ur-real`, wait for `healthy`, then
`docker compose up -d arm-action-servers`. Example goal (for pose goals with no tool attached,
use `tcp_link: robot_arm_tool0`):

```
ros2 action send_goal /moveit_arm_joint_motion_plan renee_action_servers/action/ArmJointMotionPlan \
  "{joint_names: [...], joint_positions: [...], velocity_scaling: 0.1}"
```

## When to run `activate_scaled_trajectory_controller.sh`

`ur-real` activates `scaled_joint_trajectory_controller` at startup. Run this script when it is
up but the arm no longer moves:
- **after a protective stop, an emergency stop or a power cycle of the arm**, or after the
  program was stopped or the pendant was switched between Local and Remote. The External
  Control program stops, so MoveIt plans fine but nothing is executed (or execution times out).
- **after another controller was switched in** (freedrive, forward position/velocity, ...), or
  when MoveIt reports that `scaled_joint_trajectory_controller` is not active.

```
docker compose run --rm ros_terminal            # in another terminal, if none is running
./cell_bringups/activate_scaled_trajectory_controller.sh
```

What it does:
1. Runs its commands in the newest running `ros_terminal` container. Set `CONTAINER=<name>` to
   use another one, e.g. `CONTAINER=renee_sw-ur-real-1`.
2. Activates `scaled_joint_trajectory_controller`.
3. Reads `/io_and_status_controller/robot_program_running`. If the program isn't running, it
   calls `/io_and_status_controller/resend_robot_program` and waits up to 5 s.

It ends with `robot_program_running: true`. If it still fails after the resend, clear the cause on
the pendant first (popup, protective stop, Remote mode in headless mode) and run it again.

## Wrist camera only

`camera-server` runs only the ZED capture action server `/capture_camera_frames`. It doesn't
start MoveIt or the arm servers, so it runs alongside `ur-real` / `arm-action-servers` or without
them.

```
docker compose up -d camera-server
```

- It first starts `jetson-ssh-setup`, `jetson-code-sync` (syncs the Jetson code and starts the
  camera link service there) and `jetson-camera-tunnel` (port 7788 to the Jetson).
- The container turns `healthy` once `/capture_camera_frames` is up.
- The camera is on the Jetson. The rover no longer starts the ROS 1 ZED wrapper at boot
  (`ROBOT_RUN_EXTERNAL_MACHINE=false` in `~/robot_params/bringup.env` on the rover PC), so the
  camera is free for the camera link service.

Grab one RGB-D frame and save it on the host (`captures/<timestamp>/`: `rgb.png`, `depth.npy`,
`camera_info.json`, ...):

```
docker exec renee_sw-camera-server-1 bash -c 'cd /renee && source install/setup.bash && \
  python3 src/renee_sw/renee_action_servers/scripts/capture_rgbd_frame.py'
```

Or call the action directly (frames are published on the server's topics):

```
ros2 action send_goal /capture_camera_frames renee_action_servers/action/CaptureCameraFrames \
  "{mode: rgbd, num_frames: 5}"
```

Stop it with `docker compose stop camera-server`.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Script says "Not connected to the TP-Link" | The PC isn't on `192.168.10.0/24`. Plug in the cable or join `RENEE_5G`. |
| Teltonika / rover / UR "UNREACHABLE" in the check | The device is off or still booting, or the Teltonika isn't on `RENEE_5G`. Wait, then re-run. |
| Rover answers ping but SSH / 11311 time out | Seen right after power-up. It cleared by itself within a few minutes. It can also be the Teltonika's port-scan protection reacting to many port probes from one PC, so don't port-scan the rover. Wait and retry. |
| UR answers ping but 29999 / 30001-30004 time out | The UR's own firewall: pendant → Settings → Security. Allow `192.168.10.0/24` and enable the Dashboard / RTDE / primary interfaces. |
| `ssh root@192.168.0.1` shows a different host key | The Teltonika forwards wan port 22 to the rover PC, so you're talking to the rover. Don't accept the key. Use `ssh -J robot@192.168.0.200 root@192.168.0.1` or the web UI. |
| MoveIt plans but the arm doesn't move | The External Control program stopped or the trajectory controller is inactive. Run `./cell_bringups/activate_scaled_trajectory_controller.sh`. |
| UR connects then drops / protective stops | The PC is on wifi. Use the cable, re-run the script, and update the pendant host IP. |
| Camera capture fails with `Connection reset by peer` | Nothing listens on port 7788 on the Jetson. Check `docker logs renee_sw-jetson-code-sync-1`: if it says `the camera is held by: zed_wrapper_node`, the ROS 1 ZED wrapper is running. Stop it (`ssh -J robot@192.168.0.200 jetson@192.168.1.60 'screen -S zed -X quit'`), then `docker compose up jetson-code-sync` to start the camera link service. |

## One-time setup (already done, for reference)

- **TP-Link:** LAN `192.168.10.1/24`, router mode, WAN = building network. The DHCP pool is
  still the default (`.100–.199`), so the UR's static `.10` is outside it.
- **Teltonika RUTX50** (RutOS 7.13): interface `RENEE` (static `192.168.10.2`, gateway
  `192.168.10.1`, metric 3) in the wan zone, with a wifi client for `RENEE_5G` on the 5 GHz
  radio. Its own AP `SHRP0-250211AB_5G` therefore runs on the same channel (36). Plus the
  firewall rule `RENEE ping to LAN`. The pre-change configs are saved on the router as
  `/root/{wireless,network,firewall}.bak-pre-renee`.
- **UR pendant:** static `192.168.10.10/24`, gateway `192.168.10.1`.

## Still to do

- Reserve the PC's ethernet MAC on the TP-Link (and, if you use it, the wifi MAC), so the
  PC's IP and the pendant's External Control host IP stop changing.
- Optional: add a static route on the TP-Link (`192.168.0.0/24` → `192.168.10.2`), so other
  devices on the router can reach the rover without their own route.
