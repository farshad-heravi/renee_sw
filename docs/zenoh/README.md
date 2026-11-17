# Zenoh stack (real robot, ROS 2 RB-Vogui)

Index of every process that runs over `rmw_zenoh` against the ROS 2 rover: what it starts, what
it waits for, what it consumes and produces. What to bring up for each mission:
[workflows.md](workflows.md); TF frames: [tf_frames.md](tf_frames.md).

Scope: services named `*-zenoh` plus `zenoh-router` and `rover-clock-sync` in
[docker-compose.yaml](../../docker-compose.yaml). The legacy ROS 1 rover path (`bridge-real`,
`*-real`) and the simulation are out of scope here; see [../README.md](../README.md).

> Source: `docker-compose.yaml` (dependencies, healthchecks, environment) and the entrypoint headers in
> `zenoh/`. Each process page verifies the internals against the code.

## 1. Common base (`x-zenoh-real`)

Every Zenoh service inherits this template:

| Setting | Value | Why |
|---|---|---|
| Image | `renee-zenoh:jazzy` (`docker/Dockerfile.zenoh`) | One image for all Zenoh services; rebuild with `docker compose build zenoh-router` |
| Network | `network_mode: host` | Router on `127.0.0.1:7447` is reachable from every container |
| `RMW_IMPLEMENTATION` | `rmw_zenoh_cpp` | |
| `ROS_DOMAIN_ID` | `VOGUI_ROS_DOMAIN_ID` (default `38`) | Same domain as the rover |
| `ZENOH_CONFIG_OVERRIDE` | `mode="client"; connect tcp/127.0.0.1:7447` | Local nodes are **clients** of the local router, never peers (in peer mode they receive the rover's `127.0.0.1` locators and never see rover data) |
| `VOGUI_HOST` | default `192.168.0.200` | Rover PC (ssh for stopping its own nodes, clock sync) |
| `ROVER_STOP_NAV`, `ROVER_STOP_LOCALIZATION` | `true` | Our Nav2 / slam_toolbox replace the rover's own |
| `ROVER_FRAME_ALIASES` | `false` | The ROS 2 rover already publishes its frames |
| `UR_ROS2_ROVER` | `true` | Arm model is merged with the ROS 2 rover model |
| `.env` | loaded if present | IPs, passwords (`VOGUI_PASSWORD`), poses |

## 2. Network topology

```mermaid
flowchart LR
  subgraph HOST["This PC (all *-zenoh containers, host network)"]
    N1["localize / navigate / ur / arm-action-servers / bt / ..."]
    R1["zenoh-router<br/>rmw_zenohd + watchdog<br/>tcp 127.0.0.1:7447"]
    N1 -->|"client sessions"| R1
  end
  subgraph ROVER["RB-Vogui PC 192.168.0.200 (ROS 2 Jazzy, domain 38)"]
    R2["rover zenoh router<br/>tcp :7447"]
    N2["base control, lasers, odom, imu, twist_mux"]
    N2 --> R2
  end
  R1 <-->|"router to router over wifi<br/>VOGUI_ZENOH_ENDPOINT"| R2
  ARMHW["UR arm (LAN)"] <-->|"ur_robot_driver"| N1
  JET["Jetson (ZED)"] <-->|"camera link via rover PC"| N1
```

Router link filters (set in `zenoh-router`, egress on `VOGUI_UPLINK_IFACE` only):

- `/tf` towards the rover capped at **10 Hz** (the UR driver publishes arm TF at ~500 Hz and saturated the wifi).
- Our liveliness tokens (`@ros2_lv/**`) are **not** sent to the rover.
- Our costmaps and `/map` are **not** sent to the rover.
- Larger TX queue (16) and `wait_before_close` 30 s to survive Teltonika latency spikes.

## 3. Startup and dependency graph

Arrows read "waits for". `healthy` = the dependency's healthcheck passed; `started` = container running.

```mermaid
flowchart BT
  ROUTER["zenoh-router<br/>healthy: rover odom visible"]
  CLOCK["rover-clock-sync"]
  LOC["localize-zenoh<br/>healthy: TF robot_map to robot_odom"]
  NAV["navigate-zenoh<br/>healthy: node /robot/bt_navigator"]
  UR["ur-zenoh<br/>healthy: action /robot/move_action"]
  AAS["arm-action-servers-zenoh<br/>healthy: motion, joint, camera_placement, tool_placement"]
  TS["tool-scene-zenoh"]
  TC["tool-console-zenoh<br/>http 8092"]
  GR["gripper-zenoh<br/>healthy: action /rg6_controller"]
  CAMP["campetella-zenoh<br/>healthy: topic /campetella_robot_description"]
  DOCK["docking-station-zenoh"]
  TWIN["twin-zenoh<br/>healthy: topic /renee_twin/state"]
  MARK["scan-markers-zenoh"]
  GEN["scan-generator-zenoh<br/>healthy: action /generate_scan_poses<br/>viewer http 8091"]
  CAM["camera-server-zenoh<br/>healthy: action /capture_camera_frames"]
  WCAL["wrist-calibration-zenoh,<br/>wrist-calibration-tf-zenoh"]
  SCREW["screw-detection-action-server-zenoh<br/>healthy: action /detect_screw"]
  VSCREW["vision-screw-pose-zenoh<br/>profile vision"]
  BT["bt-zenoh<br/>healthy: topic /bt_task_status"]

  LOC -->|"healthy"| ROUTER
  LOC -->|"started"| CLOCK
  NAV -->|"healthy"| LOC
  NAV -->|"healthy"| ROUTER
  NAV -->|"started"| CLOCK
  UR -->|"healthy"| ROUTER
  UR -->|"started"| TS
  UR -->|"started"| AAS
  AAS -->|"healthy"| ROUTER
  TS -->|"healthy"| ROUTER
  TC -->|"started"| TS
  TC -->|"healthy"| AAS
  GR -->|"healthy"| ROUTER
  CAMP -->|"healthy"| ROUTER
  DOCK -->|"healthy"| ROUTER
  TWIN -->|"healthy"| ROUTER
  MARK -->|"healthy"| ROUTER
  GEN -->|"healthy"| CAMP
  CAM -->|"healthy"| ROUTER
  WCAL -->|"healthy"| ROUTER
  SCREW -->|"healthy"| ROUTER
  SCREW -.->|"started, optional"| CAM
  SCREW -.->|"started, optional"| WCAL
  VSCREW -->|"healthy"| ROUTER
  BT -->|"healthy"| UR
  BT -->|"healthy"| NAV
  BT -->|"healthy"| AAS
  BT -->|"started"| TS
```

Notes:

- `ur-zenoh` pulls up `tool-scene-zenoh` and `arm-action-servers-zenoh`; both wait for `move_group`
  themselves (`wait_for_ros` in their entrypoints).
- `bt-zenoh` pulls up almost the whole stack. It does **not** depend on `camera-server-zenoh`,
  `campetella-zenoh` or `scan-generator-zenoh`: the scan trees need them started by hand.
- `camera-server-zenoh` and `wrist-calibration-zenoh` optionally run `jetson-ssh-setup`,
  `jetson-code-sync` and `jetson-camera-tunnel` first (`required: false`).
- `vision-screw-pose-zenoh` is in the `vision` profile: `--profile vision` is needed to start it, and
  `screw-detection-action-server-zenoh` does not start it.
- There is **no** `slam-zenoh`: mapping is not on the Zenoh stack. `localize-zenoh` uses a saved
  map (`maps/real_robot_environment_v4` by default).

## 4. Process catalog

| # | Process | Service(s) | Inputs | Outputs | Consumed by |
|---|---|---|---|---|---|
| Z0 | Middleware link | `zenoh-router` | `VOGUI_ZENOH_ENDPOINT` / `VOGUI_IP`, `VOGUI_UPLINK_IFACE` | Local router `tcp/127.0.0.1:7447` bridged to the rover graph | Every Zenoh service |
| Z1 | Clock sync | `rover-clock-sync` | `VOGUI_PASSWORD`, host clock | Rover clock within ~20 ms of the host | TF lookups, Nav2, recordings |
| Z2 | Localization | `localize-zenoh` | Rover `/scan`, odom, TF; `maps/<map>.{yaml,pgm,posegraph,data}` | TF `robot_map → robot_odom`, `/map`, `/relocalize` and `/relocalize_global` (`std_srvs/Trigger`); stops rover localization | Z3, Z5, Z6, Z8, RViz |
| Z3 | Navigation | `navigate-zenoh` | `/map`, TF, `NavigateToPose` goals; `NAV_MOTION_MODEL` (omni / ackermann); `COLLISION_MODE` | Twist on `/robot/move_base/cmd_vel` (rover `twist_mux`); stops rover Nav2 | Z10 |
| Z4 | Arm driver + MoveIt | `ur-zenoh` | UR at `UR_ROBOT_IP`, External Control on the pendant (`UR_REVERSE_IP`) | `/joint_states`, arm TF, `/robot_description` (base + arm), `/robot_description_semantic`, `/robot/move_action` | Z5, Z6 |
| Z5 | Arm action servers | `arm-action-servers-zenoh` | `move_group`, `/robot_description`, `/joint_states`; `ARM_REQUIRE_CONFIRMATION` (default `true`) | `/moveit_arm_motion_plan`, `/moveit_arm_joint_motion_plan`, `/camera_placement`, `/tool_placement`, `/record_robot_state`, optional `/detect_6d_pose` | Z8, Z10, Z6 |
| Z6 | Tool handling | `tool-scene-zenoh`, `gripper-zenoh`, `tool-console-zenoh` | `tool_scene_real.yaml`, RG6 Compute Box (`GRIPPER_IP`), BT configs | `/robot/{attach,detach,can_attach,can_detach}_tool/<tool>`, `/robot/tools/state`, tool TFs, `/rg6_controller`, `/rg6/joint_states`, web console :8092 | Z10 |
| Z7 | World references | `campetella-zenoh`, `docking-station-zenoh` | `CAMPETELLA_X/Y/Z/YAW`, `DOCK_X/Y/Z/YAW` | `/campetella_robot_description`, TF `robot_map → campetella_base_link`; `/docking_station_robot_description`, TF `robot_map → docking_station_link` | Z8, RViz, viewer |
| Z8 | Trajectory generation | `scan-generator-zenoh`, `scan-markers-zenoh` | `SCAN_EXPERIMENT` YAML, Campetella model/TF, `/camera_placement` (validation) | `/generate_scan_poses`, `/generate_trajectory`, latched `/scan_trajectory`, `config/trajectories/<date>/<run>/`, `/scan_trajectory/markers`, viewer :8091 + rosbridge :9090 | Z10 |
| Z9 | Wrist camera | `camera-server-zenoh`, `wrist-calibration-zenoh`, `wrist-calibration-tf-zenoh`, `wrist-calibration-rviz-zenoh` | ZED on the Jetson (camera link), arm poses | `/capture_camera_frames`; TF `robot_arm_tool0 → wrist_camera_calibrated_optical_frame` | Z10 |
| Z10 | Mission execution | `bt-zenoh` | `BT_FILE`, `BT_BLACKBOARD`, `BT_SCAN_TRAJECTORY_FILE` or `/scan_trajectory`, `BT_CAPTURE_SESSION_DIR`, gripper/IO/tool configs | Calls to Z3, Z5, Z6, Z9; capture sessions in `data/scan_sessions/`; `/bt_task_status` | — |
| Z11 | Digital twin | `twin-zenoh` (`renee_twin` submodule) | `CAMPETELLA_*` or `TWIN_MACHINE_POSE`, rover TF, `/robot/goal_pose`, `/robot/plan`, events on `/renee_twin/event` | Parts' disassembly state, defects, alerts, rover pose and Nav2 path in RViz; `/renee_twin/state`. Never moves the robot | Operator |
| Z12 | Screw detection | `screw-detection-action-server-zenoh`, `vision-screw-pose-zenoh` (profile `vision`, GPU) | `DetectScrew` goals, `/capture_camera_frames`, YOLO model `renee_vision_modules/local/models/screw_detection/best.pt`, hand-eye TF | `/detect_screw` (screw pose averaged over N frames, in `robot_arm_base`); `/camera_frame/...`, `/screw_pose/metadata_json` | Python clients; BT `DetectScrew` (disassembly trees) |
| — | Debug shell | `ros-terminal-zenoh` | — | Interactive shell on the Zenoh graph | — |

## 5. Data flow for a scan mission

```mermaid
flowchart LR
  ROV["Rover: scan, odom, imu, TF"] --> LOC["Z2 localize-zenoh"]
  LOC -->|"robot_map to robot_odom"| NAV["Z3 navigate-zenoh"]
  LOC -->|"robot_map"| CAMP["Z7 campetella-zenoh"]
  CAMP -->|"machine model + TF"| GEN["Z8 scan-generator-zenoh"]
  AAS["Z5 arm-action-servers-zenoh"] -->|"camera_placement validates poses"| GEN
  GEN -->|"scan_trajectory + trajectory.yaml"| BT["Z10 bt-zenoh<br/>execute_scan_trajectory.xml"]
  BT -->|"NavigateToPose"| NAV
  NAV -->|"cmd_vel"| ROV
  BT -->|"CameraPlacement, ArmGoToJointState"| AAS
  AAS -->|"move_group goals"| UR["Z4 ur-zenoh"]
  BT -->|"capture_camera_frames"| CAM["Z9 camera-server-zenoh"]
  CAL["Z9 wrist-calibration-tf-zenoh"] -->|"hand-eye TF"| CAM
  BT -->|"record_robot_state"| AAS
  CAM --> SES[("data/scan_sessions")]
  AAS --> SES
```

Typical commands (from the entrypoint and compose comments):

```bash
docker compose up navigate-zenoh            # router + clock sync + localization + Nav2
docker compose up ur-zenoh                  # arm + tool scene + arm action servers
docker compose up campetella-zenoh camera-server-zenoh wrist-calibration-tf-zenoh
SCAN_EXPERIMENT=mapping_real_v3 docker compose up scan-generator-zenoh
BT_FILE=execute_scan_trajectory.xml \
BT_CAPTURE_SESSION_DIR=/renee/src/renee_sw/data/scan_sessions/<run> docker compose up bt-zenoh
```

