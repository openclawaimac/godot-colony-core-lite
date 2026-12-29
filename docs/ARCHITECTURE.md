# Colony Core Lite — Architecture

## 1. Strict Sim vs View Separation

The simulation is pure logic and the view only reads it.

```
+---------------------------+
| Commands from the game    |  post/cancel jobs, priorities, add/remove agents
+-------------+-------------+
              v
+--------------------------------------------------------------+
| ColonySim (RefCounted, fixed tick, deterministic)            |
|  ColonyGrid | ColonyAgent registry | ColonyJobBoard          |
|  ColonyReservationRegistry | ColonyGridPath | seeded RNG     |
|  No SceneTree, Node, rendering, audio, frame delta or Time   |
+-------------+------------------------------------------------+
              | read-only state + per-tick event list
              v
+--------------------------------------------------------------+
| View: 2D or 3D nodes, sprites, UI, debug overlay              |
+--------------------------------------------------------------+
```

Rules:
- The game changes the simulation only by calling sim methods between steps (commands). The view never writes sim state.
- Each `step()` clears and refills the event list, readable with `get_events()`. The `event_emitted` signal mirrors the same events for convenience.
- Because the sim has no engine coupling, it runs headless, thousands of ticks at a time, and can be hashed and compared.

## 2. Module Layout

```
addons/colony_core/
├── plugin.cfg                    # name "Colony Core", author huginhelm
├── plugin.gd                     # EditorPlugin entry point
├── core/                         # Lite
│   ├── colony_sim.gd             # ColonySim: orchestrator, tick order, events, state hash
│   ├── colony_agent.gd           # ColonyAgent: plain-data colonist state
│   ├── reservation_registry.gd   # ColonyReservationRegistry: jobs, items, tiles, workstations
│   └── simple_pathing.gd         # ColonyGridPath: deterministic 4/8-way A*
├── jobs/                         # Lite
│   ├── job.gd                    # ColonyJob: plain-data job and state enum
│   ├── job_board.gd              # ColonyJobBoard: heaps per work type, reservation, best-job query
│   └── spatial_index.gd          # ColonySpatialIndex: spatial buckets for job lookup
├── world/                        # Lite
│   └── colony_grid.gd            # ColonyGrid: passability, tags, occupancy
├── data/                         # ColonyDB and ColonyDefinitions
└── logistics/                    # items, hauling, stockpiles, filters
```

This Lite edition ships the modules above. Colony Core Pro is a drop-in superset of the same public API: replace `addons/colony_core/` and existing Lite game code keeps working. Pro: https://huginhelm.itch.io/colony-core. Other kits and the store page: https://huginhelm.itch.io

Naming map to the requirements spec: `JobBoard` = `ColonyJobBoard`, `ReservationManager` = `ColonyReservationRegistry`, `PathGrid` = `ColonyGrid` + `ColonyGridPath`, `ColonistState` = `ColonyAgent`. All public classes carry the `Colony` prefix to avoid collisions with game code.

## 3. Tick Order

`ColonySim.step()` is the only writer and runs these phases in order:

1. `tick += 1`, clear events.
2. Expire job leases (`ColonyJobBoard.expire_reservations`), then expire generic non-job leases in the registry.
3. Update agents in ascending id order. For each agent: if it lost its job (cancelled, expired, released), drop it; otherwise continue MOVING or WORKING, or SEEKING_JOB.
4. While an agent holds a job and leases are enabled (`reservation_ttl > 0`), renew its lease.

Agents act in ascending id order, so when several agents want the same job, the lowest id that reaches its seek phase first gets it, and the result is reproducible.

## 4. Reservation Model and Why It Is Race-Free

Every claimable target is a pair `(kind, key)`. Kinds: `KIND_JOB`, `KIND_ITEM`, `KIND_TILE`, `KIND_WORKSTATION`; games can add kinds. A live claim stores `owner`, `token`, `expires` and `claimed_tick`.

- **Single-writer tick.** GDScript runs the sim on one thread and every mutation happens synchronously inside `step()` or in a command between steps. `try_reserve()` checks and claims without yielding, so no other agent can interleave. There are no locks because there is no concurrency.
- **Tokens.** Each successful claim gets a strictly increasing token. `release(kind, key, owner, token)` succeeds only if both owner and token match. An agent whose claim expired or was removed, and which later tries to release, is rejected and counted in `stale_releases_total` instead of freeing the new owner's claim.
- **Job mirror.** The board stores `reserved_by`, `reservation_token` and `reservation_expires` on each job and delegates the claim itself to the registry. `ColonyJobBoard.validate()` and `ColonySim.validate()` check that the mirror, the registry and the agents agree; tests call them every tick in the stress scenarios.
- **Release paths.** A held job returns to OPEN exactly once through `release(job_id, agent_id, reason)` (holder abandons; only the current holder succeeds), `force_release()` (agent removed), `fail_path()` (unreachable target or route blocked mid-move) or `expire_reservations()` (lease ran out). Completion and `cancel_job()` also free the claim, but end in DONE or CANCELLED. Releasing an OPEN or terminal job returns false and changes nothing.
- **Leases.** `reservation_ttl = 0` means claims never expire on their own. With a ttl, the sim renews the lease of every agent that still holds its job, so only abandoned claims (for example reservations made outside the agent loop) expire.
- **Owner removal.** `remove_agent()` releases the agent's job and then every other claim it holds in the registry, so items, tiles and workstations cannot leak when a colonist dies.
- **Failure backoff.** After a path failure the job returns to OPEN and the failing agent avoids that job for `agent_avoid_ticks`. Other agents may still try, which matters when only some regions can reach the target. The job can also carry a global `retry_after_tick` (`path_failure_backoff`, default 0).

## 5. Job Selection and Priority Queue

- Each work type has a binary max-heap of job ids ordered by (job priority descending, job id ascending). Entries are lazy: jobs that leave OPEN stay in the heap as stale entries and are skipped on read. Each job records the priority of its latest push, so an entry pushed before a priority change is stale. A heap is rebuilt from its live entries when it grows past twice the open-job count.
- `find_best_job(agent_pos, work_priorities, tick, skip)` ranks open candidates by:
  1. the agent's work priority for the job's work type (1 highest, 4 lowest, 0 or missing disabled),
  2. job priority (higher first),
  3. Manhattan distance from agent to target (nearer first),
  4. job id (lower first).
- Distance is part of the ranking, so the top of a heap alone is not enough and the query scans the open entries of enabled work types. M3 replaces the scan with spatial buckets.

## 6. Pathfinding

`ColonyGridPath.find_path(grid, start, goal, allow_diagonal, max_expanded)` returns `{status, path, cost}`.
- 4-way by default; 8-way optional. Orthogonal step cost 10, diagonal step cost 14.
- A diagonal step requires both adjacent orthogonal tiles to be passable, so paths never cut corners.
- The open set is a binary heap ordered by (f, h, insertion sequence), which makes equal-cost choices deterministic.
- Status is FOUND, UNREACHABLE, or INVALID (start or goal out of bounds or impassable). The path excludes the start and includes the goal.
- Agents move one path step per tick. If the next step became impassable, the agent replans once and otherwise fails the job.
- The class is small and self-contained, so a game can swap in a faster pathfinder behind the same signature.

## 7. Determinism Rules

- Simulation state is integer: positions are `Vector2i`, work and costs are ints. No floats in state.
- The sim owns a seeded `RandomNumberGenerator`; nothing reads `Time`, frame delta or global randomness.
- Agents and jobs are iterated by sorted ids, never by Dictionary insertion order. Grid neighbours and path directions use fixed orders.
- Heap tie-breaks use insertion sequence or job id, never pointer or hash order.
- Wandering of idle agents is off by default (`idle_wander_percent = 0`) and uses the seeded RNG when enabled.

## 8. State Hashing

`ColonySim.compute_hash()` is a 64-bit FNV-1a hash (offset basis `0xcbf29ce484222325`, prime `0x100000001b3`) over, in order: tick, seed, RNG state, configuration, grid layers in row-major order, agents by ascending id, jobs by ascending id, and registry claims by kind then key. Integers are hashed as 8 little-endian bytes; strings are length-prefixed UTF-8. Dictionaries are hashed with sorted keys, so insertion order cannot change the hash. Tests use the hash to prove that two runs match and that single-field changes are detected.

## 9. Testing

`tests/run_tests.gd` is a headless runner with `--suite=` and `--filter=` flags. It discovers `test_*` methods, runs each on a fresh instance, and prints `RESULT: PASS N checks, 0 failures` or `RESULT: FAIL ...`, exiting non-zero on any failure. Run:

```bash
godot --headless --path . --script res://tests/run_tests.gd -- --suite=m1
```


## 10. Logistics (M2)

- `data/colony_db.gd` (`ColonyDB`): item, work type and job type definitions from JSON, with `validate()` returning readable errors.
- `logistics/item_store.gd` (`ColonyItemStore`): stacks on tiles or carried by agents, indexed by tile.
- `logistics/stockpile_manager.gd` (`ColonyStockpileManager`): zones, cells, allow-all/allow-list/deny filters (deny wins), zone priority.
- `logistics/logistics.gd` (`ColonyLogistics`): haul job records (source stack, phase, destination cell) and destination choice.

Haul flow, inside the same single-writer tick:
1. At the start of each tick the sim reconciles haul jobs, then syncs them: every unstored ground stack with a possible destination gets exactly one haul job; open haul jobs whose source vanished or became stored are cancelled.
2. When an agent reserves a haul job it also claims the source stack (`KIND_ITEM`) and a destination cell (`KIND_TILE`). If either claim fails, the job returns to OPEN with a retry delay.
3. The agent walks to the source, picks up min(stack, carry capacity) (partial stacks leave a remainder with its own job), then walks to the destination.
4. Delivery merges into a same-item stack up to the stack limit. If the cell fills first, the agent claims another destination for the rest; if none exists, the rest is dropped on a nearby tile where it fits.
5. Any interruption (cancel, abandon, removal, expiry, path failure, destination invalidated) drops carried goods, releases source and destination claims before the drop can merge stacks, and returns the job to OPEN unless it was cancelled.

Destination choice: zones by priority (descending) then id; within a zone, merging into the same item beats an empty cell; then nearer cells; then lower tile index. Cells claimed by other agents are skipped.

## 11. Save / Load

`save_json()` writes `save_version` (currently 2) plus the full state. 64-bit values (seed, RNG state) are decimal strings so JSON number precision cannot corrupt them; grid layers are base64. `load_json()` parses without engine error spam, rejects malformed data, missing fields and newer versions, and leaves the simulation unchanged on failure (`last_load_error` explains why). Version 1 saves (M1, no logistics) migrate automatically; other older versions go through the optional `migration_hook`. Heap contents are derived and rebuilt on load.

## 12. Upgrading to Pro

Colony Core Pro adds blueprints, production bills and chains, rooms, needs and schedules, economy stats and command replay behind the same `ColonySim` API. Those modules are not part of this Lite package. Upgrade by replacing `addons/colony_core/` with the Pro folder. See https://huginhelm.itch.io/colony-core
