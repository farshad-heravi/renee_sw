# BT runner changes for the PSO: `/execute_bt` (2026-12-09)

What changed in how our behaviour trees are run, and what to check in the trees and tools you work on.
Branch `feat/execute-bt-action` in `renee_sw` and in the `renee_behavior_tree` submodule (not merged into
`real_setup` yet).

## In short

- **Why:** the project orchestrator (PSO, INTRA, in IPNexus) sends tasks to each use case through one ROS 2 action.
  Arcelik (LMS) defined it: `/execute_bt`, type `renee_interfaces/action/ExecuteBT`. We serve the same action, so the
  PSO needs no new client for Campetella. Our interface description for the PSO:
  [RENEE-EU-Project/renee_interfaces PR #1](https://github.com/RENEE-EU-Project/renee_interfaces/pull/1)
  (`campetella/README.md`).
- **New:** `renee_bt_node` has a second mode, `action_server:=true`. It loads no tree at start. Each goal names a
  tree, the node builds and runs it, then waits for the next goal.
- **Unchanged:** the usual one-shot mode (`BT_FILE=... docker compose up bt-zenoh`, `tool_exchange.sh`, the
  consoles) works as before. `/bt_command` and `/bt_task_status` are the same in both modes.
- **Tree edit:** `servo_grasp_place_urscript.xml` no longer goes to the taught screw force waypoint (see below).

```mermaid
sequenceDiagram
    participant PSO
    participant BT as renee_bt_node (action_server:=true)
    participant S as action servers (MoveIt, UR, Nav2, ...)
    PSO->>BT: goal {task_name, task_param_keys, task_param_values}
    Note over BT: find the tree file in behavior_tree/,<br/>build the tree, params -> root blackboard
    loop every 100 ms
        BT->>S: goals of the running nodes
        BT-->>PSO: feedback {tree_status: RUNNING, tick_count} (1 Hz or on change)
        BT-->>BT: /bt_task_status = current SubTree ID (as before)
    end
    BT-->>PSO: result {final_status, message, failed_node_*, node_reports_json}
```

## How to run it

```bash
docker compose up -d ur-zenoh navigate-zenoh              # plus the services the tasks need
BT_ACTION_SERVER=true docker compose up bt-zenoh          # serves /execute_bt, no BT_FILE
```

The start log lists the trees it found (`Serving /execute_bt; 12 entry trees in ...`). A goal by hand:

```bash
ros2 action send_goal --feedback /execute_bt renee_interfaces/action/ExecuteBT \
  "{task_name: ToolExchange, task_param_keys: [operation, clamp], task_param_values: [check, '3']}"
```

All other `BT_*` variables of `bt-zenoh` (gripper / I/O / tool objects / static frames configs, capture session)
are read once at start and apply to every task. Code: `zenoh/bt_zenoh_entrypoint.sh:26`, `docker-compose.yaml:1075`,
`renee_behavior_tree/src/main.cpp:205`.

## How a goal becomes a tree run

Code: `renee_behavior_tree/src/execute_bt_server.cpp`.

| Goal field | What the node does |
|---|---|
| `task_name` | A **tree file name** of `behavior_tree/` (`servo_grasp_place_urscript`, with or without `.xml`): runs that file's `main_tree_to_execute`. Otherwise a **tree ID** (`ToolExchange`): the file whose `main_tree_to_execute` it is, else the only file that defines it. Several matches = `FAILURE` (`find_task`, line 214) |
| `task_param_keys` / `task_param_values` | Root blackboard entries as strings, exactly like `BT_BLACKBOARD` |
| key `bt_blackboard_file` | Loaded first, like `BT_BLACKBOARD_FILE` (name in `config/` or absolute path); the other keys override it (line 346) |
| `bt_xml` | A whole tree as XML text (the PSO does not use it) |

- One task at a time: a goal sent while a task runs is rejected. So is a goal with both or neither of
  `bt_xml` / `task_name`, or with keys and values of different lengths (`handleGoal`, line 282).
- The tree files are read again for every goal, so the next goal uses an edited tree without a restart. With
  `--symlink-install` each installed XML is a link to the source file; a new XML file still needs a rebuild to be
  installed.
- Cancel from the PSO: `haltTree()` (line 394), result `CANCELLED`. `stop` on `/bt_command`: same halt, result
  `FAILURE` "stopped at the cell". `pause` / `play` on `/bt_command`: feedback `PAUSED` / `RUNNING` (lines 407-413).

### What the PSO gets back on a failure

- `failed_node_name` / `failed_node_type`: the **last leaf node that failed** before the tree failed. A failure a
  `Fallback` recovered from is not reported (`NodeRecorder`, line 72).
- `failed_node_error`: the **last WARN or ERROR log line** written while that node ran (`capture_errors_handler`,
  line 40). Our nodes report why they fail only in their logs, so this is how the reason reaches the PSO.
- `node_reports_json`: per node, the status counts, the time spent RUNNING and the error.

## What to check in what you have implemented

1. **Entry tree IDs.** The PSO names a task by tree ID or file name. Today `ServoGraspPlace` is the main tree of
   4 files (`servo_grasp_place*.xml`), so the PSO must use the file name. Give a new task tree a unique
   `<BehaviorTree ID>` and set `main_tree_to_execute`. `navigate_rover_to_pose.xml` has none (it still works by
   ID because only one file defines it).
2. **Task names are now an interface.** The PR lists these names and their parameters: `NavigateRoverToPose`,
   `ToolExchange`, `ExecuteCleaningPasses`, `ExecuteScanTrajectory`, `InspectDefects`,
   `servo_grasp_place_urscript`, `SuctionCoverPlace`, `GraspDetectedObject`, `SuctionDetectedObject`. If you
   rename a tree or file, or add, rename or remove a blackboard key of these, tell me so I can update the PR README.
   They are examples to start with; the list will change.
3. **Log the reason before returning FAILURE**, at WARN or ERROR level, in the node itself. A node that fails
   silently gives the PSO an empty `failed_node_error`. Avoid WARN lines that are not errors in the same node just
   before it fails, because the last line wins.
4. **`onHalted()` must stop what the node started** (cancel the action goal, motor off, ...). Before, halting
   happened only on `/bt_command stop`; now the PSO can cancel any task at any time, and the next task starts right
   after in the same process.
5. **No state between runs.** The process now runs many trees one after the other. A node or helper that keeps
   state in a static or global variable, or in the shared objects of `node_registration.cpp` (gripper registry,
   tool monitor, UR I/O, planning scene client), carries it into the next task.
6. **Every parameter is a string on the root blackboard**, as with `BT_BLACKBOARD`. Keys the tree reads with no
   default must be sent by the PSO or come from the `bt_blackboard_file`.
7. **Operator approval.** With `ARM_REQUIRE_CONFIRMATION=true` every arm motion waits at the cell. The PR tells the
   PSO a task can wait a long time, which is not a failure.
8. **Tools that start `bt-zenoh` themselves** (`servo_console.py`, `tool_console.py`, `tool_exchange.sh`): they use
   the one-shot mode and still work. Don't run them while `bt-zenoh` runs as the action server: both would drive the
   arm and both publish `/bt_task_status`.

## Tree change: `servo_grasp_place_urscript.xml`

The taught **screw force waypoint is removed** (2026-12-09). Only this variant changed; `servo_grasp_place.xml`,
`servo_grasp_place_urscript_debug.xml` and `..._debug_copy.xml` still have it.

| Step | Before | Now |
|---|---|---|
| 4 / 8 `ScrewForce` | MoveL to `screwN_force_start_pose`, approach, EngageScrew | Approach from where the servo (step 3 / 7) left the arm, EngageScrew. On failure, back to that start pose (recorded live, not taught) |
| 5 / 9 `ScrewUnscrew` | Unscrew, MoveL back up to `screwN_force_start_pose`, motor off (abort: motor off, back up) | Unscrew, motor off. The arm stays where the unscrew ends (abort: motor off) |
| Sub-steps of 4 / 8 | 1 Waypoint, 2 Approach, 3 Engage | **1 Approach, 2 Engage** |
| Sub-steps of 5 / 9 | 1 Unscrew, 2 BackUp | 1 Unscrew, **2 StopMotor** |

To check before the next run on the robot:
- Step 6 / 10 (the `unscrew_program` pendant program) now starts with the bit still at the screw, not from the
  waypoint above it. Check that the program's first move is safe from there.
- Saved `sub_from` / `sub_to` values for steps 4 / 8 now point one sub-step lower.
- Retrying step 4 alone from the console: a successful force step leaves the bit engaged, so run step 3 (servo)
  again first.
- `servo_grasp_place_urscript.yaml` still has `screw1_/screw2_force_start_pose` and `*_force_waypoint_on`. They are
  no longer read; I left them in the file.

Lines: `renee_behavior_tree/behavior_tree/servo_grasp_place_urscript.xml:350` (`ScrewForce`), `:392`
(`ScrewUnscrew`).

## Other changes in the code

- **New package `renee_interfaces`** (top of `renee_sw`): `action/ExecuteBT.action`, a copy of the Arcelik type.
  Keep its fields identical to the file in `RENEE-EU-Project/renee_interfaces`. `renee_behavior_tree` now depends on
  it.
- **`main.cpp` refactor:** the blackboard parsing (`BT_BLACKBOARD`, `BT_BLACKBOARD_FILE`) and the `/bt_task_status`
  step name moved to `src/bt_run_utils.cpp`, shared by both modes. Same behaviour; checked that one-shot runs still
  end with status 2 / 3.
- **Build:** `colcon build --packages-select renee_interfaces renee_behavior_tree`. The install also needed
  `screwdriver_interfaces` and `renee_action_servers` rebuilt after the last `real_setup` pull (not related to this
  change).
- **Docs:** `renee_behavior_tree/README.md`, section "Orchestrator (PSO): `/execute_bt`".

## Tested and not tested

- Tested in the container without the robot: `renee_behavior_tree/test/execute_bt/test_execute_bt_client.py`
  (15 cases on small test trees with built-in nodes and one `CallTrigger`: success, failure with its reason, cancel,
  unknown and ambiguous names, rejected goals, the parameter file). The header of the script says how to run it.
- The server also starts on the real tree pool and lists its 12 entry trees.
- Not tested: any task on the robot through `/execute_bt`; how long a cancel takes to stop a real UR or Nav2 motion;
  the PSO reaching the cell over the network (open point in the PR).
- The edited `servo_grasp_place_urscript.xml` loads in the runner; it has not run on the robot.
