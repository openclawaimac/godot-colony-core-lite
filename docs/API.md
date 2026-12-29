# Colony Core — API Reference

All classes live under `res://addons/colony_core/` and are registered via `class_name`. Pure simulation logic never touches the SceneTree, frame time, or rendering.

---

## Core & World (Lite + Pro)

### `ColonySim` (`core/colony_sim.gd`)
Deterministic fixed-tick orchestrator (`TICKS_PER_SECOND = 60`).

- `ColonySim.new(width: int = 32, height: int = 32, seed: int = 0)`
- **Agents:** `add_agent(pos: Vector2i) -> int`, `get_agent(id: int) -> ColonyAgent`, `remove_agent(id: int) -> bool`, `agent_ids() -> Array[int]`, `agent_count() -> int`
- **Priorities & Skills:** `set_work_priority(agent_id, work_type, priority)` (`0`=off, `1`=highest..`4`=lowest), `set_skill(agent_id, work_type, level)`, `set_prioritised(job_id, bool)`
- **Jobs:** `post_job(type, work_type, target, priority = 0, work_amount = 1) -> int`, `cancel_job(job_id) -> bool`, `abandon_job(agent_id) -> bool`
- **Items & Stockpiles:** `spawn_item(item, count, pos) -> int`, `create_stockpile(priority = 0) -> int`, `add_stockpile_cell(zone_id, pos) -> bool`
- **Stepping & Events:** `step()`, `step_n(n: int)`, `get_events() -> Array[Dictionary]`, signal `event_emitted(event: Dictionary)`
- **Performance Budgets:** `max_seeks_per_tick: int` (0=unlimited), `max_paths_per_tick: int` (0=unlimited), `haul_scan_budget: int` (default 128)
- **Determinism & Save/Load:** `compute_hash() -> int`, `save_json() -> String`, `load_json(json: String) -> bool`, `save_dict() -> Dictionary`, `load_dict(data: Dictionary) -> bool`, `migration_hook: Callable`

### `ColonyGrid` (`world/colony_grid.gd`)
Integer tile grid with passability, bitmask tags, and `topology_version` invalidation counter.
- `is_passable(x, y) -> bool`, `is_passable_v(pos) -> bool`, `set_passable(x, y, passable) -> bool`
- `add_tags(x, y, mask)`, `remove_tags(x, y, mask)`, `has_any_tag(x, y, mask)`
- `ColonyGrid.manhattan(a, b) -> int`

### `ColonyJobBoard` (`jobs/job_board.gd`) & `ColonySpatialIndex` (`jobs/spatial_index.gd`)
Per-work-type binary max-heaps paired with a 16×16 chunked spatial ring index.
- `find_best_job(agent_pos, work_priorities, tick, skip, ...)`
- `try_reserve(agent_id, job_id, tick, ttl)`, `release(job_id, agent_id, reason)`, `complete(job_id, agent_id, tick)`
- `open_count() -> int`, `get_job(job_id) -> ColonyJob`

### `ColonyReservationRegistry` (`core/reservation_registry.gd`)
Atomic single-writer claims for `KIND_JOB`, `KIND_ITEM`, `KIND_TILE`, and `KIND_WORKSTATION`.
- `try_reserve(kind, key, owner, tick, ttl = 0) -> int` (returns token > 0 or 0)
- `release(kind, key, owner, token) -> bool`, `force_release(kind, key)`, `release_all_owned_by(owner)`
- `live_count() -> int`, `is_reserved(kind, key) -> bool`

### `ColonyStockpileManager` (`logistics/stockpile_manager.gd`) & `ColonyItemStore` (`logistics/item_store.gd`)
- `set_allow_all(zone_id, bool)`, `set_allowed(zone_id, item, bool)`, `set_denied(zone_id, item, bool)`, `set_zone_priority(zone_id, priority)`, `zone_cells(zone_id) -> Array[Vector2i]`
- `items.total_of(item) -> int` (O(1)), `items.item_totals() -> Dictionary`, `items.stacks_at(pos) -> Array[int]`

### `ColonyGridPath` (`core/simple_pathing.gd`)
Topology-cached `AStarGrid2D` pathfinder (4-way or 8-way without corner cutting) with exact bounded-expansion GDScript A* fallback when `max_expanded > 0`.

---

## Upgrading to Pro

Colony Core Pro adds blueprints, production bills and chains, rooms, needs and schedules, economy stats and command replay behind the same API. Replace `addons/colony_core/` with the Pro folder; Lite game code keeps working unchanged. See https://huginhelm.itch.io/colony-core
