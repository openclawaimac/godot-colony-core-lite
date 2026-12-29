class_name ColonySim
extends RefCounted
## Deterministic fixed-tick colony simulation orchestrator.
##
## Owns the grid, the agent registry, the reservation registry and the job board.
## The sim is pure logic: it never touches the SceneTree, rendering, audio, frame
## time or Time. Call step() once per simulation tick (60 ticks/s in real time).
##
## Tick order (single writer, so reservations cannot race):
##   1. tick += 1
##   2. expire job leases and generic reservation leases
##   3. update agents in ascending id order: check held job, move, work, seek
##   4. events for this tick become readable through get_events()
##
## Events are plain Dictionaries {tick, type, ...}. The view reads them; the sim
## never calls into the view.

signal event_emitted(event: Dictionary)

const TICKS_PER_SECOND: int = 60

## 64-bit FNV-1a parameters (offset basis 0xcbf29ce484222325 as signed two's complement).
const FNV_OFFSET_BASIS: int = -3750763034362895579
const FNV_PRIME: int = 1099511628211

var seed: int = 0
var tick: int = 0
var grid: ColonyGrid
var reservations: ColonyReservationRegistry
var jobs: ColonyJobBoard
var pathfinder: ColonyGridPath
var db: ColonyDB
var items: ColonyItemStore
var stockpiles: ColonyStockpileManager
var logistics: ColonyLogistics

## Save format version written by save_json().
const SAVE_VERSION: int = 2
## Optional migration hook: func(data: Dictionary, from_version: int) -> Dictionary.
## Called for saves older than SAVE_VERSION before validation. Return an empty
## Dictionary to reject the save.
var migration_hook: Callable = Callable()
## Last error from load_json() / load_dict(); empty after a successful load.
var last_load_error: String = ""

## Use 8-way movement for agent paths.
var allow_diagonal: bool = false
## Lease length in ticks for job reservations. 0 = leases never expire on their own.
var reservation_ttl: int = 0
## Ticks an agent personally avoids a job after failing to path to it.
var agent_avoid_ticks: int = 60
## Chance in percent that an idle agent wanders one tile (seeded). 0 disables wandering.
var idle_wander_percent: int = 0

var _agents: Dictionary = {}
var _next_agent_id: int = 1
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _events: Array[Dictionary] = []

## Lifetime counters.
var jobs_completed_total: int = 0
var path_failures_total: int = 0


func _init(p_width: int = 32, p_height: int = 32, p_seed: int = 0) -> void:
	grid = ColonyGrid.new(p_width, p_height)
	reservations = ColonyReservationRegistry.new()
	jobs = ColonyJobBoard.new(reservations)
	pathfinder = ColonyGridPath.new()
	db = ColonyDB.new()
	items = ColonyItemStore.new(grid.width)
	stockpiles = ColonyStockpileManager.new(grid.width)
	logistics = ColonyLogistics.new(items, stockpiles)
	set_seed(p_seed)


func set_seed(p_seed: int) -> void:
	seed = p_seed
	_rng.seed = p_seed


# ------------------------------------------------------------------------------
# Agents
# ------------------------------------------------------------------------------

## Adds an agent and returns its id (> 0), or 0 if the tile is out of bounds or impassable.
func add_agent(pos: Vector2i) -> int:
	if not grid.is_passable_v(pos):
		return 0
	var agent := ColonyAgent.new()
	agent.id = _next_agent_id
	_next_agent_id += 1
	agent.pos = pos
	agent.state_tick = tick
	_agents[agent.id] = agent
	return agent.id


func get_agent(agent_id: int) -> ColonyAgent:
	return _agents.get(agent_id, null)


func has_agent(agent_id: int) -> bool:
	return _agents.has(agent_id)


func agent_count() -> int:
	return _agents.size()


func agent_ids() -> Array[int]:
	var ids: Array[int] = []
	for k: int in _agents:
		ids.append(k)
	ids.sort()
	return ids


## Removes an agent (death, dismissal). Its job and every other claim it holds are
## released exactly once. Returns true if the agent existed.
func remove_agent(agent_id: int) -> bool:
	var agent: ColonyAgent = get_agent(agent_id)
	if agent == null:
		return false
	if agent.job_id != 0:
		var job: ColonyJob = jobs.get_job(agent.job_id)
		if job != null and job.is_held() and job.reserved_by == agent_id:
			if logistics.is_haul(agent.job_id):
				_on_haul_interrupted(agent, agent.job_id)
			jobs.force_release(agent.job_id, ColonyReservationRegistry.REASON_OWNER_REMOVED)
			_emit("job_released", {"job_id": agent.job_id, "agent_id": agent_id, "reason": ColonyReservationRegistry.REASON_OWNER_REMOVED})
	for target: Vector2i in reservations.release_all_owned_by(agent_id):
		if target.x != ColonyReservationRegistry.KIND_JOB:
			_emit("reservation_released", {"kind": target.x, "key": target.y, "agent_id": agent_id, "reason": ColonyReservationRegistry.REASON_OWNER_REMOVED})
	if agent.carried_stack != 0:
		_drop_carried(agent)
	_agents.erase(agent_id)
	_emit("agent_removed", {"agent_id": agent_id})
	return true


func set_work_priority(agent_id: int, work_type: String, priority: int) -> bool:
	var agent: ColonyAgent = get_agent(agent_id)
	if agent == null:
		return false
	agent.set_work_priority(work_type, priority)
	return true


func set_skill(agent_id: int, work_type: String, level: int) -> bool:
	var agent: ColonyAgent = get_agent(agent_id)
	if agent == null:
		return false
	agent.set_skill(work_type, level)
	return true


# ------------------------------------------------------------------------------
# Jobs
# ------------------------------------------------------------------------------

func post_job(type: String, work_type: String, target: Vector2i, priority: int = 0, work_amount: int = 1) -> int:
	var id: int = jobs.post_job(type, work_type, target, priority, work_amount, tick)
	if id != 0:
		_emit("job_posted", {"job_id": id})
	return id


## Cancels a job. If an agent held it, that agent drops it on its next update.
func cancel_job(job_id: int) -> bool:
	var job: ColonyJob = jobs.get_job(job_id)
	if job == null:
		return false
	var holder: int = job.reserved_by
	if not jobs.cancel_job(job_id):
		return false
	if logistics.is_haul(job_id):
		if holder >= 0 and _agents.has(holder):
			_on_haul_interrupted(_agents[holder], job_id)
		_release_haul_claims(job_id)
		logistics.forget_haul(job_id)
	_emit("job_cancelled", {"job_id": job_id, "agent_id": holder})
	return true


## Agent abandons its current job (player order, interrupt). The job returns to OPEN.
func abandon_job(agent_id: int) -> bool:
	var agent: ColonyAgent = get_agent(agent_id)
	if agent == null or agent.job_id == 0:
		return false
	var released: bool = jobs.release(agent.job_id, agent_id, ColonyReservationRegistry.REASON_CANCELLED)
	if released and logistics.is_haul(agent.job_id):
		_on_haul_interrupted(agent, agent.job_id)
	if released:
		_emit("job_released", {"job_id": agent.job_id, "agent_id": agent_id, "reason": ColonyReservationRegistry.REASON_CANCELLED})
	_clear_agent_job(agent)
	_set_state(agent, ColonyAgent.State.IDLE)
	return released


# ------------------------------------------------------------------------------
# Stepping
# ------------------------------------------------------------------------------

func step() -> void:
	tick += 1
	_events.clear()
	_expire_leases()
	_reconcile_hauls()
	_sync_haul_jobs()
	for id: int in agent_ids():
		_update_agent(_agents[id])
	_reconcile_hauls()
	for e: Dictionary in _events:
		event_emitted.emit(e)


func step_n(n: int) -> void:
	for _i: int in range(maxi(n, 0)):
		step()


## Events produced by the most recent step(), in emission order.
func get_events() -> Array[Dictionary]:
	return _events.duplicate()


func _expire_leases() -> void:
	for job_id: int in jobs.expire_reservations(tick):
		_emit("job_released", {"job_id": job_id, "agent_id": -1, "reason": ColonyReservationRegistry.REASON_EXPIRED})
	# Generic (non-job) leases live only in the registry; job leases were handled above.
	for rec: Dictionary in reservations.list_claims():
		var kind: int = int(rec["kind"])
		var expires: int = int(rec["expires"])
		if kind != ColonyReservationRegistry.KIND_JOB and expires >= 0 and tick >= expires:
			reservations.release(kind, int(rec["key"]), int(rec["owner"]), int(rec["token"]))
			_emit("reservation_released", {"kind": kind, "key": int(rec["key"]), "agent_id": int(rec["owner"]), "reason": ColonyReservationRegistry.REASON_EXPIRED})


func _update_agent(agent: ColonyAgent) -> void:
	if agent.job_id != 0:
		var job: ColonyJob = jobs.get_job(agent.job_id)
		if job == null or not job.is_held() or job.reserved_by != agent.id:
			# Lost the job: cancelled, expired, or released elsewhere.
			_on_haul_interrupted(agent, agent.job_id)
			_clear_agent_job(agent)
			_set_state(agent, ColonyAgent.State.SEEKING_JOB)

	match agent.state:
		ColonyAgent.State.IDLE, ColonyAgent.State.SEEKING_JOB:
			if agent.job_id == 0:
				_seek(agent)
		ColonyAgent.State.MOVING:
			_move(agent)
		ColonyAgent.State.WORKING:
			_work(agent)

	if agent.job_id != 0 and reservation_ttl > 0:
		var held: ColonyJob = jobs.get_job(agent.job_id)
		if held != null and held.is_held() and held.reserved_by == agent.id:
			jobs.renew(agent.job_id, agent.id, tick, reservation_ttl)


func _seek(agent: ColonyAgent) -> void:
	_set_state(agent, ColonyAgent.State.SEEKING_JOB)
	var best: int = jobs.find_best_job(agent.pos, agent.work_priorities, tick, agent.avoid_until)
	if best == 0:
		_set_state(agent, ColonyAgent.State.IDLE)
		_wander(agent)
		return
	if not jobs.try_reserve(agent.id, best, tick, reservation_ttl):
		return
	var job: ColonyJob = jobs.get_job(best)
	agent.job_id = best
	agent.reservation_token = job.reservation_token
	_emit("job_reserved", {"job_id": best, "agent_id": agent.id})
	if logistics.is_haul(best):
		_start_haul(agent, job)
		return
	if agent.pos == job.target:
		_begin_work(agent, job)
		return
	var result: Dictionary = pathfinder.find_path(grid, agent.pos, job.target, allow_diagonal)
	if int(result["status"]) != ColonyGridPath.STATUS_FOUND:
		_fail_path(agent, job)
		return
	var path: Array[Vector2i] = []
	path.assign(result["path"])
	agent.path = path
	_set_state(agent, ColonyAgent.State.MOVING)


func _move(agent: ColonyAgent) -> void:
	var job: ColonyJob = jobs.get_job(agent.job_id)
	if job == null or not job.is_held():
		_clear_agent_job(agent)
		_set_state(agent, ColonyAgent.State.SEEKING_JOB)
		return
	var haul: bool = logistics.is_haul(job.id)
	if agent.path.is_empty():
		if agent.pos == job.target:
			if haul:
				_arrive_haul(agent, job)
			else:
				_begin_work(agent, job)
		else:
			_fail_path(agent, job)
		return
	var next: Vector2i = agent.path[0]
	if not grid.is_passable_v(next):
		# The world changed since the path was planned: replan once.
		var result: Dictionary = pathfinder.find_path(grid, agent.pos, job.target, allow_diagonal)
		if int(result["status"]) != ColonyGridPath.STATUS_FOUND:
			_fail_path(agent, job)
			return
		var path: Array[Vector2i] = []
		path.assign(result["path"])
		agent.path = path
		if agent.path.is_empty():
			if haul:
				_arrive_haul(agent, job)
			else:
				_begin_work(agent, job)
			return
		next = agent.path[0]
	agent.path.remove_at(0)
	agent.pos = next
	if agent.carried_stack != 0:
		items.set_carried_pos(agent.carried_stack, agent.pos)
	if agent.pos == job.target:
		agent.path.clear()
		if haul:
			_arrive_haul(agent, job)
		else:
			_begin_work(agent, job)


func _begin_work(agent: ColonyAgent, job: ColonyJob) -> void:
	if job.state == ColonyJob.State.RESERVED:
		jobs.start_work(agent.id, job.id)
	_set_state(agent, ColonyAgent.State.WORKING)
	_emit("job_started", {"job_id": job.id, "agent_id": agent.id})


func _work(agent: ColonyAgent) -> void:
	var job: ColonyJob = jobs.get_job(agent.job_id)
	if job == null or not job.is_held() or job.reserved_by != agent.id:
		_clear_agent_job(agent)
		_set_state(agent, ColonyAgent.State.SEEKING_JOB)
		return
	var remaining: int = jobs.apply_work(job.id, agent.id, agent.work_per_tick(job.work_type), tick)
	if remaining == 0:
		agent.jobs_completed += 1
		jobs_completed_total += 1
		_emit("job_completed", {"job_id": job.id, "agent_id": agent.id})
		_clear_agent_job(agent)
		_set_state(agent, ColonyAgent.State.IDLE)


func _fail_path(agent: ColonyAgent, job: ColonyJob) -> void:
	if logistics.is_haul(job.id):
		_on_haul_interrupted(agent, job.id)
	if jobs.fail_path(job.id, agent.id, tick):
		agent.path_failures += 1
		path_failures_total += 1
		agent.avoid_until[job.id] = tick + agent_avoid_ticks
		_emit("job_failed", {"job_id": job.id, "agent_id": agent.id, "reason": ColonyReservationRegistry.REASON_PATH_FAILED})
	_clear_agent_job(agent)
	_set_state(agent, ColonyAgent.State.IDLE)


func _wander(agent: ColonyAgent) -> void:
	if idle_wander_percent <= 0:
		return
	if _rng.randi_range(1, 100) > idle_wander_percent:
		return
	var options: Array[Vector2i] = []
	for n: Vector2i in grid.neighbors4(agent.pos):
		if grid.is_passable_v(n):
			options.append(n)
	if options.is_empty():
		return
	agent.pos = options[_rng.randi_range(0, options.size() - 1)]


func _clear_agent_job(agent: ColonyAgent) -> void:
	agent.job_id = 0
	agent.reservation_token = 0
	agent.path.clear()


func _set_state(agent: ColonyAgent, s: ColonyAgent.State) -> void:
	if agent.state != s:
		agent.state = s
		agent.state_tick = tick


func _emit(type: String, data: Dictionary) -> void:
	var e: Dictionary = data.duplicate()
	e["tick"] = tick
	e["type"] = type
	_events.append(e)


# ------------------------------------------------------------------------------
# Invariants & hashing
# ------------------------------------------------------------------------------

## Returns an empty string when all cross-references are consistent, else a reason.
func validate() -> String:
	var err: String = reservations.validate()
	if err != "":
		return "reservations: " + err
	err = jobs.validate()
	if err != "":
		return "jobs: " + err
	for id: int in agent_ids():
		var agent: ColonyAgent = _agents[id]
		if agent.job_id != 0:
			var job: ColonyJob = jobs.get_job(agent.job_id)
			if job == null or not job.is_held() or job.reserved_by != id:
				return "agent %d points at job %d it does not hold" % [id, agent.job_id]
	for job_id: int in jobs.job_ids():
		var job: ColonyJob = jobs.get_job(job_id)
		if job.is_held() and not _agents.has(job.reserved_by):
			return "job %d held by missing agent %d" % [job_id, job.reserved_by]
	return ""


## 64-bit FNV-1a hash over the complete simulation state in canonical order.
func compute_hash() -> int:
	var h: int = FNV_OFFSET_BASIS
	h = fnv_int(h, tick)
	h = fnv_int(h, seed)
	h = fnv_int(h, _rng.state)
	h = fnv_int(h, 1 if allow_diagonal else 0)
	h = fnv_int(h, reservation_ttl)
	h = fnv_int(h, agent_avoid_ticks)
	h = fnv_int(h, idle_wander_percent)
	h = fnv_int(h, _next_agent_id)
	h = grid.hash_into(h)
	for id: int in agent_ids():
		h = (_agents[id] as ColonyAgent).hash_into(h)
	h = jobs.hash_into(h)
	h = reservations.hash_into(h)
	h = db.hash_into(h)
	h = items.hash_into(h)
	h = stockpiles.hash_into(h)
	h = logistics.hash_into(h)
	return h


static func fnv_byte(h: int, b: int) -> int:
	return (h ^ (b & 0xFF)) * FNV_PRIME


## Hashes a 64-bit integer as 8 little-endian bytes.
static func fnv_int(h: int, v: int) -> int:
	for i: int in range(8):
		h = (h ^ ((v >> (i * 8)) & 0xFF)) * FNV_PRIME
	return h


static func fnv_string(h: int, s: String) -> int:
	var bytes: PackedByteArray = s.to_utf8_buffer()
	h = fnv_int(h, bytes.size())
	for b: int in bytes:
		h = fnv_byte(h, b)
	return h


static func fnv1a_64(bytes: PackedByteArray) -> int:
	var h: int = FNV_OFFSET_BASIS
	for b: int in bytes:
		h = fnv_byte(h, b)
	return h


# ------------------------------------------------------------------------------
# Items, stockpiles and hauling (M2)
# ------------------------------------------------------------------------------

## Places a ground stack. Stacks of the same item on the same tile merge up to the
## item's stack limit; overflow stays as an extra stack. Returns the stack id
## holding the added units, or 0 if the arguments are invalid.
func spawn_item(item: String, count: int, pos: Vector2i) -> int:
	if count <= 0 or not grid.in_bounds_v(pos):
		return 0
	if not db.has_item(item):
		db.define_item(item)
	var existing: int = items.ground_stack_of(pos, item)
	if existing != 0:
		var space: int = db.stack_limit(item) - int(items.get_stack(existing)["count"])
		if space > 0:
			var moved: int = mini(space, count)
			items.set_count(existing, int(items.get_stack(existing)["count"]) + moved)
			count -= moved
			if count == 0:
				return existing
	return items.add_stack(item, count, pos)


func create_stockpile(priority: int = 0) -> int:
	return stockpiles.create_zone(priority)


func add_stockpile_cell(zone_id: int, pos: Vector2i) -> bool:
	if not grid.is_passable_v(pos):
		return false
	return stockpiles.add_cell(zone_id, pos)


func set_prioritised(job_id: int, prioritised: bool = true) -> bool:
	return jobs.set_prioritised(job_id, prioritised)


## Creates and cancels haul jobs so that every unstored ground stack that has a
## destination has exactly one live haul job, and no haul job outlives its source.
func _sync_haul_jobs() -> void:
	for job_id: int in logistics.haul_ids():
		var job: ColonyJob = jobs.get_job(job_id)
		var h: Dictionary = logistics.hauls[job_id]
		if job == null or job.is_terminal():
			_release_haul_claims(job_id)
			logistics.forget_haul(job_id)
			continue
		if int(h["phase"]) == ColonyLogistics.PHASE_TO_DEST:
			continue
		var src: int = int(h["source"])
		var gone: bool = not items.has_stack(src) or items.is_carried(src)
		if job.state == ColonyJob.State.OPEN and (gone or logistics.is_stored(src)):
			jobs.cancel_job(job_id)
			logistics.forget_haul(job_id)
			_emit("job_cancelled", {"job_id": job_id, "agent_id": -1})
		elif job.state == ColonyJob.State.OPEN and not gone:
			job.target = items.get_stack(src)["pos"]

	for stack_id: int in items.stack_ids():
		var s: Dictionary = items.get_stack(stack_id)
		if int(s["carried_by"]) != ColonyItemStore.NOT_CARRIED:
			continue
		if logistics.job_by_source.has(stack_id):
			continue
		if logistics.is_stored(stack_id):
			continue
		if not logistics.has_any_destination(self, String(s["item"]), stack_id):
			continue
		var jid: int = jobs.post_job(ColonyLogistics.HAUL_JOB_TYPE, ColonyLogistics.HAUL_WORK_TYPE, s["pos"], 0, 1, tick)
		logistics.register_haul(jid, stack_id)
		_emit("job_posted", {"job_id": jid})


## Releases haul claims and drops carried goods for haul jobs that are no longer held.
func _reconcile_hauls() -> void:
	for job_id: int in logistics.haul_ids():
		var job: ColonyJob = jobs.get_job(job_id)
		if job != null and job.is_held():
			continue
		var h: Dictionary = logistics.hauls[job_id]
		_release_haul_claims(job_id)
		if int(h["phase"]) == ColonyLogistics.PHASE_TO_DEST:
			# Carried goods whose job ended: drop them where the carrier stands.
			for aid: int in agent_ids():
				var a: ColonyAgent = _agents[aid]
				if a.carried_stack != 0 and a.job_id == job_id:
					_drop_carried(a)
			h["phase"] = ColonyLogistics.PHASE_TO_SOURCE
			h["carried"] = 0
			var src: int = int(h["source"])
			if items.has_stack(src) and not items.is_carried(src) and job != null:
				job.target = items.get_stack(src)["pos"]
		h["has_dest"] = false


func _release_haul_claims(job_id: int) -> void:
	if not logistics.is_haul(job_id):
		return
	var h: Dictionary = logistics.hauls[job_id]
	var src: int = int(h["source"])
	reservations.force_release(ColonyReservationRegistry.KIND_ITEM, src)
	if bool(h["has_dest"]):
		var d: Vector2i = h["dest"]
		reservations.force_release(ColonyReservationRegistry.KIND_TILE, stockpiles.tile_index(d))


## Claims the source stack and a destination cell for a freshly reserved haul job.
func _start_haul(agent: ColonyAgent, job: ColonyJob) -> void:
	var h: Dictionary = logistics.hauls[job.id]
	var src: int = int(h["source"])
	if not items.has_stack(src) or items.is_carried(src):
		_fail_haul(agent, job, ColonyLogistics.REASON_SOURCE_GONE)
		return
	var src_pos: Vector2i = items.get_stack(src)["pos"]
	job.target = src_pos
	if reservations.try_reserve(ColonyReservationRegistry.KIND_ITEM, src, agent.id, tick) == 0:
		_fail_haul(agent, job, ColonyLogistics.REASON_SOURCE_GONE)
		return
	var item: String = String(items.get_stack(src)["item"])
	var dest: Dictionary = logistics.find_destination(self, item, src_pos, agent.id, src)
	if not bool(dest["found"]):
		_fail_haul(agent, job, ColonyLogistics.REASON_NO_DESTINATION)
		return
	var cell: Vector2i = dest["cell"]
	if reservations.try_reserve(ColonyReservationRegistry.KIND_TILE, stockpiles.tile_index(cell), agent.id, tick) == 0:
		_fail_haul(agent, job, ColonyLogistics.REASON_NO_DESTINATION)
		return
	h["dest"] = cell
	h["has_dest"] = true
	h["phase"] = ColonyLogistics.PHASE_TO_SOURCE
	if agent.pos == src_pos:
		_arrive_haul(agent, job)
		return
	var result: Dictionary = pathfinder.find_path(grid, agent.pos, src_pos, allow_diagonal)
	if int(result["status"]) != ColonyGridPath.STATUS_FOUND:
		_fail_path(agent, job)
		return
	var path: Array[Vector2i] = []
	path.assign(result["path"])
	agent.path = path
	_set_state(agent, ColonyAgent.State.MOVING)


func _arrive_haul(agent: ColonyAgent, job: ColonyJob) -> void:
	var h: Dictionary = logistics.hauls[job.id]
	if int(h["phase"]) == ColonyLogistics.PHASE_TO_SOURCE:
		_pickup(agent, job, h)
	else:
		_deliver(agent, job, h)


func _pickup(agent: ColonyAgent, job: ColonyJob, h: Dictionary) -> void:
	var src: int = int(h["source"])
	if not items.has_stack(src) or items.is_carried(src):
		_fail_haul(agent, job, ColonyLogistics.REASON_SOURCE_GONE)
		return
	var s: Dictionary = items.get_stack(src)
	var count: int = int(s["count"])
	var take: int = mini(count, maxi(agent.carry_capacity, 1))
	var carried: int = src
	if take < count:
		items.set_count(src, count - take)
		carried = items.add_stack(String(s["item"]), take, agent.pos)
	items.pick_up(carried, agent.id, agent.pos)
	agent.carried_stack = carried
	h["carried"] = take
	h["phase"] = ColonyLogistics.PHASE_TO_DEST
	if job.state == ColonyJob.State.RESERVED:
		jobs.start_work(agent.id, job.id)
	_emit("item_picked_up", {"job_id": job.id, "agent_id": agent.id, "stack_id": carried, "item": String(s["item"]), "count": take})
	var dest: Vector2i = h["dest"]
	job.target = dest
	if agent.pos == dest:
		_deliver(agent, job, h)
		return
	var result: Dictionary = pathfinder.find_path(grid, agent.pos, dest, allow_diagonal)
	if int(result["status"]) != ColonyGridPath.STATUS_FOUND:
		_fail_path(agent, job)
		return
	var path: Array[Vector2i] = []
	path.assign(result["path"])
	agent.path = path
	_set_state(agent, ColonyAgent.State.MOVING)


func _deliver(agent: ColonyAgent, job: ColonyJob, h: Dictionary) -> void:
	var dest: Vector2i = h["dest"]
	var carried: int = agent.carried_stack
	if carried == 0 or not items.has_stack(carried):
		_fail_haul(agent, job, ColonyLogistics.REASON_SOURCE_GONE)
		return
	var item: String = String(items.get_stack(carried)["item"])
	var count: int = int(items.get_stack(carried)["count"])
	# The destination may have changed (filter edited, cell blocked) since it was claimed.
	if not stockpiles.tile_accepts(dest, item) or not grid.is_passable_v(dest) or logistics.cell_space(dest, item, db) <= 0:
		if not _reassign_destination(agent, job, h, item):
			_fail_haul(agent, job, ColonyLogistics.REASON_NO_DESTINATION)
		return
	var space: int = logistics.cell_space(dest, item, db)
	var put: int = mini(space, count)
	var existing: int = items.ground_stack_of(dest, item)
	if put == count:
		if existing != 0:
			items.set_count(existing, int(items.get_stack(existing)["count"]) + count)
			items.remove_stack(carried)
		else:
			items.drop(carried, dest)
	else:
		# Partial delivery: fill the cell, keep carrying the rest to another cell.
		if existing != 0:
			items.set_count(existing, int(items.get_stack(existing)["count"]) + put)
		else:
			var placed: int = items.add_stack(item, put, dest)
			items.set_count(placed, put)
		items.set_count(carried, count - put)
	logistics.hauled_units_total += put
	_emit("item_hauled", {"job_id": job.id, "agent_id": agent.id, "item": item, "count": put, "x": dest.x, "y": dest.y})
	if put < count:
		h["carried"] = count - put
		if _reassign_destination(agent, job, h, item):
			return
		_release_haul_claims(job.id)
		_drop_carried(agent)
	else:
		agent.carried_stack = 0
	logistics.haul_deliveries_total += 1
	_release_haul_claims(job.id)
	if jobs.complete(job.id, agent.id, tick):
		agent.jobs_completed += 1
		jobs_completed_total += 1
		_emit("job_completed", {"job_id": job.id, "agent_id": agent.id})
	logistics.forget_haul(job.id)
	_clear_agent_job(agent)
	_set_state(agent, ColonyAgent.State.IDLE)


## Claims a new destination for goods the agent is already carrying and paths there.
func _reassign_destination(agent: ColonyAgent, job: ColonyJob, h: Dictionary, item: String) -> bool:
	if bool(h["has_dest"]):
		var old: Vector2i = h["dest"]
		reservations.force_release(ColonyReservationRegistry.KIND_TILE, stockpiles.tile_index(old))
		h["has_dest"] = false
	var dest: Dictionary = logistics.find_destination(self, item, agent.pos, agent.id)
	if not bool(dest["found"]):
		return false
	var cell: Vector2i = dest["cell"]
	if reservations.try_reserve(ColonyReservationRegistry.KIND_TILE, stockpiles.tile_index(cell), agent.id, tick) == 0:
		return false
	h["dest"] = cell
	h["has_dest"] = true
	job.target = cell
	if agent.pos == cell:
		agent.path.clear()
		_set_state(agent, ColonyAgent.State.MOVING)
		return true
	var result: Dictionary = pathfinder.find_path(grid, agent.pos, cell, allow_diagonal)
	if int(result["status"]) != ColonyGridPath.STATUS_FOUND:
		return false
	var path: Array[Vector2i] = []
	path.assign(result["path"])
	agent.path = path
	_set_state(agent, ColonyAgent.State.MOVING)
	return true


## Haul-specific failure: release job to OPEN with backoff, like a path failure.
func _fail_haul(agent: ColonyAgent, job: ColonyJob, reason: String) -> void:
	_on_haul_interrupted(agent, job.id)
	if jobs.release(job.id, agent.id, reason):
		var j: ColonyJob = jobs.get_job(job.id)
		j.retry_after_tick = tick + agent_avoid_ticks
		agent.avoid_until[job.id] = tick + agent_avoid_ticks
		agent.path_failures += 1
		path_failures_total += 1
		_emit("job_failed", {"job_id": job.id, "agent_id": agent.id, "reason": reason})
	_clear_agent_job(agent)
	_set_state(agent, ColonyAgent.State.IDLE)


## Called when a holder stops holding a haul job. Drops carried goods at the
## agent's feet and frees the source and destination claims.
func _on_haul_interrupted(agent: ColonyAgent, job_id: int) -> void:
	if not logistics.is_haul(job_id):
		return
	var h: Dictionary = logistics.hauls[job_id]
	_release_haul_claims(job_id)
	if agent.carried_stack != 0 and int(h["phase"]) == ColonyLogistics.PHASE_TO_DEST:
		_drop_carried(agent)
	h["phase"] = ColonyLogistics.PHASE_TO_SOURCE
	h["carried"] = 0
	h["has_dest"] = false
	var job: ColonyJob = jobs.get_job(job_id)
	var src: int = int(h["source"])
	if job != null and not job.is_terminal() and items.has_stack(src) and not items.is_carried(src):
		job.target = items.get_stack(src)["pos"]


## Moves a haul job's source reference from a removed stack to the stack it merged into.
func _retarget_source(removed: int, into: int) -> void:
	if not logistics.job_by_source.has(removed):
		return
	var jid: int = int(logistics.job_by_source[removed])
	logistics.job_by_source.erase(removed)
	if not logistics.job_by_source.has(into):
		logistics.job_by_source[into] = jid
		(logistics.hauls[jid] as Dictionary)["source"] = into


## Chooses where dropped goods land. Prefers the agent's tile when the goods fit
## there without breaking the stack limit or mixing with another item type.
## Otherwise picks the nearest passable tile within two 4-connected steps (ties:
## lower y, then lower x) where they fit; falls back to the agent's tile.
func _drop_spot(origin: Vector2i, item: String, count: int) -> Vector2i:
	if _fits_drop(origin, item, count):
		return origin
	var best: Vector2i = origin
	var best_dist: int = 1 << 30
	var frontier: Array[Vector2i] = [origin]
	var dist: Dictionary = {origin: 0}
	while not frontier.is_empty():
		var cur: Vector2i = frontier.pop_front()
		var d: int = int(dist[cur])
		if d >= 2:
			continue
		for n: Vector2i in grid.neighbors4(cur):
			if dist.has(n) or not grid.is_passable_v(n):
				dist[n] = d + 1
				continue
			dist[n] = d + 1
			frontier.append(n)
			if _fits_drop(n, item, count):
				var nd: int = d + 1
				if nd < best_dist or (nd == best_dist and (n.y < best.y or (n.y == best.y and n.x < best.x))):
					best = n
					best_dist = nd
	return best


func _fits_drop(pos: Vector2i, item: String, count: int) -> bool:
	var ids: Array[int] = items.stacks_at(pos)
	if ids.is_empty():
		return true
	var existing: int = items.ground_stack_of(pos, item)
	if existing == 0 or ids.size() > 1:
		return false
	return int(items.get_stack(existing)["count"]) + count <= db.stack_limit(item)


## Drops the agent's carried stack on its tile, merging with a same-item ground stack.
## If the carried stack was split from a source that still exists, the dropped
## units merge back into any same-item stack on the tile.
func _drop_carried(agent: ColonyAgent) -> void:
	var carried: int = agent.carried_stack
	agent.carried_stack = 0
	if carried == 0 or not items.has_stack(carried):
		return
	var s: Dictionary = items.get_stack(carried)
	var item: String = String(s["item"])
	var count: int = int(s["count"])
	var spot: Vector2i = _drop_spot(agent.pos, item, count)
	var existing: int = items.ground_stack_of(spot, item)
	var space: int = db.stack_limit(item) - (int(items.get_stack(existing)["count"]) if existing != 0 else 0)
	if existing != 0 and existing != carried and space >= count:
		items.set_count(existing, int(items.get_stack(existing)["count"]) + count)
		items.remove_stack(carried)
		_retarget_source(carried, existing)
		# The haul job for the carried split stack, if any, follows the merged stack.
		if logistics.job_by_source.has(carried):
			var jid: int = int(logistics.job_by_source[carried])
			_retarget_source(carried, existing)
	else:
		items.drop(carried, spot)
	_emit("item_dropped", {"agent_id": agent.id, "item": item, "count": count, "x": spot.x, "y": spot.y})


# ------------------------------------------------------------------------------
# Save / load (versioned JSON)
# ------------------------------------------------------------------------------

## Serialises the complete simulation state to a JSON string.
## 64-bit values (seed, RNG state) are stored as decimal strings so JSON number
## precision cannot corrupt them.
func save_json() -> String:
	return JSON.stringify(save_dict())


func save_dict() -> Dictionary:
	var agents: Array = []
	for id: int in agent_ids():
		agents.append((_agents[id] as ColonyAgent).to_array())
	return {
		"save_version": SAVE_VERSION,
		"tick": tick,
		"seed": str(seed),
		"rng_state": str(_rng.state),
		"allow_diagonal": allow_diagonal,
		"reservation_ttl": reservation_ttl,
		"agent_avoid_ticks": agent_avoid_ticks,
		"idle_wander_percent": idle_wander_percent,
		"next_agent_id": _next_agent_id,
		"jobs_completed_total": jobs_completed_total,
		"path_failures_total": path_failures_total,
		"grid": grid.to_dict(),
		"agents": agents,
		"jobs": jobs.to_dict(),
		"reservations": reservations.to_dict(),
		"db": db.to_dict(),
		"items": {"next": items.next_id(), "stacks": items.to_array()},
		"stockpiles": stockpiles.to_dict(),
		"logistics": logistics.to_dict(),
	}


## Restores state from a JSON string. Returns true on success; on failure the
## simulation is left unchanged and last_load_error explains why.
func load_json(text: String) -> bool:
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		last_load_error = "save data is not a JSON object"
		return false
	return load_dict(json.data)


func load_dict(data: Dictionary) -> bool:
	last_load_error = ""
	if not data.has("save_version"):
		last_load_error = "missing save_version"
		return false
	var version: int = int(data["save_version"])
	if version > SAVE_VERSION:
		last_load_error = "save_version %d is newer than supported version %d" % [version, SAVE_VERSION]
		return false
	if version < SAVE_VERSION:
		var migrated: Dictionary = _migrate(data, version)
		if migrated.is_empty():
			if last_load_error == "":
				last_load_error = "cannot migrate save_version %d" % version
			return false
		data = migrated
		if int(data.get("save_version", -1)) != SAVE_VERSION:
			last_load_error = "migration did not produce save_version %d" % SAVE_VERSION
			return false
	for key: String in ["tick", "seed", "rng_state", "grid", "agents", "jobs", "reservations", "next_agent_id"]:
		if not data.has(key):
			last_load_error = "missing field: %s" % key
			return false
	var new_grid := ColonyGrid.new(1, 1)
	if not new_grid.restore(data["grid"]):
		last_load_error = "malformed grid data"
		return false

	grid = new_grid
	tick = int(data["tick"])
	seed = String(data["seed"]).to_int() if data["seed"] is String else int(data["seed"])
	_rng.seed = seed
	_rng.state = String(data["rng_state"]).to_int() if data["rng_state"] is String else int(data["rng_state"])
	allow_diagonal = bool(data.get("allow_diagonal", false))
	reservation_ttl = int(data.get("reservation_ttl", 0))
	agent_avoid_ticks = int(data.get("agent_avoid_ticks", 60))
	idle_wander_percent = int(data.get("idle_wander_percent", 0))
	_next_agent_id = int(data["next_agent_id"])
	jobs_completed_total = int(data.get("jobs_completed_total", 0))
	path_failures_total = int(data.get("path_failures_total", 0))
	_agents.clear()
	for e: Array in data["agents"]:
		var a: ColonyAgent = ColonyAgent.from_array(e)
		_agents[a.id] = a
	reservations.restore(data["reservations"])
	jobs.restore(data["jobs"])
	db = ColonyDB.new()
	if data.has("db"):
		db.load_dict(data["db"])
	items = ColonyItemStore.new(grid.width)
	if data.has("items"):
		var it: Dictionary = data["items"]
		items.restore(it.get("stacks", []), int(it.get("next", 1)))
	stockpiles = ColonyStockpileManager.new(grid.width)
	if data.has("stockpiles"):
		stockpiles.restore(data["stockpiles"])
	logistics = ColonyLogistics.new(items, stockpiles)
	if data.has("logistics"):
		logistics.restore(data["logistics"])
	_rebuild_source_index()
	_events.clear()
	return true


func _rebuild_source_index() -> void:
	logistics.job_by_source.clear()
	for job_id: int in logistics.haul_ids():
		var job: ColonyJob = jobs.get_job(job_id)
		if job != null and not job.is_terminal():
			logistics.job_by_source[int((logistics.hauls[job_id] as Dictionary)["source"])] = job_id


## Migrates older saves. Version 1 (M1) had no items, stockpiles or logistics.
func _migrate(data: Dictionary, from_version: int) -> Dictionary:
	var out: Dictionary = data.duplicate(true)
	if from_version == 1:
		out["save_version"] = 2
		if migration_hook.is_valid():
			var hooked: Variant = migration_hook.call(out, from_version)
			if not (hooked is Dictionary):
				last_load_error = "migration hook did not return a Dictionary"
				return {}
			out = hooked
		return out
	if migration_hook.is_valid():
		var hooked2: Variant = migration_hook.call(out, from_version)
		if hooked2 is Dictionary:
			return hooked2
	last_load_error = "unsupported save_version %d" % from_version
	return {}
