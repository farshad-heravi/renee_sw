# Demo launch: full real cell (ROS 2 rover over Zenoh)

Step-by-step bring-up of the whole cell for the demo: rover, UR arm, tools and RG6, wrist camera,
screw detection, FoundationPose 6D pose, digital twin and Renato. Every step ends with a check; don't go
on until it passes.

Details per module: [`docs/zenoh/workflows.md`](docs/zenoh/workflows.md),
dependency graph and process catalog: [`docs/zenoh/README.md`](docs/zenoh/README.md).

> **Not yet validated end to end on the cell.** The demo BT (one tree for the whole sequence) doesn't
> exist yet; the map is going to be redone (docking station = map origin). See `TODO.md`.

## Machines

```
Internet ── TP-Link 192.168.10.1 ─┬─ demo PC        192.168.10.x   (cable, enp0s31f6 or VOGUI_UPLINK_IFACE)
                                  ├─ GPU workstation 192.168.10.103 (FoundationPose, TCP 7791)
                                  ├─ UR15           192.168.10.10  (External Control URCap)
                                  └─ wifi ── Teltonika 192.168.10.2
                                               └─ rover LAN 192.168.0.0/24: rover PC .200 (Zenoh router :7447)
                                                    └─ Jetson 192.168.1.60 (ZED), RG6 Compute Box 192.168.1.103
                                                       (both reached through the rover: ssh jump / tunnel)
```

| Machine | Runs |
|---|---|
| Demo PC (NVIDIA GPU) | every `*-zenoh` service (twin included), `vision-screw-pose-zenoh` (YOLO, GPU), RViz |
| GPU workstation | `vision-fp-pose` (FoundationPose); Renato (`zenoh-router`, `dot-zenoh`, Ollama), see Phase 9. Env: `.env_ws` |
| Rover PC | its own ROS 2 (Zenoh, domain 38): drivers, lasers, odometry, its router |
| Jetson | `camera_link_service` (ZED → TCP), started by `jetson-code-sync` |

**Alternative: rover over direct Wi-Fi** (no Teltonika in the path). The demo PC's Wi-Fi joins the rover PC
hotspot (`SHRP0-250211AB_5G`, DHCP in `192.168.0.0/24`, rover PC still `.200`); the ethernet stays on the
TP-Link for the UR and the internet. The Jetson/ZED stream goes over that Wi-Fi through the rover (ssh jump).
Use `setup_rover_wifi_network.sh` in Phase 1 instead of `setup_router_network.sh`.

```
Internet ── TP-Link 192.168.10.1 ── demo PC (cable: default route) ── UR15 192.168.10.10
demo PC Wi-Fi ── rover PC hotspot ── rover PC 192.168.0.200 (Zenoh :7447) ── Jetson 192.168.1.60
```

The demo PC must **not** be on another network in `192.168.1.0/24` (e.g. a home Wi-Fi): it overlaps the
Jetson / gripper subnet behind the rover.

## Web admin page (optional)

Phases 3–10 can also be started, stopped and watched from a page on the demo PC:

```bash
python3 cell_bringups/cell_admin/server.py      # http://127.0.0.1:8099
```

Per service: state and health badge, start / stop / restart, live logs. Per phase: start / stop all.
Header: TCP checks of the rover Zenoh router (`VOGUI_IP:7447`), the UR (`UR_ROBOT_IP:29999`) and
FoundationPose (`FP_POSE_HOST:FP_POSE_PORT`), from `.env`. The BT card takes env overrides
(`BT_FILE=...`, `BT_BLACKBOARD=...`) and refuses to start `bt-zenoh` while `tool-console-zenoh` runs.
It runs `docker compose` on the host with your user and has **no authentication**: keep the default
`127.0.0.1` bind (or use an ssh tunnel) rather than `--host 0.0.0.0`.

---

## Phase 0: one-time preparation (both PCs)

```bash
git clone --recursive <renee_sw> && cd renee_sw            # or: git pull && git submodule update --init --recursive
cp .env.example .env                                       # then edit, see below
docker compose build                                        # renee-zenoh:jazzy + sim image
docker compose --profile vision build vision-screw-pose     # demo PC: screw detection image (has rmw_zenoh)
docker compose --profile vision-fp build vision-fp-pose     # GPU workstation: FoundationPose image
docker compose run --rm builder                             # colcon build into /renee/install
docker compose run --rm jetson-ssh-setup                    # demo PC: ssh key for rover PC + Jetson
```

After a submodule update, if the builder fails with `can't copy '/renee/build/<pkg>/...'`, delete that
package's stale symlink-install output (`rm -rf build/<pkg> install/<pkg>` in the workspace) and rerun.

### `.env` on the demo PC

```bash
UR_ROBOT_IP=192.168.10.10
UR_REVERSE_IP=<demo PC wired IP>      # setup_router_network.sh rewrites it (see TODO.md: it writes cell_bringups/.env)
VOGUI_IP=192.168.0.200
VOGUI_PASSWORD=...                    # rover clock sync + gripper tunnel
VOGUI_UPLINK_IFACE=<wired iface>      # if not enp0s31f6
REAL_MAP=<new map>                    # maps/<name>.{yaml,pgm,posegraph,data}
DOCK_X=... DOCK_Y=... DOCK_YAW=...    # docking station in robot_map (~0 once it is the map origin)
CAMPETELLA_X=... CAMPETELLA_Y=... CAMPETELLA_Z=... CAMPETELLA_YAW=...   # machine pose on the new map
UR_STATIC_MAP_TF=false                # ur-zenoh default; rover + localize-zenoh own robot_map
UR_END_EFFECTOR=none                  # tools come from tool-scene-zenoh
ARM_REQUIRE_CONFIRMATION=true         # every arm motion waits for /arm_motion_confirm
GRIPPER_TUNNEL=true                   # RG6 Compute Box through the rover
ARM_START_DETECT_6D_POSE=true
FP_POSE_HOST=192.168.10.103
```

### `.env` on the GPU workstation

```bash
FP_POSE_BIND=192.168.10.103           # listen on the cell LAN (no auth: not 0.0.0.0)
```

Plus `renee_vision_modules/local/models/fp_objects.yaml` listing the demo objects (from
`workspace/python/fp_auto/fp_objects.example.yaml`) and the FoundationPose weights in `local/models/`.

---

## Phase 1: network (every session, demo PC)

```bash
./cell_bringups/setup_router_network.sh     # route 192.168.0.0/24 via the Teltonika, ping/TCP checks
```

**Check:** it ends with `All good.` (TP-Link, Teltonika, rover, UR, internet).

Rover over direct Wi-Fi (join the hotspot first, cable on the TP-Link):

```bash
./cell_bringups/setup_rover_wifi_network.sh # Wi-Fi never default, no Teltonika route, .env IPs/iface, checks
```

**Check:** it ends with `All good.` (TP-Link, rover + Zenoh 7447, UR, internet, Jetson ssh via the rover).
`VOGUI_UPLINK_IFACE` is set to the Wi-Fi interface so the `/tf` egress cap applies to the rover link.

## Phase 2: FoundationPose (GPU workstation)

```bash
docker compose --profile vision-fp up -d vision-fp-pose
docker compose logs -f vision-fp-pose       # wait until the objects are loaded
```

**Check (from the demo PC):**

```bash
timeout 3 bash -c '</dev/tcp/192.168.10.103/7791' && echo "FP up"
```

## Phase 3: rover (router, clock, localization, Nav2)

Put the rover at the docking station (map origin) before starting localization.

```bash
docker compose up -d navigate-zenoh         # pulls zenoh-router, rover-clock-sync, localize-zenoh
```

**Check:** `docker compose ps` shows `zenoh-router`, `localize-zenoh`, `navigate-zenoh` **healthy**;
in RViz the laser scan overlaps the map. If not: `/relocalize` (or `/relocalize_global`).

## Phase 4: world references (machine + docking station)

```bash
docker compose up -d campetella-zenoh docking-station-zenoh
```

**Check:** in RViz the Campetella model sits on the real machine in the scan; the docking station model
sits where the rover docks. If they're off, fix `CAMPETELLA_*` / `DOCK_*` in `.env` (never elsewhere) and
restart these two.

## Phase 5: arm, tool scene, arm action servers

On the pendant: **Remote control** (headless, `UR_HEADLESS_MODE=true` in `.env`): the driver sends the
control program itself. With `UR_HEADLESS_MODE=false`: load and **run the External Control program**
(host = `UR_REVERSE_IP`) instead.

```bash
docker compose up -d ur-zenoh               # + tool-scene-zenoh + arm-action-servers-zenoh
docker compose logs arm-action-servers-zenoh | grep FoundationPose
```

**Check:** `ur-zenoh` and `arm-action-servers-zenoh` **healthy**; the log says
`FoundationPose reachable at 192.168.10.103:7791` (an `ERROR: ... NOT reachable` line means go back to
phase 2); the arm in RViz hangs from the rover at its localized pose; `/robot/tools/state` matches what
is physically on the arm and in the clamps (`tool_scene_real.yaml` initial state).

**Pendant Local -> Remote (headless only).** Switching the pendant to Local (e.g. to jog the arm) stops or
pauses the control program. Switch back to Remote and wait ~5 s; nothing else to do: `ur_program_keeper`
(started by `ur_real_entrypoint.sh` inside `ur-zenoh`) resends the program and the trajectory controller
comes back. It only acts in Remote with the arm powered and safety NORMAL: clear an E-stop / protective
stop on the pendant first, then it recovers on its own. Disable it with `UR_PROGRAM_KEEPER=false` in `.env`
(then press Play / restart `ur-zenoh` yourself). Check:

```bash
docker compose logs ur-zenoh | grep ur_program_keeper   # "... -> resending it", "robot program resent"
```

A motion that was running when you switched is not retried: send it again. With the speed slider at 0%
in Remote it reads as "paused" and resends every 15 s (harmless, noisy). It relies on two patches in our
`Universal_Robots_ROS2_Driver` fork (`jazzy-devel`): a stock upstream driver can't resend after the
switch (C210A0, read-only socket).

## Phase 6: gripper

```bash
docker compose up -d gripper-zenoh          # ssh tunnel via the rover to 192.168.1.103:502
```

**Check:** `gripper-zenoh` **healthy** (action `/rg6_controller`).

## Phase 7: wrist camera + hand-eye

```bash
docker compose up -d camera-server-zenoh wrist-calibration-tf-zenoh   # + jetson-code-sync / jetson-camera-tunnel
```

**Check:** `camera-server-zenoh` **healthy** (action `/capture_camera_frames`); TF
`robot_arm_tool0 → wrist_camera_calibrated_optical_frame` exists.

## Phase 8: screw detection

```bash
docker compose --profile vision up -d vision-screw-pose-zenoh        # YOLO node, GPU
docker compose up -d screw-detection-action-server-zenoh
```

**Check:** `screw-detection-action-server-zenoh` **healthy** (action `/detect_screw`). Optional test with
the camera looking at a screw:

```bash
docker compose run --rm ros-terminal-zenoh
ros2 action send_goal --feedback /detect_screw renee_action_servers/action/DetectScrew "{target_class: M6, num_samples: 5}"
```

## Phase 9: digital twin + Renato

The twin runs on the **demo PC**; Renato (page + LLM) on the **GPU workstation**, opened from the demo PC's browser.

**Demo PC:**

```bash
docker compose up -d twin-zenoh
```

**Workstation** (once: `cp .env_ws .env`, see [`.env_ws`](.env_ws); Ollama >= 0.40.17 with
`ollama pull qwen3-vl:4b-instruct`, the model in `renee_dot/config/dot.json`):

```bash
docker compose up -d zenoh-router               # linked to the demo PC's router (VOGUI_ZENOH_ENDPOINT)
docker compose up -d --no-deps dot-zenoh        # not twin-zenoh: the demo PC's twin is the only one
```

**Check:**
- `twin-zenoh` **healthy** on the demo PC (`/renee_twin/state`).
- `docker compose logs dot-zenoh` on the workstation names the model `qwen3-vl:4b-instruct at
  http://127.0.0.1:11434/v1`, not "rules only".
- `http://192.168.10.103:8765` opens on the demo PC, the 3-D twin included (meshcat on
  `192.168.10.103:7000`; the page rewrites meshcat's `127.0.0.1` URL to the host it was loaded from).

Notes:
- The workstation has no route to the rover LAN: its router talks to the demo PC's router
  (`tcp/192.168.10.102:7447`). If the demo PC's IP changes, update `VOGUI_ZENOH_ENDPOINT` there.
- The workstation's `zenoh-router` shows **unhealthy**: its healthcheck looks for rover odom, which it doesn't
  see through two routers. Expected, hence `--no-deps` (`dot-zenoh` waits for a healthy twin otherwise) and
  `ZENOH_WATCHDOG=false` (the watchdog would restart the router every ~40 s).
- Never start `twin-zenoh` on both PCs: two twins publish `/renee_twin/state`.
- If the workstation runs a firewall: `sudo ufw allow from 192.168.10.0/24 to any port 8765,7000 proto tcp`.
- The page has no login: anyone on `192.168.10.0/24` can open it and press Confirm. Confirm only writes
  `/renee_dot/operator_report` and `/renee_dot/branch_choice` and never commands the robot.
- Without the workstation, `docker compose up -d dot-zenoh` on the demo PC runs it all there
  (`http://127.0.0.1:8765`, rules only unless an Ollama model is on the demo PC).

## Phase 10: run the demo BT

`bt-zenoh` waits for `ur-zenoh`, `navigate-zenoh`, `arm-action-servers-zenoh` (healthy) and
`tool-scene-zenoh`, all already up.

```bash
BT_FILE=<demo_bt>.xml BT_BLACKBOARD="<map-frame goals etc.>" docker compose up bt-zenoh
```

- With `ARM_REQUIRE_CONFIRMATION=true`, every arm motion is shown in RViz (`/robot/display_planned_path`)
  and waits for a confirm: `ros2 topic pub --once /arm_motion_confirm std_msgs/msg/Bool "{data: true}"`
  from a `ros-terminal-zenoh` shell (600 s timeout). Renato does **not** publish it (see `TODO.md`).
- **Do not start `tool-console-zenoh`** during the demo: it runs its own BT executor and would command the
  same arm and tools as `bt-zenoh`. Tool exchanges are done by the demo BT.
- Map-frame poses (navigation goals, machine) come from `BT_BLACKBOARD` / `.env`, not from the XML.

Until the demo BT exists, the single tasks run as in `docs/zenoh/workflows.md` (sections 2, 3, 3b, 4).

---

## Overview

```mermaid
flowchart TD
  N["1 network<br/>setup_router_network.sh"] --> R["3 navigate-zenoh<br/>router, clock, localize, Nav2"]
  FP["2 vision-fp-pose<br/>GPU workstation"] -.->|"TCP 7791"| A
  R --> W["4 campetella-zenoh<br/>docking-station-zenoh"]
  R --> A["5 ur-zenoh<br/>tool-scene, arm-action-servers"]
  R --> G["6 gripper-zenoh"]
  R --> C["7 camera-server-zenoh<br/>wrist-calibration-tf-zenoh"]
  C --> S["8 vision-screw-pose-zenoh<br/>screw-detection-action-server-zenoh"]
  R --> T["9 twin-zenoh, dot-zenoh"]
  A --> B["10 bt-zenoh (demo BT)"]
  W --> B
  G --> B
  S --> B
  T -.->|"status"| B
```

## Shutdown

```bash
docker compose --profile vision down        # demo PC: stops everything started above
# GPU workstation:
docker compose --profile vision-fp down
```

Stop the External Control program on the pendant before switching the arm off.
