# RENEE software: processes and module integration

Index of the RENEE stack: which processes exist, what each one consumes and produces, and how
they chain into a mission. Each process gets its own page in `docs/processes/`, written one at a
time with the [template](#per-process-page-template) below.

Real robot over Zenoh (ROS 2 rover): see [zenoh/README.md](zenoh/README.md).

Related: [README.md](../README.md) (clone, build, simulation), [cell_bringups/HOW_TO_USE.md](../cell_bringups/HOW_TO_USE.md)
(real cell network and services).

> Status: overview only. Inputs and outputs here come from the compose services, entrypoint headers,
> action definitions and behavior trees. Each process page verifies them against the code.

## 1. Layers

| Layer | What it does | Packages / services |
|---|---|---|
| L0 Platform | Build, network, middleware, clocks | `builder`, `.env`, `cell_bringups/setup_router_network.sh`, `zenoh-router`, `rover-clock-sync`, `bridge-real` (legacy ROS 1 rover) |
| L1 Base | Map, localize and drive the rover | `slam-real`, `localize-*`, `navigate-*`, `renee_rbvogui_navigation` |
| L2 Arm | Plan and execute arm motion, place the camera | `ur-real` / `ur-zenoh`, `arm-action-servers(-zenoh)`, `renee_action_servers` |
| L3 Sensing | Wrist camera, calibration, capture, reconstruction, detection | `wrist-calibration*`, `camera-server(-zenoh)`, Jetson `camera_link_service`, `renee_perception`, `renee_vision_modules` |
| L4 World model | Machine and station references in `robot_map`, digital twin | `campetella-zenoh`, `docking-station-zenoh`, `twin-zenoh` (`renee_twin`), `dot-zenoh` (`renee_dot`, operator interface), `campetella_sim` |
| L5 Planning | Scan and cleaning trajectories | `scan-generator-zenoh`, `renee_trajectory_generation`, `scan-markers-zenoh`, scan viewer |
| L6 Tools | Tool attach/detach state, gripper | `tool-scene-zenoh`, `tool-console-zenoh`, `gripper-zenoh` |
| L7 Mission | Orchestrate everything | `bt` / `bt-zenoh`, `renee_behavior_tree` (trees, GUI, RViz panel) |

Simulation replaces L0–L1 hardware with `world-sim`, `spawn-robot-sim`, `slam-sim`, `localize-sim`,
`navigate-sim` and `moveit`; the layers above keep the same interfaces.

## 2. Data flow

```mermaid
flowchart LR
  subgraph BASE["Base"]
    SLAM["P1 Mapping"] -->|"maps: yaml, pgm, posegraph"| LOC["P2 Localization"]
    LOC -->|"TF robot_map to robot_odom, map topic"| NAV["P3 Navigation"]
  end
  subgraph ARMS["Arm"]
    ARM["P4 Arm motion<br/>move_group + action servers"]
    CP["P5 Camera placement<br/>camera_placement action"]
    CP --> ARM
  end
  CAL["P6 Wrist calibration"] -->|"hand-eye TF"| CAP["P10 Camera capture<br/>ZED on Jetson"]
  WM["P7 World model<br/>Campetella, dock"] -->|"TF robot_map to campetella_base_link<br/>campetella_robot_description"| GEN["P8 Trajectory generation<br/>generate_trajectory action"]
  LOC --> WM
  GEN -->|"trajectory.yaml<br/>scan_trajectory latched"| EXE["P9 Scan execution BT"]
  CP -.->|"validates poses"| GEN
  EXE -->|"NavigateToPose"| NAV
  EXE -->|"CameraPlacement, MoveJ, MoveL"| CP
  EXE -->|"capture_camera_frames"| CAP
  EXE -->|"record_robot_state"| REC["Robot state recording"]
  CAP -->|"RGB-D + camera pose"| SES[("data/scan_sessions")]
  REC --> SES
  SES --> REC3D["P11 Reconstruction<br/>renee_perception"]
  REC3D -->|"point cloud, TSDF"| GEN
  CAP --> DET["P12 Detection<br/>screw, 6D pose"]
  DET -->|"object pose"| TOOL["P13 Tool exchange and grasp"]
  TOOL --> ARM
  GEN -->|"cleaning passes"| CLEAN["P14 Cleaning execution"]
  CLEAN --> NAV
  CLEAN --> CP
```

The loop `P9 → P11 → P8` is the sensor-based path: a first scan (mapping profile) builds a TSDF
of the real machine, and the next plan uses it instead of (or with) the CAD.

## 3. Process catalog

| # | Process | Start (real / sim) | Main inputs | Main outputs | Consumed by |
|---|---|---|---|---|---|
| P0 | Platform bring-up | `setup_router_network.sh`, `zenoh-router`, `rover-clock-sync`, `builder` | `.env`, network | Routes, `UR_REVERSE_IP`, Zenoh domain 38, synced clock, `install/` | All |
| P1 | Mapping | `slam-real` / `slam-sim` | `/scan`, odom, TF | `maps/<name>.{yaml,pgm,posegraph,data}` | P2 |
| P2 | Localization | `localize-zenoh`, `localize-real` / `localize-sim` | Saved map + posegraph, scans | TF `robot_map→robot_odom`, `/map`, `/relocalize`, `/relocalize_global` | P3, P7, all `robot_map` users |
| P3 | Navigation | `navigate-zenoh`, `navigate-real` / `navigate-sim` | `/map`, TF, `NavigateToPose` goal | `cmd_vel`, collision monitor | P9, P14 |
| P4 | Arm motion | `ur-zenoh`/`ur-real` + `arm-action-servers(-zenoh)` / `moveit` | `ArmMotionPlan`, `ArmJointMotionPlan` goals | Executed trajectories, joint states | P5, P9, P13, P14 |
| P5 | Camera placement | `arm-action-servers(-zenoh)` | `CameraPlacement` (camera pose, seeds, lock base) | Arm joint solution, optional base pose | P8 (validation), P9, P14 |
| P6 | Wrist camera calibration | `wrist-calibration(-zenoh)`, `wrist-calibration-tf(-zenoh)` | ArUco board views, arm poses | Hand-eye TF, `wrist_camera_calibration/saved/` | P10, P12 |
| P7 | World model | `campetella-zenoh`, `docking-station-zenoh` / `world-sim` | Pose env vars (`CAMPETELLA_*`, `DOCK_*`) | Robot descriptions, TF to `campetella_base_link`, `docking_station_link` | P8, RViz, viewer |
| P8 | Trajectory generation | `scan-generator-zenoh` | Experiment/profile YAML, machine CAD or TSDF | `config/trajectories/<date>/<run>/trajectory.yaml` (+ coverage, glb), `/scan_trajectory` | P9, P14, `scan-markers-zenoh`, viewer |
| P9 | Scan execution | `bt-zenoh` with `execute_scan_trajectory.xml` | Trajectory YAML / `/scan_trajectory` | Capture session dir (`data/scan_sessions/`) | P11 |
| P10 | Camera capture | `camera-server(-zenoh)`, Jetson `camera_link_service` | `CaptureCameraFrames` goal | RGB-D frames stamped with camera pose | P9, P11, P12 |
| P11 | Reconstruction | `renee_perception` tools (offline) | Capture session | Point cloud / TSDF | P8 (sensor surface), analysis |
| P12 | Detection | `renee_vision_modules` (`vision` profile), action servers | Frames, `DetectScrew`, `Detect6DPose` goals | Screw poses, object 6D pose | P13, P7 (machine pose fit) |
| P13 | Tool exchange and grasp | `tool-scene-zenoh`, `tool-console-zenoh`, `gripper-zenoh`, BT `tool_exchange*.xml`, `grasp_*.xml` | Tool configs, `ToolPlacement`, `SetToolArm`, gripper commands | Attached tool state, planning scene, TFs | P14 |
| P14 | Cleaning execution | `bt-zenoh` with `campetella_cleaning_real.xml` | Cleaning passes (`GenerateCleaningPasses`) | Executed passes | — |
| P15 | Mission control | `renee_bt_node`, `renee_bt_gui.py`, RViz panel | BT XML, blackboard params | Calls to every action above | — |

## 4. Interface catalog

| Interface | Type | Server (process) | Main clients |
|---|---|---|---|
| `/moveit_arm_motion_plan` | `renee_action_servers/ArmMotionPlan` | P4 | BT `ArmGoToPose`, `MoveL` |
| `/moveit_arm_joint_motion_plan` | `renee_action_servers/ArmJointMotionPlan` | P4 | BT `ArmGoToJointState`, `MoveJ` |
| `/camera_placement` | `renee_action_servers/CameraPlacement` | P5 | BT `CameraPlacement`, P8 |
| `/capture_camera_frames` | `renee_action_servers/CaptureCameraFrames` | P10 | BT `CaptureRgbdFrame`, P6 |
| `/record_robot_state` | `renee_action_servers/RecordRobotState` | P4 container | BT `RecordRobotState` |
| Detect screw / 6D pose | `DetectScrew`, `Detect6DPose` | P12 | BT `DetectScrew`, `Detect6DPose` |
| Tool placement | `ToolPlacement`, `SetToolArm` | P13 | BT tool nodes |
| `/robot/{attach,detach,can_attach,can_detach}_tool/<tool>` | services | P13 (`tool-scene-zenoh`) | BT, tool console |
| `/rg6_controller` | `GripperCommand` | P13 (`gripper-zenoh`) | BT `Control2FGripper` |
| `/generate_trajectory` | `GenerateTrajectory` | P8 | BT `GenerateTrajectory` |
| `/generate_scan_poses` | `GenerateScanPoses` | P8 | legacy / direct use |
| `GenerateCleaningPasses`, `HqpMoveCamera`, `NextScanPose` | action / action / srv | P8 | to verify |
| `/scan_trajectory` | `CameraTrajectory` (latched) | P8 | P9, scan markers, viewer |
| `NavigateToPose` | Nav2 action | P3 | BT `NavigateToPose` |
| `GrabFrame` | `wrist_camera_calibration_interfaces` | P6 | calibration |

Key TF frames: `robot_map` (map) → `robot_odom` (P2) → rover base → arm →
`robot_arm_rgbd_camera_left_camera_optical_frame` / `wrist_camera_calibrated_optical_frame` (P6);
`robot_map` → `campetella_base_link` (P7) and `docking_station_link` (P7).

## 5. Documentation order

One page per turn, following the mission:

1. [ ] P0 Platform bring-up
2. [ ] P1–P2 Mapping and localization
3. [ ] P3 Navigation
4. [ ] P4–P5 Arm motion and camera placement
5. [ ] P6 Wrist camera calibration
6. [ ] P10 Camera capture
7. [ ] P7 World model
8. [ ] P8 Trajectory generation
9. [ ] P9 Scan execution
10. [ ] P11 Reconstruction
11. [ ] P12 Detection
12. [ ] P13 Tool exchange and grasp
13. [ ] P14 Cleaning execution
14. [ ] P15 Mission control (BT nodes reference)

## Per-process page template

File: `docs/processes/Pxx_<name>.md`

```markdown
# Pxx <Process name>

## Purpose
One paragraph: what problem it solves and when it runs.

## Start
Compose services (real / zenoh / sim), required env vars, dependencies (which services must be up).

## Inputs
| Input | Type (topic / action / file / TF / param) | Producer | Notes (frame, units) |

## Outputs
| Output | Type | Consumers | Notes (frame, units, location on disk) |

## Step by step
1. ... (what happens internally, in order, with file:line references)

## Configuration
Files and parameters that change behavior; sim vs real differences.

## Health checks
How to verify it is working (topics, TF, logs).

## Failure modes
Known problems, symptoms, fixes.

## Code map
Key files.
```
