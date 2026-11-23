# TF frame chain (Zenoh stack)

The whole system is one TF tree rooted at `robot_map`. Each service publishes one piece; each
process reads a path through it.

> Source: a real recording (`data/scan_sessions/mapping_real_v4_20261027_1534/vogui/*/csv/tf_static.yaml`)
> for the robot and machine frames; `renee_action_servers/renee_tool_scene/tool_frames.py` for the
> tool frames (they changed after that recording).

## 1. The tree (simplified)

```
robot_map                                   ← the world (saved map)
├── campetella_base_link                    [campetella-zenoh, fixed]
│     └── transversal9_link, vertical3_link, …   (machine parts)
├── docking_station_link                    [docking-station-zenoh, fixed]
├── pointer_target / grasp_target           [bt-zenoh static frames YAML, optional]
└── robot_odom                              [localize-zenoh]  ← corrects drift
      └── robot_base_footprint              [rover odometry]  ← rover moving
            └── robot_base_link             [rover model, fixed]
                  ├── front/rear laser, imu, front/rear cameras
                  └── robot_chassis_link
                        ├── robot_tc_rack_base               (tool rack)
                        │     └── robot_tc_clamp_1 … 4
                        │           └── <tool> (when PARKED)       [tool-scene-zenoh]
                        └── robot_arm_base_link              (UR mount)
                              └── shoulder → … → wrist_3     [ur-zenoh, /joint_states] ← arm moving
                                    └── robot_arm_flange
                                          ├── robot_arm_tool0
                                          │     └── wrist_camera_calibrated_optical_frame  [wrist-calibration-tf-zenoh]
                                          └── robot_arm_rgbd_camera_bracket_link
                                                ├── robot_arm_rgbd_camera_left_camera_optical_frame  (ZED, nominal)
                                                └── robot_arm_tc_robot_side        (tool changer, arm side)
                                                      └── <tool> (when ON ARM)  [tool-scene-zenoh]
                                                            └── pointer_tester_tcp / rg6_tcp / suction_cup_tcp
```

Tool frames: `tool-scene-zenoh` places each tool's cam lock frame on its clamp (parked) or on
`robot_arm_tc_robot_side` + 0.031 m (on the arm), and publishes `<tool>_tcp` and the model root
frame relative to it.

## 2. Only four links move

| Link | Publisher | Changes when |
|---|---|---|
| `robot_map → robot_odom` | `localize-zenoh` (slam_toolbox) | Localization corrects drift, `/relocalize` |
| `robot_odom → robot_base_footprint` | Rover odometry | The rover drives |
| Arm joints (`shoulder` … `wrist_3`) | `ur-zenoh` (`/joint_states`) | The arm moves |
| Parent of each tool (clamp ↔ `tc_robot_side`) | `tool-scene-zenoh` | A tool is attached or detached |

Everything else is fixed: robot model, Campetella, target frames, camera calibration.

## 3. One owner per frame

| Frame | Only owner | Consequence |
|---|---|---|
| `robot_map → robot_odom` | `localize-zenoh` | It stops the rover's own localization; `ur-zenoh` needs `UR_STATIC_MAP_TF=false` |
| `robot_map → campetella_base_link` | `campetella-zenoh` | Default pose fitted to map `real_robot_environment_v4`; another map needs new `CAMPETELLA_X/Y/Z/YAW` |
| Tool frames | `tool-scene-zenoh` | `ur-zenoh` needs `UR_END_EFFECTOR=none` |

## 4. Path used by each process

**Camera frames**
```
camera optical frame → … → tool0 → arm → robot_base_link → robot_odom → robot_map
```
Each image is stamped with the camera frame, so its pose in `robot_map` is known at capture time.
`CAMERA_FRAME=wrist_camera_calibrated_optical_frame` uses the hand-eye calibration; the default is
the nominal ZED frame.

**Tool changing**
```
robot_tc_clamp_N ↔ robot_arm_tc_robot_side
```
Both hang from `robot_chassis_link`: no `robot_map`, no localization needed.

**Grasping**
```
detect: object → camera optical frame → … → robot_base_link   (result stored here)
grasp:  rg6_tcp → tc_robot_side → … → robot_base_link        must match that pose
```
Independent of localization while the rover does not move.

**Mapping (scan)**
```
planned camera pose (robot_map), generated relative to campetella_base_link
executed: robot_map → robot_odom → base (NavigateToPose) → arm (CameraPlacement) → camera optical frame
check:    VerifyCameraPose, actual camera TF vs planned pose (2 cm, 2°)
```
Uses the whole chain: localization error shows up directly as camera position error.

**Pointer to target**
```
pointer_target (parent robot_base_link or robot_map)
pointer_tester_tcp → tc_robot_side → bracket → flange → … → robot_base_link
```
See [workflows.md, section 5](workflows.md#5-approach-a-frame-with-any-tool-approach_framexml).

## 5. Rule of thumb

- **Target in `robot_base_link`**: robot chain only. No localization needed; the base must stay still.
- **Target in `robot_map`** (Campetella, scan poses, map targets): needs `localize-zenoh`; its error
  adds directly to the TCP or camera error.
