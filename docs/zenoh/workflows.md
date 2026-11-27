# Workflows on the Zenoh stack

What to bring up for each process, and the inputs and outputs of every module involved.

> Source: compose services, entrypoints, behavior trees and action servers. Not run end to end
> while writing; check commands before use.

Related: [README.md](README.md) (stack index), [tf_frames.md](tf_frames.md).

## 0. Common base (always)

```
zenoh-router ──► rover-clock-sync
     │
     └──► ur-zenoh ──┬──► tool-scene-zenoh
                     └──► arm-action-servers-zenoh
```

Command: `docker compose up ur-zenoh` (also starts the router, `tool-scene-zenoh` and the arm action servers).

| Module | Input | Output |
|---|---|---|
| `zenoh-router` | Rover router (`192.168.0.200:7447`) | Rover graph on `127.0.0.1:7447` |
| `rover-clock-sync` | Host clock, `VOGUI_PASSWORD` | Rover clock within ~20 ms of the host |
| `ur-zenoh` | UR at `UR_ROBOT_IP`, External Control on the pendant, `ur15_calibration.yaml` | `/joint_states`, TF `robot_arm_*`, `/robot_description(_semantic)`, `/robot/move_action` |
| `tool-scene-zenoh` | `tool_scene_real.yaml`, arm and clamp TF | attach/detach/can_* services, `/robot/tools/state`, planning scene, TCP TFs |
| `arm-action-servers-zenoh` | `move_group`, `/joint_states`, TF, `/arm_motion_confirm` | `/moveit_arm_motion_plan`, `/moveit_arm_joint_motion_plan`, `/camera_placement`, `/tool_placement`, `/record_robot_state` |

With `ARM_REQUIRE_CONFIRMATION=true` (default), every arm motion waits for
`ros2 topic pub --once /arm_motion_confirm std_msgs/msg/Bool "{data: true}"`.

## 1. Camera frames

Bring up: the base (optional, needed only for the camera pose) +
`docker compose up camera-server-zenoh wrist-calibration-tf-zenoh`.
First time: `docker compose run --rm jetson-ssh-setup`.

```
ZED (Jetson) ─► camera_link_service (Jetson 127.0.0.1:7788)
                     │  ssh -L  (jetson-camera-tunnel)
                     ▼
        capture_camera_frames_action_server (PC 127.0.0.1:7788)   [camera-server-zenoh]
                     │  /capture_camera_frames
                     ▼
        client: BT CaptureRgbdFrame | /detect_6d_pose | test_capture_client
```

| Module | Input | Output |
|---|---|---|
| `jetson-ssh-setup` (once) | Jetson credentials | SSH key in volume `jetson_ssh` |
| `jetson-code-sync` | `renee_perception` code | Code on the Jetson, `camera_link_service` started (ZED → TCP) |
| `jetson-camera-tunnel` | `jetson` ssh alias (via the rover PC) | Tunnel host `127.0.0.1:7788` → Jetson; one client at a time, newest connection wins |
| `camera-server-zenoh` | Tunnel on 7788, `camera_frames_real.yaml`, `CAMERA_FRAME` | `/capture_camera_frames`: `rgb`, `depth` (32FC1, m), `camera_info`, `stamps` (PC time), `clock_offset_ms`, `timestamps_valid`; N > 1 frames published on topics; nothing saved to disk |
| `wrist-calibration-tf-zenoh` | Saved calibration (`wrist_camera_calibration/saved/`) | TF `robot_arm_tool0 → wrist_camera_calibrated_optical_frame` |

Timestamp validation: `max_rtt_ms` 100, `max_clock_offset_ms` 50; otherwise `timestamps_valid=false`.

## 2. Tool changing

Bring up: the base (+ `gripper-zenoh` optional, to see the RG6 fingers). Run with one of:

- `./tool_exchange.sh <pick|place|check_pick|check_place|check> <1-4>`: `bt-zenoh` with
  `run --no-deps` (no navigation).
- `docker compose up tool-console-zenoh` → `http://<host>:8092` (runs its own BT in its container;
  do not run it together with `bt-zenoh`).

```
tool_exchange.sh / tool-console ─► bt-zenoh (tool_exchange.xml, operation, clamp)
   │ CallTrigger /robot/can_attach|can_detach/<tool>      ─► tool-scene-zenoh
   │ ArmGoToJointState (Home, family safe)                ─► /moveit_arm_joint_motion_plan
   │ ArmGoToPose LIN (pre-pose, insert, slide, out)       ─► /moveit_arm_motion_plan
   │ CallTrigger /robot/attach_tool|detach_tool/<tool>    ─► tool-scene-zenoh
   ▼
arm-action-servers ─► move_group ─► ur_robot_driver ─► UR
```

| Module | Input | Output |
|---|---|---|
| `bt-zenoh` (`tool_exchange.xml`) | `BT_BLACKBOARD="operation=pick;clamp=3"` | Home → safe → pre → LIN in → attach → LIN out → Home; exit 0/1 |
| `tool-scene-zenoh` | `can_*`/`attach`/`detach` calls, arm and clamp TF | Rules + distance ≤ 2 cm; tool moved in the planning scene; TCP TFs; `/robot/tools/state` |
| `arm-action-servers-zenoh` | PTP / LIN goals | Executed motions |
| `tool-console-zenoh` (optional) | Web clicks | BT with approve/reject/STOP, clamp state |
| `./tool_exchange.sh set <tool>` / `state` | — | Correct or print the state, no motion |

Clamps: 1 `pointer_tester` (FRONT), 2 `hoto_screwdriver` (FRONT, place pre-pose pending), 3 `rg6_tool` (REAR), 4 `suction_cup` (REAR).
Requires `UR_END_EFFECTOR=none` and the initial state in `tool_scene_real.yaml` matching reality.

`ur-zenoh` defaults to `UR_STATIC_MAP_TF=false`: the rover and `localize-zenoh` provide
`robot_map → robot_base_footprint`. **To test only the arm** (no rover stack, no `localize-zenoh`), start
it with `UR_STATIC_MAP_TF=true docker compose up ur-zenoh` so MoveIt gets a static `robot_map`. Never use
`true` together with `localize-zenoh`: two publishers of the same frame make the arm TF jump.

## 3. Grasping with detection (RG6 or suction cup)

Bring up (on top of the base, with the tool already on the arm):

```bash
docker compose --profile vision-fp up -d vision-fp-pose          # FoundationPose on 127.0.0.1:7791
ARM_START_DETECT_6D_POSE=true docker compose up ur-zenoh         # adds /detect_6d_pose
```

FoundationPose on the GPU workstation instead (`192.168.10.103`):

```bash
# on the workstation (same renee_sw clone):
FP_POSE_BIND=192.168.10.103 docker compose --profile vision-fp up -d vision-fp-pose
# on the cell PC: check, then point the client at it
timeout 3 bash -c '</dev/tcp/192.168.10.103/7791' && echo FP up
FP_POSE_HOST=192.168.10.103 ARM_START_DETECT_6D_POSE=true docker compose up ur-zenoh
```

`arm-action-servers-zenoh` logs `FoundationPose reachable at ...` or an `ERROR: ... NOT reachable` line at start.

```bash
docker compose up camera-server-zenoh gripper-zenoh localize-zenoh
BT_FILE=grasp_detected_object.xml \
BT_BLACKBOARD="object_name=transversal9;grasp_offset=0,0,-0.045;open_width=30;relocalize=true;use_ready_pose=false;return_to_safe=false" \
docker compose run --rm --no-deps bt-zenoh
```

Servo grasp and place (RG6, transversal9): needs `ARM_START_DETECT_6D_POSE=true`,
`ARM_START_VISUAL_SERVO=true` and `ARM_START_BOX_SERVO_PREP=true` on `arm-action-servers-zenoh`.
Every key is required; the full list is in the header of the tree. `tool_side_joints` may be empty to
test the steps up to the rest pose. The tree does not move the base: the place pose and
`tool_side_joints` were taught with the rover 1 m back, so drive it there between `stop_after=14` and
`start_from=15`, or re-teach them. The box place pose is the `place_pose` key (taught 2026-11-20 for `robot_arm_tool0`).
Every parameter (screw servo, force engage, unscrew, grasp, place, taught poses) is a key of
`renee_behavior_tree/config/servo_grasp_place.yaml`, loaded by the runner (`BT_BLACKBOARD_FILE`); the meaning of
each key is in the header of `renee_behavior_tree/behavior_tree/servo_grasp_place.xml`. `servo_console.py` key `B`
sets `BT_BLACKBOARD_FILE` itself.

```bash
BT_FILE=servo_grasp_place.xml \
BT_BLACKBOARD_FILE=servo_grasp_place.yaml \
docker compose up bt-zenoh
```

Suction cup: `BT_FILE=grasp_suction_detected.xml` (no `gripper-zenoh`).
`localize-zenoh` only with `relocalize=true`.

```
bt-zenoh (grasp_detected_object.xml)
 1 CallTrigger /relocalize ───────────────► localize-zenoh (fresh robot_map)
 2 Detect6DPose /detect_6d_pose ──────────► arm-action-servers (detect_6d_pose_server)
       ├─ /capture_camera_frames ─────────► camera-server-zenoh ─► Jetson ZED
       ├─ TCP 127.0.0.1:7791 (rgb+depth) ─► vision-fp-pose (FoundationPose) ─► T_cam_obj
       └─ TF camera → robot_base_link ────► object pose + TF "<obj>_detected"
 3 OffsetPose (grasp_offset in the object frame)
 4 GraspAtPose:
       ToolPlacement (pre-grasp IK, tool_frame rg6_tcp) ─► /tool_placement
       ArmGoToJointState PTP ─────────────────────────► /moveit_arm_joint_motion_plan
       Control2FGripper open ─────────────────────────► /rg6_controller (gripper-zenoh)
       MoveL in (tip rg6_tool/tcp) ───────────────────► /moveit_arm_motion_plan
       Control2FGripper close ─► MoveL out ─► PTP safe
```

| Module | Input | Output |
|---|---|---|
| `vision-fp-pose` | RGB + depth over TCP, `fp_objects.yaml` (object CADs) | `T_cam_obj`, quality |
| `/detect_6d_pose` (`arm-action-servers`) | `object_name`, `num_samples`, `target_frame` | `PoseStamped` in `robot_base_link` (averaged, rejected on high spread); TF `<obj>_detected`; debug images in `data/detections/` |
| `camera-server-zenoh` | Capture goal | One RGB-D frame |
| `/tool_placement` | TCP pose, `tool_frame`, seed | `arm_solution` (no motion) |
| `gripper-zenoh` | `GripperCommand` (mm, N); Compute Box `GRIPPER_IP:502` | RG6 motion; `/rg6/joint_states` (fingers in the planning scene) |
| Suction `ControlSuctionGripper` | `io_real.yaml` | `/io_and_status_controller/set_io` DO0 (valve); reads DI4 (vacuum) |
| `localize-zenoh` | `/relocalize` | Refreshed `robot_map` |

The detection is in `robot_base_link`: independent of localization while the base is still. The arm
must be still and looking at the object while detecting.

## 3b. Screw detection (`/detect_screw`)

Bring up the base (for the arm TF) + the camera link (first time: `docker compose run --rm jetson-ssh-setup`), then:

```bash
docker compose --profile vision up -d vision-screw-pose-zenoh   # YOLO screw node, GPU
docker compose up screw-detection-action-server-zenoh           # also starts camera-server-zenoh, wrist-calibration-tf-zenoh
```

The vision image needs `rmw_zenoh_cpp` (in `renee_vision_modules/docker/Dockerfile` since `9f21fdd`). After
pulling, rebuild it with `docker compose --profile vision build vision-screw-pose`; the node's code is copied
into the image at build time, so a code change also needs a rebuild.

```
client (Python script | BT DetectScrew)
   │ /detect_screw {target_class: M6, num_samples: 5}
   ▼
screw-detection-action-server-zenoh, per sample:
   ├─ /capture_camera_frames ─────────► camera-server-zenoh ─► Jetson ZED
   ├─ /camera_frame/{rgb,depth}/... ──► vision-screw-pose-zenoh (YOLO + depth)
   │                                         │ /screw_pose/metadata_json (pose in wrist_camera_calibrated_optical_frame)
   ◄─────────────────────────────────────────┘
   └─ TF camera → robot_arm_base ─────► wrist-calibration-tf-zenoh (hand-eye) + ur-zenoh (arm)
   ▼
averaged PoseStamped in robot_arm_base (rejected if the samples spread > 5 mm RMS)
```

| Module | Input | Output |
|---|---|---|
| `screw-detection-action-server-zenoh` | `DetectScrew` goal (`target_class` M4/M5/M6 or empty, `target_track_id`, `num_samples`, `min_confidence`, `timeout_sec`); `screw_pose_action.yaml` | `pose` (in `robot_arm_base`), `class_name`, `track_id`, `confidence`, `position_std_m` |
| `vision-screw-pose-zenoh` | `/camera_frame/{rgb,depth}/image_raw`, `screw_detection/best.pt`, `zed2i_intrinsics.json` | `/screw_pose/metadata_json` |
| `camera-server-zenoh` | Capture goal (one frame per sample, ~5 s through the Jetson link) | One RGB-D frame |
| `wrist-calibration-tf-zenoh` | Saved calibration | TF `robot_arm_tool0 → wrist_camera_calibrated_optical_frame` |

Test from a shell on the Zenoh graph (`docker compose run --rm ros-terminal-zenoh`):

```bash
ros2 action send_goal --feedback /detect_screw renee_action_servers/action/DetectScrew \
  "{target_class: M6, num_samples: 5}"
```

A client outside the containers must use the same middleware: `RMW_IMPLEMENTATION=rmw_zenoh_cpp`,
`ROS_DOMAIN_ID=38`, `ZENOH_CONFIG_OVERRIDE='mode="client";connect/endpoints=["tcp/127.0.0.1:7447"]'`.
`screw-detection-action-server` and `vision-screw-pose` (no `-zenoh`) are the CycloneDDS, domain 0
variants and cannot see the Zenoh stack.

## 4. Mapping (Campetella scan)

The 2D SLAM map is not on the Zenoh stack (only `slam-real`, legacy ROS 1 rover). Here "mapping" is
the scan of the machine with the `mapping_real` profile.

```bash
docker compose up navigate-zenoh                        # router + clock + localize + Nav2
docker compose up ur-zenoh                              # base layer
docker compose up campetella-zenoh camera-server-zenoh wrist-calibration-tf-zenoh scan-markers-zenoh
SCAN_EXPERIMENT=mapping_real_v3 SCAN_RUN_ON_START=true docker compose up scan-generator-zenoh
BT_FILE=execute_scan_trajectory.xml \
BT_CAPTURE_SESSION_DIR=/renee/src/renee_sw/data/scan_sessions/<run> docker compose up bt-zenoh
```

```
rover scan/odom/tf ─► localize-zenoh ─► TF robot_map→robot_odom, /map
campetella-zenoh ─► CAD + TF robot_map→campetella_base_link
                                   ▼
scan-generator-zenoh (mapping_real_v3)
   candidates → visibility → set cover → ordering
   validates each pose with /camera_placement (use_base_pose) ─► arm-action-servers
   ─► trajectory.yaml + /scan_trajectory (latched) ─► scan-markers (RViz), viewer :8091
                                   ▼
bt-zenoh (execute_scan_trajectory.xml), per pose:
   ArmGoToJointState stow ─────────► /moveit_arm_joint_motion_plan
   NavigateToPose (3 retries) ─────► navigate-zenoh ─► /robot/move_base/cmd_vel ─► rover
   CameraPlacement lock_current_base ► /camera_placement ─► arm_solution
   ArmGoToJointState PTP ──────────► /moveit_arm_joint_motion_plan
   VerifyCameraPose (2 cm, 2°) ────► TF
   in parallel:
     CaptureRgbdFrame ×3 ──────────► /capture_camera_frames ─► saved in the session
     RecordRobotState 5 s ─────────► /record_robot_state ─► <session>/vogui/<pose>/
                                   ▼
data/scan_sessions/<run>/  ─► (offline) renee_perception: point cloud / TSDF
```

| Module | Input | Output |
|---|---|---|
| `localize-zenoh` | Rover scans, odom, TF; `maps/real_robot_environment_v4` | TF `robot_map → robot_odom`, `/map`, `/relocalize`, `/relocalize_global` |
| `navigate-zenoh` | `/map`, TF, `NavigateToPose` | `cmd_vel` through the collision monitor |
| `campetella-zenoh` | `CAMPETELLA_X/Y/Z/YAW` | `/campetella_robot_description`, TF to `campetella_base_link` |
| `scan-generator-zenoh` | `SCAN_EXPERIMENT` YAML, Campetella model, `/camera_placement` | `config/trajectories/<date>/<run>/` (`trajectory.yaml`, `coverage.npz`, `machine.glb`, `experiment.yaml`), `/scan_trajectory`, `/generate_trajectory`, viewer :8091 |
| `scan-markers-zenoh` | `/scan_trajectory` | `/scan_trajectory/markers` |
| `bt-zenoh` | `/scan_trajectory` or `BT_SCAN_TRAJECTORY_FILE`, `BT_CAPTURE_SESSION_DIR` | Session: `rgb/`, `depth_mm/`, `depth_raw_16/`, `intrinsics/`, `frames.jsonl` (frame + camera pose), `session.json`, `vogui/<pose>/` (odom, IMU, TF, joints) |
| `arm-action-servers-zenoh` | Placement, motion, record goals | IK solutions, motions, recordings |
| `camera-server-zenoh` (+ `wrist-calibration-tf`) | Capture goals | RGB-D frames with the camera pose |

A failing pose is skipped; the run ends when the queue is empty.

## 5. Approach a frame with any tool (`approach_frame.xml`)

Bring up the base (+ `localize-zenoh` for a `robot_map` target). TF chain: [tf_frames.md](tf_frames.md).

Given a TF frame, it puts the TCP of the tool on the arm in front of it:

1. Validates the pre-approach pose and the final pose with `/tool_placement` (IK, collisions,
   joint limits) before any motion.
2. **Align:** PTP to the pre-approach pose, TCP orientation = target frame orientation, at
   `standoff + approach` m back along the target's -z.
3. **Approach:** straight line (Pilz LIN) to the final pose, `standoff` m before the target.
4. Optional: straight line back to the pre-approach pose (`--retreat`).

The target frame's +z must point in the direction the TCP moves. The frame must exist in TF:
already published, or a static frame through `BT_STATIC_FRAMES_CONFIG`.

Run it with the script in the repository root. It checks on `/robot/tools/state` that the tool is
on the arm, picks the tool's TCP frames and launches `bt-zenoh` with `run --no-deps`:

```bash
./approach_frame.sh <tool> <target_frame> [standoff_m=0.02] [approach_m=0.10] [speed=0.05] [options]

./approach_frame.sh rg6_tool grasp_target                     # 2 cm before the frame, approach 10 cm
./approach_frame.sh suction_cup grasp_target 0.0 0.08 0.03 --retreat
./approach_frame.sh pointer_tester my_frame 0.01 --roll 180   # tool rolled 180 deg (wrist 3 limits)
BT_STATIC_FRAMES_CONFIG=grasp_target_air.yaml ./approach_frame.sh rg6_tool grasp_target
./approach_frame.sh --help
```

| Tool | TCP TF (IK) | MoveIt TCP (LIN) |
|---|---|---|
| `rg6_tool` | `rg6_tcp` | `rg6_tool/tcp` |
| `suction_cup` | `suction_cup_tcp` | `suction_cup/tcp` |
| `pointer_tester` | `pointer_tester_tcp` | `pointer_tester/tcp` |
| `disc_2` | `disc_2_tcp` | `disc_2/tcp` |
| `none` | `robot_arm_tool0` | default link |

Options: `--retreat`, `--elbow-down` (allow elbow-down IK families, e.g. on the robot's left),
`--roll <deg>` (extra TCP rotation about the target z), `--no-tool-check`. Exit code 0 SUCCESS,
1 FAILURE, 2 bad arguments.

A standoff of 0 into an object that is in the planning scene fails the LIN planning (collision).

## 6. Service matrix

● = required, ○ = optional

| Service | Frames | Tool change | Grasping | Screw | Mapping | Pointer |
|---|:-:|:-:|:-:|:-:|:-:|:-:|
| `zenoh-router`, `rover-clock-sync` | ● | ● | ● | ● | ● | ● |
| `ur-zenoh`, `tool-scene-zenoh`, `arm-action-servers-zenoh` | ○ | ● | ● (+ `DETECT_6D_POSE`) | ● (arm TF) | ● | ● |
| `jetson-*` + `camera-server-zenoh` | ● | | ● | ● | ● | |
| `wrist-calibration-tf-zenoh` | ○ | | ○ | ● | ● | |
| `gripper-zenoh` | | ○ | ● (RG6) | | | |
| `vision-fp-pose` | | | ● | | | |
| `screw-detection-action-server-zenoh`, `vision-screw-pose-zenoh` | | | | ● | | |
| `localize-zenoh` | | | ○ (relocalize) | | ● | ○ (`robot_map` target) |
| `navigate-zenoh` | | | | | ● | |
| `campetella-zenoh`, `scan-generator-zenoh`, `scan-markers-zenoh` | | | | | ● (markers ○) | |
| `bt-zenoh` | | ● `tool_exchange.xml` | ● `grasp_*.xml` | ○ `detect_screw.xml` | ● `execute_scan_trajectory.xml` | ● `approach_frame.xml` |
| `tool-console-zenoh` | | ○ | | | | |

## 7. Dependency questions

**What does `bt-zenoh` depend on?**

| Dependency | Condition |
|---|---|
| `ur-zenoh` | healthy (`/robot/move_action`) |
| `navigate-zenoh` | healthy (`/robot/bt_navigator`) |
| `arm-action-servers-zenoh` | healthy (4 motion/placement actions) |
| `tool-scene-zenoh` | started |

Transitively, `docker compose up bt-zenoh` starts 8 services (router, clock sync, localize, Nav2,
UR, tool scene, arm action servers, BT). It does not start the camera, Campetella, generator,
gripper, FoundationPose or wrist calibration TF. `docker compose run --rm --no-deps bt-zenoh`
starts nothing else (used by `tool_exchange.sh`).

**Does starting `tool-scene-zenoh` start `bt-zenoh`?** No. `depends_on` is one-way: starting a
service starts its dependencies, never its dependents. `docker compose up ur-zenoh` starts
`tool-scene-zenoh` and `arm-action-servers-zenoh`, but not `bt-zenoh`. A plain `docker compose up`
without service names starts everything outside a profile, including `bt-zenoh`: always name services.

**Does `campetella-zenoh` depend on `navigate-zenoh` or `localize-zenoh`?** No, only on
`zenoh-router`. It publishes a fixed `robot_map → campetella_base_link`. Without `localize-zenoh` the
machine is in `robot_map` but the robot is not connected to it (RViz, `lock_current_base` and the BT
cannot relate them). The generator can still plan, since it validates with `use_base_pose`. The default
pose is fitted to map `real_robot_environment_v4`.
